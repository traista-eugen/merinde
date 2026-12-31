import Observation
import SwiftUI

/// A photo taken here that isn't in its place on the server yet.
struct WaitingPhoto: Codable, Equatable, Identifiable, Sendable {
    enum Problem: String, Codable, Sendable {
        /// The server takes no more photos now.
        case full
        /// It won't take this one, ever.
        case refused
        /// Someone gave the place another photo meanwhile, which stays until this person says otherwise.
        case otherChosen
    }

    enum Place: Codable, Hashable, Sendable {
        case cover(CoverPlace)
        case step(StepPlace)
    }

    /// The photo's on the server too, so sending it again makes no second one.
    let id: UUID
    let place: Place
    /// The cover that the person saw when they chose this one.
    var replaces: UUID?
    /// Of one on a step.
    var caption: String?
    var isSent = false
    var problem: Problem?

    var cover: CoverPlace? { if case .cover(let place) = place { place } else { nil } }
    var step: StepPlace? { if case .step(let place) = place { place } else { nil } }
}

/// Owns the photos on the phone: those that wait to be sent, one at a time, and the pictures to show
/// ([On the phone](../../../../docs/recipe-photos.md#on-the-phone)).
@MainActor
@Observable
final class PhotosModel {
    struct Owner: Codable, Equatable, Sendable {
        let user: UUID
        let household: UUID
    }

    private struct Saved: Codable {
        let owner: Owner
        let photos: [WaitingPhoto]
    }

    /// The one added last is at the end.
    private(set) var waiting: [WaitingPhoto] = [] { didSet { if waiting != oldValue { keep() } } }
    /// The one that is on its way.
    private(set) var sending: UUID?

    /// The server has this cover now, or none.
    @ObservationIgnored var onCover: (UUID?, CoverPlace) -> Void = { _, _ in }
    /// The server has these photos on this variant now.
    @ObservationIgnored var onSteps: (VariantPhotos, RecipeVariant.ID) async -> Void = { _, _ in }
    @ObservationIgnored var onCaption: (String?, UUID) -> Void = { _, _ in }
    @ObservationIgnored var onDeleted: (UUID) -> Void = { _ in }
    /// Someone changed something that isn't on screen yet.
    @ObservationIgnored var onOutdated: () async -> Void = {}
    /// A photo went, because its recipe did.
    @ObservationIgnored var onDropped: () -> Void = {}

    @ObservationIgnored private let service: any PhotoService
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let files: PhotoFiles
    nonisolated static let file = "waiting-photos.json"
    @ObservationIgnored private var owner: Owner?
    /// Counts sign-outs, so what arrives after one is dropped.
    @ObservationIgnored private var resetCount = 0
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Until a photo that couldn't be sent is tried again, and until one is that the server had no room for.
    @ObservationIgnored private let retryTime: Duration
    @ObservationIgnored private let fullTime: Duration

    private struct Picture: Hashable {
        let id: UUID
        let size: PhotoSize
    }
    @ObservationIgnored private let memory = NSCache<NSString, UIImage>()
    @ObservationIgnored private var loading: [Picture: Task<UIImage?, Never>] = [:]

    init(service: any PhotoService, store: PhoneStore, retryTime: Duration = .seconds(20), fullTime: Duration = .seconds(3600), seenLimit: Int = 200_000_000) {
        self.service = service
        self.store = store
        self.retryTime = retryTime
        self.fullTime = fullTime
        files = PhotoFiles(store, limit: seenLimit)
        memory.totalCostLimit = 80_000_000
    }

    // MARK: Whose they are

    /// Goes on with what this person didn't send in this household. What is there of someone else goes.
    func start(for owner: Owner) {
        guard self.owner != owner else { return }
        if self.owner != nil { reset() }
        let saved = store.read(Saved.self, from: Self.file)
        if let saved, saved.owner == owner {
            // The server may have room again.
            waiting = saved.photos.map { photo in
                var photo = photo
                if photo.problem == .full { photo.problem = nil }
                return photo
            }
        } else {
            eraseAll()
        }
        self.owner = owner
        keep()
        Task { await send() }
    }

    /// How many photos signing out would lose, also when their household couldn't be read.
    func unsent(of user: UUID?) -> Int {
        guard owner == nil else { return waiting.count }
        let saved = store.read(Saved.self, from: Self.file)
        return saved?.owner.user == user ? saved?.photos.count ?? 0 : 0
    }

    /// The session ended by itself: what waits stays on the phone for the same person.
    func pause() {
        resetCount += 1
        owner = nil
        running?.cancel()
        retry?.cancel()
        (running, retry, sending) = (nil, nil, nil)
        waiting = []
        loading = [:]
        memory.removeAllObjects()
    }

    /// The person signs out or leaves the household.
    func reset() {
        pause()
        eraseAll()
    }

    private func eraseAll() {
        store.erase(Self.file)
        let files = files
        erasing = Task { await files.eraseAll() }
    }

    /// Nothing new is written before it is done.
    @ObservationIgnored private var erasing: Task<Void, Never>?

    /// At once, since iOS may end the app any time.
    private func keep() {
        guard let owner else { return }
        store.write(Saved(owner: owner, photos: waiting), to: Self.file)
    }

    // MARK: Covers

    /// The photo to show: the variant's own, else the recipe's. One that waits shows at once.
    func cover(of recipe: Recipe, _ variant: RecipeVariant?) -> UUID? {
        if let variant, let own = waitingCover(at: .variant(variant.id, of: recipe.id))?.id ?? variant.coverPhoto { return own }
        return waitingCover(at: .recipe(recipe.id))?.id ?? recipe.coverPhoto
    }

    /// The one that will be there once it is sent.
    func waitingCover(at place: CoverPlace) -> WaitingPhoto? { waiting.last { $0.cover == place && $0.problem != .otherChosen } }

    /// One that someone else's kept out: the person has to say which one they want.
    func unwanted(at places: [CoverPlace]) -> WaitingPhoto? {
        waiting.last { $0.problem == .otherChosen && $0.cover.map(places.contains) ?? false }
    }

    /// Shows it at once and sends it as soon as possible. `replaces` is what the server has there. Throws when the phone
    /// couldn't keep it.
    func addCover(_ jpeg: Data, at place: CoverPlace, replaces: UUID?) async throws {
        guard let id = try await keepPicture(jpeg) else { return }
        // The one before isn't wanted any more. When it is on its way, this one comes after it.
        for old in waiting where old.cover == place && old.id != sending { drop(old.id) }
        waiting.append(WaitingPhoto(id: id, place: .cover(place), replaces: waiting.last { $0.cover == place }?.id ?? replaces))
        Task { await send() }
    }

    /// Nil when the person signed out meanwhile.
    private func keepPicture(_ jpeg: Data) async throws -> UUID? {
        let (generation, id) = (resetCount, UUID())
        await erasing?.value
        try await files.keepWaiting(jpeg, id)
        guard generation == resetCount, owner != nil else {
            await files.eraseWaiting(id)
            return nil
        }
        return id
    }

    /// Gives up a photo that waits.
    func remove(_ id: WaitingPhoto.ID) { drop(id) }

    /// "Use mine", in place of `other`, or "Try again".
    func tryAgain(_ id: WaitingPhoto.ID, replaces other: UUID? = nil) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        if waiting[index].problem == .otherChosen { waiting[index].replaces = other }
        for index in waiting.indices where waiting[index].id == id || waiting[index].problem == .full { waiting[index].problem = nil }
        Task { await send() }
    }

    private func drop(_ id: WaitingPhoto.ID) {
        guard let photo = waiting.first(where: { $0.id == id }) else { return }
        waiting = waiting.filter { $0.id != id }.map { other in
            // It never got there.
            var other = other
            if other.replaces == id { other.replaces = photo.replaces }
            return other
        }
        Task { await files.eraseWaiting(id) }
    }

    enum Removal { case done, failed, changed }

    /// Takes a cover off, at once on screen.
    func removeCover(_ photo: UUID, at place: CoverPlace) async -> Removal { await setCover(nil, at: place, replaces: photo) }

    /// A photo that the server has already, such as one on a step, or none.
    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) async -> Removal {
        let generation = resetCount
        onCover(photo, place)
        do {
            try await service.setCover(photo, at: place, replaces: replaces)
            guard generation == resetCount, photo != nil else { return .done }
            // This one was chosen later.
            for old in waiting where old.cover == place && old.id != sending { drop(old.id) }
            return .done
        } catch {
            guard generation == resetCount else { return .done }
            onCover(replaces, place)
            // Someone chose another one, or the recipe is gone.
            guard error.isRefusal else { return .failed }
            await onOutdated()
            return .changed
        }
    }

    // MARK: On the steps

    /// Shows it at once and sends it as soon as possible. Throws when the phone couldn't keep it.
    func add(_ jpeg: Data, to place: StepPlace) async throws {
        guard let id = try await keepPicture(jpeg) else { return }
        waiting.append(WaitingPhoto(id: id, place: .step(place)))
        Task { await send() }
    }

    /// Those that aren't in this version yet, on all of its steps.
    func waiting(for variant: RecipeVariant) -> [WaitingPhoto] {
        waiting.filter { photo in photo.step?.variant == variant.id && !variant.current.photos.contains { $0.id == photo.id } }
    }

    enum StepChange: Equatable {
        /// Nil for Other photos.
        case move(to: Int?)
        case caption(String?)
        /// Only from this variant.
        case takeOff
        case delete
    }

    /// Changes a photo on a step, once the server has it. One that waits changes here: its caption, or it is given up.
    func change(_ id: UUID, _ change: StepChange, in variant: RecipeVariant) async -> Removal {
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            switch change {
            case .caption(let caption): waiting[index].caption = caption
            case .delete, .takeOff: drop(id)
            case .move: return .failed
            }
            return .done
        }
        let generation = resetCount
        do {
            switch change {
            case .move(let step):
                let answer = try await service.move(id, in: variant.id, version: variant.current.id, to: step)
                if generation == resetCount { await onSteps(answer, variant.id) }
            case .takeOff:
                let answer = try await service.takeOff(id, from: variant.id)
                if generation == resetCount { await onSteps(answer, variant.id) }
            case .caption(let caption):
                try await service.setCaption(caption, of: id)
                if generation == resetCount { onCaption(caption, id) }
            case .delete:
                try await delete(id, generation)
            }
            return .done
        } catch {
            guard generation == resetCount else { return .done }
            guard error.isRefusal else { return .failed }
            await onOutdated()
            return .changed
        }
    }

    private func delete(_ id: UUID, _ generation: Int) async throws {
        try await service.delete(id)
        guard generation == resetCount else { return }
        onDeleted(id)
        await files.eraseSeen(id)
    }

    // MARK: Sending

    /// Sends what waits, one after the other. What it can't send stays for the next time.
    func send() async {
        if let running { return await running.value }
        guard owner != nil, waiting.contains(where: { $0.problem == nil }) else { return }
        let generation = resetCount
        let task = Task {
            // iOS gives the app some seconds more when the person puts the phone away.
            let more = MoreTime()
            await sendAll(generation)
            more.end()
        }
        running = task
        await task.value
    }

    /// For the person of this `generation`. The next one doesn't wait for it, and has their own.
    private func sendAll(_ generation: Int) async {
        defer { if generation == resetCount { (running, sending) = (nil, nil) } }
        retry?.cancel()
        while generation == resetCount, let photo = waiting.first(where: { $0.problem == nil }) {
            sending = photo.id
            do {
                try await deliver(photo, generation)
                guard generation == resetCount else { return }
                await isPlaced(photo, generation)
            } catch {
                guard generation == resetCount else { return }
                guard await failed(photo, error, generation) else { return }
            }
        }
    }

    private enum Delivery: Error { case recipeIsGone }

    private func deliver(_ photo: WaitingPhoto, _ generation: Int) async throws {
        if !photo.isSent { try await upload(photo, generation) }
        do {
            try await put(photo, generation)
        } catch where error.isRefusal(.gone) {
            // Nothing showed it for a day, or the recipe was deleted. Only trying it again can tell.
            try await upload(photo, generation)
            do {
                try await put(photo, generation)
            } catch where error.isRefusal(.gone) {
                throw Delivery.recipeIsGone
            }
        }
    }

    private func put(_ photo: WaitingPhoto, _ generation: Int) async throws {
        switch photo.place {
        case .cover(let place):
            try await service.setCover(photo.id, at: place, replaces: photo.replaces)
        case .step(let place):
            let answer = try await service.add(photo.id, to: place, caption: photo.caption)
            guard generation == resetCount else { throw CancellationError() }
            // Written while it was on its way, or before a try whose answer got lost.
            let written = waiting.first { $0.id == photo.id }, stored = answer.photos.first { $0.id == photo.id }
            if let written, let stored, written.caption != stored.caption {
                try await service.setCaption(written.caption, of: photo.id)
                guard generation == resetCount else { throw CancellationError() }
            }
            await onSteps(answer, place.variant)
            if let written { onCaption(written.caption, photo.id) }
        }
    }

    private func upload(_ photo: WaitingPhoto, _ generation: Int) async throws {
        // Without its picture there is nothing to send, and nothing that would bring it back.
        guard let jpeg = await files.waiting(photo.id) else { throw APIError.refused(.gone) }
        try await service.send(jpeg, id: photo.id)
        guard generation == resetCount else { throw CancellationError() }
        guard let index = waiting.firstIndex(where: { $0.id == photo.id }) else { throw CancellationError() }
        waiting[index].isSent = true
    }

    private func isPlaced(_ photo: WaitingPhoto, _ generation: Int) async {
        guard waiting.contains(where: { $0.id == photo.id }) else {
            // Taken back while it was on its way.
            guard let place = photo.cover else {
                try? await delete(photo.id, generation)
                return
            }
            if let next = waiting.lastIndex(where: { $0.cover == place }) {
                waiting[next].replaces = photo.id
            } else {
                _ = await removeCover(photo.id, at: place)
            }
            return
        }
        if let place = photo.cover { onCover(photo.id, place) }
        await files.moveToSeen(photo.id)
        guard generation == resetCount else { return await files.eraseSeen(photo.id) }
        waiting.removeAll { $0.id == photo.id }
    }

    /// False when the others would fail too.
    private func failed(_ photo: WaitingPhoto, _ error: Error, _ generation: Int) async -> Bool {
        // Taken back while it was on its way.
        guard let index = waiting.firstIndex(where: { $0.id == photo.id }) else { return true }
        if error is Delivery {
            drop(photo.id)
            onDropped()
        } else if error.isRefusal(.changed), let place = photo.cover {
            // With a newer one for this place, that one asks.
            if waiting[(index + 1)...].contains(where: { $0.cover == place }) { drop(photo.id) } else { waiting[index].problem = .otherChosen }
            await onOutdated()
        } else if error.isRefusal || error as? APIError == .tooLarge {
            waiting[index].problem = .refused
        } else if case .later(.noSpace, _) = error as? APIError {
            for index in waiting.indices where waiting[index].problem == nil && !waiting[index].isSent { waiting[index].problem = .full }
            sendLater(after: fullTime)
            return false
        } else {
            sendLater(after: retryTime)
            return false
        }
        return generation == resetCount
    }

    /// The phone may think it has internet when the signal is too weak, so a new connection isn't enough.
    private func sendLater(after time: Duration) {
        retry?.cancel()
        retry = Task {
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            for index in waiting.indices where waiting[index].problem == .full { waiting[index].problem = nil }
            await send()
        }
    }

    // MARK: Pictures

    /// What is in memory, to show without a moment of nothing.
    func known(_ id: UUID, _ size: PhotoSize) -> UIImage? { memory.object(forKey: Self.key(id, size)) }

    /// The picture from the phone, else from the server. Nil when neither has it now.
    func picture(_ id: UUID, _ size: PhotoSize) async -> UIImage? {
        if let known = known(id, size) { return known }
        let picture = Picture(id: id, size: size)
        if let task = loading[picture] { return await task.value }
        let generation = resetCount
        let task = Task { await load(picture, generation) }
        loading[picture] = task
        let image = await task.value
        if generation == resetCount { loading[picture] = nil }
        return image
    }

    /// Only from the phone.
    func seen(_ id: UUID, _ size: PhotoSize) async -> UIImage? {
        if let known = known(id, size) { return known }
        let generation = resetCount
        await erasing?.value
        guard let picture = await files.picture(id, size), generation == resetCount else { return nil }
        return remember(picture, id, size)
    }

    private func load(_ picture: Picture, _ generation: Int) async -> UIImage? {
        if let seen = await seen(picture.id, picture.size) { return seen }
        guard generation == resetCount, let jpeg = try? await service.photo(picture.id, picture.size), generation == resetCount else { return nil }
        await files.keepSeen(jpeg, picture.id, picture.size)
        guard generation == resetCount else {
            await files.eraseSeen(picture.id)
            return nil
        }
        let decoded = await Task.detached { PhotoJPEG.picture(from: jpeg, maxSide: picture.size.maxSide) }.value
        guard let decoded, generation == resetCount else { return nil }
        return remember(decoded, picture.id, picture.size)
    }

    private func remember(_ picture: CGImage, _ id: UUID, _ size: PhotoSize) -> UIImage {
        let image = UIImage(cgImage: picture)
        memory.setObject(image, forKey: Self.key(id, size), cost: picture.bytesPerRow * picture.height)
        return image
    }

    /// Erases the pictures that no recipe shows any more.
    func keepOnly(_ ids: Set<UUID>) async { await files.eraseSeen(except: ids) }

    private static func key(_ id: UUID, _ size: PhotoSize) -> NSString { "\(id) \(size)" as NSString }

    /// For tests: waits until everything is sent or has to wait.
    func waitForSending() async {
        await Task.yield()
        while let running { await running.value }
    }
}

/// Keeps the app awake in the background as long as iOS lets it.
@MainActor
private final class MoreTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init() {
        task = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.end() } }
    }

    /// iOS ends the app when this doesn't come in time.
    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
