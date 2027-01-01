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

    enum Place: Equatable, Sendable {
        case cover(CoverPlace)
        case step(StepPlace)
    }

    /// The photo's on the server too, so sending it again makes no second one.
    let id: UUID
    let place: Place
    /// The cover that the person saw when they chose this one.
    var replaces: UUID?
    /// Covers of theirs that may be there instead, the last one first: the answer about them never came.
    var ownBefore: [UUID] = []
    /// Of one on a step.
    var caption: String?
    var isSent = false
    /// Nil in lists from before this was kept.
    var sentAt: Date?
    /// The server was asked to show it. Until it answers, it may or may not.
    var mayBePlaced = false
    /// A recipe had it: so it was placed, and only the answer got lost.
    var wasSeen = false
    var problem: Problem?

    var cover: CoverPlace? { if case .cover(let place) = place { place } else { nil } }
    var step: StepPlace? { if case .step(let place) = place { place } else { nil } }
    /// The recipe or variant without which it has no place.
    var home: CoverPlace {
        switch place {
        case .cover(let place): place
        case .step(let place): .variant(place.variant, of: place.recipe)
        }
    }

    enum CodingKeys: CodingKey { case id, place, step, replaces, ownBefore, caption, isSent, sentAt, mayBePlaced, wasSeen, problem }
}

extension WaitingPhoto {
    /// By hand: an update of the app reads what the one before wrote, and one that can't would lose photos. Whatever is
    /// added has to be optional here (`testTheListOfTheFirstVersionIsRead`).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        // `place` was there first, for covers only.
        place = if let step = try values.decodeIfPresent(StepPlace.self, forKey: .step) { .step(step) } else { .cover(try values.decode(CoverPlace.self, forKey: .place)) }
        replaces = try values.decodeIfPresent(UUID.self, forKey: .replaces)
        ownBefore = try values.decodeIfPresent([UUID].self, forKey: .ownBefore) ?? []
        caption = try values.decodeIfPresent(String.self, forKey: .caption)
        isSent = try values.decodeIfPresent(Bool.self, forKey: .isSent) ?? false
        sentAt = try values.decodeIfPresent(Date.self, forKey: .sentAt)
        mayBePlaced = try values.decodeIfPresent(Bool.self, forKey: .mayBePlaced) ?? false
        wasSeen = try values.decodeIfPresent(Bool.self, forKey: .wasSeen) ?? false
        // One this version doesn't know: it is tried again.
        problem = try? values.decodeIfPresent(Problem.self, forKey: .problem)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encodeIfPresent(cover, forKey: .place)
        try values.encodeIfPresent(step, forKey: .step)
        try values.encodeIfPresent(replaces, forKey: .replaces)
        try values.encode(ownBefore, forKey: .ownBefore)
        try values.encodeIfPresent(caption, forKey: .caption)
        try values.encode(isSent, forKey: .isSent)
        try values.encodeIfPresent(sentAt, forKey: .sentAt)
        try values.encode(mayBePlaced, forKey: .mayBePlaced)
        try values.encode(wasSeen, forKey: .wasSeen)
        try values.encodeIfPresent(problem, forKey: .problem)
    }
}

/// A cover that was given up when it may have been on the server already: the one before has to come back.
struct TakenBackCover: Codable, Equatable, Sendable {
    let id: UUID
    let place: CoverPlace
    /// Any of these may be there, the last one first.
    let own: [UUID]
    let replaces: UUID?
}

/// What was at a place when the person began to choose another photo. Someone may change it while the camera is open.
struct SeenCover: Equatable, Sendable {
    let replaces: UUID?
    var own: [UUID] = []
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

    private struct Saved: Encodable {
        let owner: Owner
        let photos: [WaitingPhoto]
        let takenBack: [TakenBackCover]
        let deleted: [UUID]
    }

    /// The one added last is at the end.
    private(set) var waiting: [WaitingPhoto] = [] { didSet { if waiting != oldValue { keep() } } }
    private(set) var takenBack: [TakenBackCover] = [] { didSet { if takenBack != oldValue { keep() } } }
    /// Photos of steps that were given up when they may have been on the server already: they are deleted there too.
    private(set) var deleted: [UUID] = [] { didSet { if deleted != oldValue { keep() } } }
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
    /// A photo went, because its recipe or variant did.
    @ObservationIgnored var onDropped: (CoverPlace) -> Void = { _ in }
    /// False when the recipe or variant was deleted.
    @ObservationIgnored var isThere: (CoverPlace) -> Bool = { _ in true }

    @ObservationIgnored private let service: any PhotoService
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let files: PhotoFiles
    nonisolated static let file = "waiting-photos.json"
    /// A list that this version couldn't read, for one that can. As long as it is there, no picture that waits is erased.
    nonisolated static let unreadFile = "waiting-photos-unread.json"
    @ObservationIgnored private var owner: Owner?
    /// Counts sign-outs, so what arrives after one is dropped.
    @ObservationIgnored private var resetCount = 0
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Until a photo that couldn't be sent is tried again, and until one is that the server had no room for.
    @ObservationIgnored private let retryTime: Duration
    @ObservationIgnored private let fullTime: Duration

    /// What failed for a reason of its own waits longer each time, and holds up no other.
    private struct Pause {
        var tries = 0
        var until = ContinuousClock.now
        /// The server said how long, so nothing makes it shorter.
        var isAsked = false
    }
    @ObservationIgnored private var paused: [UUID: Pause] = [:]
    /// How often in a row there was no internet.
    @ObservationIgnored private var offlineTries = 0
    @ObservationIgnored private var fullUntil: ContinuousClock.Instant?

    private struct Picture: Hashable {
        let id: UUID
        let size: PhotoSize
    }
    @ObservationIgnored private let memory = NSCache<NSString, UIImage>()
    @ObservationIgnored private var loading: [Picture: Loading] = [:]
    @ObservationIgnored private let turns: Turns

    init(service: any PhotoService, store: PhoneStore, retryTime: Duration = .seconds(20), fullTime: Duration = .seconds(3600), seenLimit: Int = 200_000_000, loadsAtOnce: Int = 4) {
        self.service = service
        self.store = store
        self.retryTime = retryTime
        self.fullTime = fullTime
        turns = Turns(loadsAtOnce)
        files = PhotoFiles(store, limit: seenLimit)
        memory.totalCostLimit = 80_000_000
    }

    // MARK: Whose they are

    /// Goes on with what this person didn't send in this household. What is there of someone else goes.
    func start(for owner: Owner) {
        guard self.owner != owner else { return }
        if self.owner != nil { reset() }
        // Both, as one can hold what the other doesn't.
        var (list, unread) = (read(Self.file, of: owner), read(Self.unreadFile, of: owner))
        if case .nothing = list, case .nothing = unread { list = .someoneElses }
        if case .someoneElses = list {
            // Whose the pictures are is only known from the list.
            eraseAll()
            unread = .nothing
        } else if case .someoneElses = unread {
            store.erase(Self.unreadFile)
        }
        if case .mine(_, isWhole: false) = list { store.setAside(Self.file, as: Self.unreadFile) }
        if case .mine(_, isWhole: true) = unread { store.erase(Self.unreadFile) }
        self.owner = owner
        (waiting, takenBack, deleted) = (list.kept.photos, list.kept.takenBack, list.kept.deleted)
        let known = Set(waiting.map(\.id)), more = unread.kept.photos.filter { !known.contains($0.id) }
        takenBack += unread.kept.takenBack.filter { back in !takenBack.contains { $0.id == back.id } }
        deleted += unread.kept.deleted.filter { !deleted.contains($0) }
        keep()
        let ids = known.union(more.map(\.id)), isAllRead = !store.has(Self.unreadFile)
        let (files, before, generation) = (files, erasing, resetCount)
        erasing = Task {
            await before?.value
            // One without its picture was sent since.
            for photo in more where await files.waiting(photo.id) != nil && generation == resetCount { waiting.append(photo) }
            // Such as one that was saved just before the app ended.
            if isAllRead, generation == resetCount { await files.eraseWaiting(except: ids) }
        }
        Task {
            await erasing?.value
            await send()
        }
    }

    private enum List {
        case nothing, someoneElses
        /// Not whole when a newer version wrote it, or it is damaged: what could be read.
        case mine(Kept, isWhole: Bool)

        var kept: Kept { if case .mine(let kept, _) = self { kept } else { Kept() } }
    }

    private struct Kept {
        var photos: [WaitingPhoto] = []
        var takenBack: [TakenBackCover] = []
        var deleted: [UUID] = []
    }

    /// Nobody's name in it that can be read: then nothing is known, and nothing may be erased.
    private func read(_ file: String, of owner: Owner) -> List {
        struct Named: Decodable { let owner: Owner }
        struct Maybe<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }
        struct Photos: Decodable {
            let photos: [Maybe<WaitingPhoto>]
            let takenBack: [Maybe<TakenBackCover>]?
            let deleted: [UUID]?
        }
        guard store.has(file) else { return .nothing }
        guard let named = store.read(Named.self, from: file) else { return .mine(Kept(), isWhole: false) }
        guard named.owner == owner else { return .someoneElses }
        guard let list = store.read(Photos.self, from: file) else { return .mine(Kept(), isWhole: false) }
        let photos = list.photos.compactMap(\.value).map { photo in
            // The server may have room again.
            var photo = photo
            if photo.problem == .full { photo.problem = nil }
            return photo
        }
        let covers = (list.takenBack ?? []).compactMap(\.value)
        return .mine(Kept(photos: photos, takenBack: covers, deleted: list.deleted ?? []), isWhole: photos.count == list.photos.count && covers.count == list.takenBack?.count ?? 0)
    }

    /// How many photos signing out would lose, also when their household couldn't be read. Those of a deleted recipe are
    /// lost already.
    func unsent(of user: UUID?) -> Int {
        guard owner == nil else { return waiting.count { isThere($0.home) } }
        struct Kept: Decodable {
            struct Photo: Decodable {}
            let owner: Owner
            let photos: [Photo]
        }
        let kept = store.read(Kept.self, from: Self.file)
        return kept?.owner.user == user ? kept?.photos.count ?? 0 : 0
    }

    /// The session ended by itself: what waits stays on the phone for the same person.
    func pause() {
        resetCount += 1
        owner = nil
        running?.cancel()
        retry?.cancel()
        (running, retry, sending) = (nil, nil, nil)
        // Without an owner, these aren't written to the phone.
        (waiting, takenBack, deleted) = ([], [], [])
        (paused, offlineTries, fullUntil) = ([:], 0, nil)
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
        store.erase(Self.unreadFile)
        let files = files
        erasing = Task { await files.eraseAll() }
    }

    /// Nothing new is written before it is done.
    @ObservationIgnored private var erasing: Task<Void, Never>?

    /// At once, since iOS may end the app any time.
    private func keep() {
        guard let owner else { return }
        store.write(Saved(owner: owner, photos: waiting, takenBack: takenBack, deleted: deleted), to: Self.file)
    }

    // MARK: Covers

    /// The photo to show: the variant's own, else the recipe's. One that waits shows at once.
    func cover(of recipe: Recipe, _ variant: RecipeVariant?) -> UUID? {
        if let variant, let own = cover(at: .variant(variant.id, of: recipe.id), variant.coverPhoto) { return own }
        return cover(at: .recipe(recipe.id), recipe.coverPhoto)
    }

    /// The photo to show at a place where the server has this one.
    func cover(at place: CoverPlace, _ server: UUID?) -> UUID? {
        if let waiting = waitingCover(at: place) { return waiting.id }
        // Given up, only the server doesn't know it yet.
        if let server, let back = takenBack.last(where: { $0.place == place && $0.own.contains(server) }) { return back.replaces }
        return server
    }

    /// The one that will be there once it is sent.
    func waitingCover(at place: CoverPlace) -> WaitingPhoto? { waiting.last { $0.cover == place && $0.problem != .otherChosen } }

    /// How many photos wait for a place, also those with a problem: they go when it is deleted.
    func waiting(at place: CoverPlace) -> Int { waiting.count { $0.home == place } }
    func waiting(in recipe: Recipe.ID) -> Int { waiting.count { $0.home.recipe == recipe } }

    /// One that someone else's kept out: the person has to say which one they want.
    func unwanted(at places: [CoverPlace]) -> WaitingPhoto? { waiting.last { $0.problem == .otherChosen && places.contains($0.home) } }

    /// To remember when the person begins to choose a photo. `server` is the cover of this very place as last read.
    func seenCover(at place: CoverPlace, _ server: UUID?) -> SeenCover {
        if let mine = waitingCover(at: place) { return SeenCover(replaces: mine.replaces, own: [mine.id] + mine.ownBefore) }
        if let back = takenBack.last(where: { $0.place == place }) { return SeenCover(replaces: back.replaces, own: back.own) }
        return SeenCover(replaces: server)
    }

    /// Shows it at once and sends it as soon as possible, in place of what the person saw there. Throws when the phone
    /// couldn't keep it.
    func addCover(_ jpeg: Data, at place: CoverPlace, seen: SeenCover) async throws {
        try await add(jpeg) { id, kept in
            // Those before aren't wanted any more.
            let before = mayBeThere(seen)
            kept.photos.removeAll { $0.cover == place }
            kept.takenBack.removeAll { $0.place == place }
            kept.photos.append(WaitingPhoto(id: id, place: .cover(place), replaces: seen.replaces, ownBefore: before))
        }
    }

    /// Theirs that the server was asked to show: they may be there, or be there soon. The others never were.
    private func mayBeThere(_ seen: SeenCover) -> [UUID] {
        seen.own.filter { id in !waiting.contains { $0.id == id && !$0.mayBePlaced } }
    }

    private func add(_ jpeg: Data, _ change: (UUID, inout Kept) -> Void) async throws {
        let (generation, id) = (resetCount, UUID())
        await erasing?.value
        try await files.keepWaiting(jpeg, id)
        guard generation == resetCount, let owner else { return await files.eraseWaiting(id) }
        var kept = Kept(photos: waiting, takenBack: takenBack, deleted: deleted)
        change(id, &kept)
        do {
            // It is only kept when the list has it.
            try store.save(JSONEncoder().encode(Saved(owner: owner, photos: kept.photos, takenBack: kept.takenBack, deleted: kept.deleted)), as: Self.file)
        } catch {
            await files.eraseWaiting(id)
            throw error
        }
        let ids = Set(kept.photos.map(\.id)), old = waiting.filter { !ids.contains($0.id) }
        (waiting, takenBack) = (kept.photos, kept.takenBack)
        for photo in old { erase(photo) }
        Task { await send() }
    }

    private func erase(_ photo: WaitingPhoto) {
        paused[photo.id] = nil
        Task { await files.eraseWaiting(photo.id) }
    }

    /// Gives up a photo that waits. When the server may show it already, the one before comes back there too.
    func remove(_ id: WaitingPhoto.ID) {
        guard let photo = waiting.first(where: { $0.id == id }) else { return }
        let own = (photo.mayBePlaced ? [id] : []) + photo.ownBefore
        if !own.isEmpty {
            if let place = photo.cover { takenBack.append(TakenBackCover(id: id, place: place, own: own, replaces: photo.replaces)) } else { deleted.append(id) }
        }
        drop(id)
        if !own.isEmpty { Task { await send() } }
    }

    /// "Use mine", in place of `other`, or "Try again".
    func tryAgain(_ id: WaitingPhoto.ID, replaces other: UUID? = nil) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        if waiting[index].problem == .otherChosen { waiting[index].replaces = other }
        for index in waiting.indices where waiting[index].id == id || waiting[index].problem == .full { waiting[index].problem = nil }
        (paused[id], fullUntil) = (nil, nil)
        Task { await send() }
    }

    private func drop(_ id: WaitingPhoto.ID) {
        guard let photo = waiting.first(where: { $0.id == id }) else { return }
        waiting.removeAll { $0.id == id }
        erase(photo)
    }

    enum Removal { case done, failed, changed }

    /// Shows a photo that the server has already, such as one on a step, or none: at once, in place of what the person saw.
    func setCover(_ photo: UUID?, at place: CoverPlace, seen: SeenCover) async -> Removal {
        let generation = resetCount, before = Set(waiting.filter { $0.cover == place }.map(\.id) + takenBack.filter { $0.place == place }.map(\.id))
        onCover(photo, place)
        do {
            try await setCover(photo, at: place, inPlaceOf: mayBeThere(seen).map(Optional.some) + [seen.replaces], generation)
            guard generation == resetCount else { return .done }
            // Those from before it was chosen. One that was added meanwhile comes in place of this one.
            for old in waiting where old.cover == place && before.contains(old.id) { drop(old.id) }
            takenBack.removeAll { before.contains($0.id) }
            if let index = waiting.firstIndex(where: { $0.cover == place }) {
                (waiting[index].replaces, waiting[index].ownBefore) = (photo, [])
                if waiting[index].problem == .otherChosen { waiting[index].problem = nil }
                Task { await send() }
            }
            return .done
        } catch {
            guard generation == resetCount else { return .done }
            onCover(seen.replaces, place)
            // Someone chose another one, or the recipe is gone.
            guard error.isRefusal else { return .failed }
            await onOutdated()
            return .changed
        }
    }

    // MARK: On the steps

    /// Shows it at once and sends it as soon as possible. Throws when the phone couldn't keep it.
    func add(_ jpeg: Data, to place: StepPlace) async throws {
        try await add(jpeg) { id, kept in kept.photos.append(WaitingPhoto(id: id, place: .step(place))) }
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

        fileprivate var isCaption: Bool { if case .caption = self { true } else { false } }
    }

    /// Changes a photo on a step, once the server has it. One that waits changes here: its caption, or it is given up.
    func change(_ id: UUID, _ change: StepChange, in variant: RecipeVariant) async -> Removal {
        let generation = resetCount
        do {
            if let index = waiting.firstIndex(where: { $0.id == id }) {
                let there = variant.current.photos.first { $0.id == id }
                switch change {
                case .delete:
                    remove(id)
                    return .done
                case .caption(let caption) where there == nil:
                    waiting[index].caption = caption
                    return .done
                case .takeOff where there == nil:
                    remove(id)
                    return .done
                case .move where there == nil: return .failed
                default:
                    // It is there, only the answer got lost.
                    try await settle(waiting[index], there?.caption, isCaptionLost: change.isCaption, generation)
                    guard generation == resetCount else { return .done }
                }
            }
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
                try await service.delete(id)
                if generation == resetCount { await isDeleted(id) }
            }
            return .done
        } catch {
            guard generation == resetCount else { return .done }
            guard error.isRefusal else { return .failed }
            await onOutdated()
            return .changed
        }
    }

    /// Takes one off the list that is in its place already, with the caption it got here.
    private func settle(_ photo: WaitingPhoto, _ caption: String?, isCaptionLost: Bool, _ generation: Int) async throws {
        if !isCaptionLost, let written = photo.caption, written != caption {
            try await service.setCaption(written, of: photo.id)
            guard generation == resetCount else { return }
            onCaption(written, photo.id)
        }
        await arrived(photo.id, generation)
        // Being put there once more, it would come back after the change.
        while sending == photo.id, generation == resetCount { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func isDeleted(_ id: UUID) async {
        onDeleted(id)
        await files.eraseSeen(id)
    }

    // MARK: Sending

    /// Sends what waits, one after the other. What it can't send stays for the next time.
    func send() async {
        if let running { return await running.value }
        // Also with nothing due yet: it works out when that will be.
        guard owner != nil, !takenBack.isEmpty || !deleted.isEmpty || !waiting.isEmpty else { return }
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

    /// The app was opened, or the internet is back: nothing waits any longer than the server asked for.
    func sendNow() async {
        offlineTries = 0
        for (id, pause) in paused where !pause.isAsked { paused[id]?.until = .now }
        await send()
    }

    private var nextTakenBack: TakenBackCover? { takenBack.first { isDue($0.id) } }
    private var nextDeleted: UUID? { deleted.first(where: isDue) }
    private var nextPhoto: WaitingPhoto? { waiting.first { $0.problem == nil && isDue($0.id) } }
    private func isDue(_ id: UUID) -> Bool { paused[id].map { $0.until <= .now } ?? true }

    /// For the person of this `generation`. The next one doesn't wait for it, and has their own.
    private func sendAll(_ generation: Int) async {
        defer { if generation == resetCount { (running, sending) = (nil, nil) } }
        retry?.cancel()
        var goesOn = true
        while goesOn, generation == resetCount {
            // First, so that the next photo finds what the person saw.
            if let cover = nextTakenBack {
                goesOn = await putBack(cover, generation)
            } else if let id = nextDeleted {
                goesOn = await delete(id, generation)
            } else if let photo = nextPhoto {
                sending = photo.id
                do {
                    try await deliver(photo, generation)
                    guard generation == resetCount else { return }
                    (paused[photo.id], offlineTries) = (nil, 0)
                    await isPlaced(photo, generation)
                } catch {
                    guard generation == resetCount else { return }
                    goesOn = await failed(photo, error, generation)
                }
                if generation == resetCount { sending = nil }
            } else {
                break
            }
        }
        guard generation == resetCount else { return }
        let ids = Set(takenBack.map(\.id) + deleted + waiting.filter { $0.problem == nil }.map(\.id))
        paused = paused.filter { ids.contains($0.key) }
        // When nothing else would work either, no pause that is over makes it sooner.
        sendLater(at: goesOn ? (paused.values.map(\.until) + [fullUntil].compactMap(\.self)).min() : .now + wait(offlineTries))
    }

    private enum Delivery: Error { case recipeIsGone, photoIsDeleted }
    /// The server deletes what nothing shows a day after it was sent. Somewhat less, for a clock that isn't right.
    private static let staysUnplaced: TimeInterval = 20 * 3600

    /// Whether `gone` says that someone deleted it, everywhere: it may have been there, and it isn't gone by itself. A cover is
    /// only ever replaced, and then the person is asked.
    private func isDeletedBySomeone(_ photo: WaitingPhoto) -> Bool {
        photo.step != nil && photo.mayBePlaced && (photo.wasSeen || photo.sentAt.map { Date().timeIntervalSince($0) < Self.staysUnplaced } ?? false)
    }

    private func deliver(_ photo: WaitingPhoto, _ generation: Int) async throws {
        if !photo.isSent { try await upload(photo, generation) }
        // Before asking: the answer may never come.
        guard let index = waiting.firstIndex(where: { $0.id == photo.id }) else { throw CancellationError() }
        waiting[index].mayBePlaced = true
        do {
            try await put(photo, generation)
        } catch where error.isRefusal(.gone) {
            guard !isDeletedBySomeone(photo) else { throw Delivery.photoIsDeleted }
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
            try await setCover(photo.id, at: place, inPlaceOf: photo.ownBefore.map(Optional.some) + [photo.replaces], generation)
        case .step(let place):
            let answer = try await service.add(photo.id, to: place, caption: photo.caption)
            guard generation == resetCount else { throw CancellationError() }
            var stored = answer.photos.first { $0.id == photo.id }?.caption
            try await sendCaption(of: photo.id, &stored, generation)
            // Given up meanwhile.
            guard waiting.contains(where: { $0.id == photo.id }) else { return }
            await onSteps(answer, place.variant)
            guard generation == resetCount else { throw CancellationError() }
            onCaption(stored, photo.id)
            // Written in that moment. After this it leaves the list at once.
            if try await sendCaption(of: photo.id, &stored, generation) { onCaption(stored, photo.id) }
            guard waiting.contains(where: { $0.id == photo.id }) else { return }
            await arrived(photo.id, generation)
        }
    }

    /// Written while it was on its way, or before a try whose answer got lost. False when nothing was.
    @discardableResult
    private func sendCaption(of id: UUID, _ stored: inout String?, _ generation: Int) async throws -> Bool {
        var isNew = false
        while let written = waiting.first(where: { $0.id == id }), written.caption != stored {
            do { try await service.setCaption(written.caption, of: id) } catch where error.isRefusal(.gone) { throw Delivery.photoIsDeleted }
            guard generation == resetCount else { throw CancellationError() }
            (stored, isNew) = (written.caption, true)
        }
        return isNew
    }

    /// Any of `all` may be there: the server only replaces the one it is told, so nobody else's goes by mistake.
    private func setCover(_ photo: UUID?, at place: CoverPlace, inPlaceOf all: [UUID?], _ generation: Int) async throws {
        for one in all {
            guard generation == resetCount else { throw CancellationError() }
            do {
                return try await service.setCover(photo, at: place, replaces: one)
            } catch where error.isRefusal(.changed) { continue }
        }
        throw APIError.refused(.changed)
    }

    private func upload(_ photo: WaitingPhoto, _ generation: Int) async throws {
        // Without its picture there is nothing to send, and nothing that would bring it back.
        guard let jpeg = await files.waiting(photo.id) else { throw APIError.refused(.gone) }
        try await service.send(jpeg, id: photo.id)
        guard generation == resetCount else { throw CancellationError() }
        guard let index = waiting.firstIndex(where: { $0.id == photo.id }) else { throw CancellationError() }
        (waiting[index].isSent, waiting[index].sentAt) = (true, Date())
    }

    private func isPlaced(_ photo: WaitingPhoto, _ generation: Int) async {
        // Given up or replaced while it was on its way: what came after it knows that it may be there.
        guard waiting.contains(where: { $0.id == photo.id }) else { return }
        if let place = photo.cover { onCover(photo.id, place) }
        await arrived(photo.id, generation)
    }

    /// It is in its place. Off the list first, or something could still be written there.
    private func arrived(_ id: UUID, _ generation: Int) async {
        waiting.removeAll { $0.id == id }
        await files.moveToSeen(id)
        if generation != resetCount { await files.eraseSeen(id) }
    }

    /// Puts back the cover that was there before one that was given up. False when the others would fail too.
    private func putBack(_ cover: TakenBackCover, _ generation: Int) async -> Bool {
        var photo = cover.replaces
        do {
            do {
                try await setCover(photo, at: cover.place, inPlaceOf: cover.own, generation)
            } catch where error.isRefusal(.gone) && photo != nil {
                // Someone deleted it, or nothing showed it for a moment too long.
                photo = nil
                try await setCover(nil, at: cover.place, inPlaceOf: cover.own, generation)
            }
            guard generation == resetCount else { return false }
            (paused[cover.id], offlineTries) = (nil, 0)
            onCover(photo, cover.place)
        } catch {
            guard generation == resetCount else { return false }
            guard error.isRefusal else { return isLater(cover.id, error) }
            // Someone chose another one, or the recipe is gone.
            await onOutdated()
            guard generation == resetCount else { return false }
        }
        takenBack.removeAll { $0.id == cover.id }
        return true
    }

    /// Deletes one that was given up. False when the others would fail too.
    private func delete(_ id: UUID, _ generation: Int) async -> Bool {
        do {
            try await service.delete(id)
        } catch {
            guard generation == resetCount else { return false }
            // Else it isn't there.
            guard error.isRefusal else { return isLater(id, error) }
        }
        guard generation == resetCount else { return false }
        (paused[id], offlineTries) = (nil, 0)
        await isDeleted(id)
        guard generation == resetCount else { return false }
        deleted.removeAll { $0 == id }
        return true
    }

    /// False when the others would fail too.
    private func failed(_ photo: WaitingPhoto, _ error: Error, _ generation: Int) async -> Bool {
        // Taken back while it was on its way.
        guard let index = waiting.firstIndex(where: { $0.id == photo.id }) else { return true }
        if let end = error as? Delivery {
            drop(photo.id)
            if end == .photoIsDeleted {
                await onOutdated()
                guard generation == resetCount else { return false }
            }
            // Someone who deletes a photo means it. Only a recipe that is gone has to be said.
            if end == .recipeIsGone || !isThere(photo.home) { onDropped(photo.home) }
        } else if error.isRefusal(.changed), photo.cover != nil, (waiting[index].replaces, waiting[index].ownBefore) != (photo.replaces, photo.ownBefore) {
            // By now it is known what it comes in place of, so it is tried again.
        } else if error.isRefusal(.changed), photo.cover != nil {
            // So neither this one nor one before it is there.
            (waiting[index].problem, waiting[index].mayBePlaced, waiting[index].ownBefore) = (.otherChosen, false, [])
            await onOutdated()
        } else if error.isRefusal || error as? APIError == .tooLarge {
            waiting[index].problem = .refused
        } else if case .later(.noSpace, let after) = error as? APIError {
            for index in waiting.indices where waiting[index].problem == nil && !waiting[index].isSent { waiting[index].problem = .full }
            fullUntil = .now + max(after ?? .zero, fullTime)
        } else {
            return isLater(photo.id, error)
        }
        return generation == resetCount
    }

    /// False when it isn't about this one: without internet or a session nothing else would work.
    private func isLater(_ id: UUID, _ error: Error) -> Bool {
        let noInternet: [URLError.Code] = [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
        ]
        if (error as? URLError).map({ noInternet.contains($0.code) }) ?? false || [.signedOut, .noHousehold].contains(error as? APIError) {
            offlineTries += 1
            return false
        }
        var pause = paused[id] ?? Pause()
        pause.tries += 1
        let asked: Duration? = if case .later(_, let after) = error as? APIError { after } else { nil }
        pause.isAsked = asked != nil
        pause.until = .now + max(asked ?? .zero, wait(pause.tries))
        paused[id] = pause
        return true
    }

    /// Twice as long each time, up to an hour.
    private func wait(_ tries: Int) -> Duration { min(retryTime * (1 << min(max(0, tries - 1), 12)), max(retryTime, .seconds(3600))) }

    /// The phone may think it has internet when the signal is too weak, so a new connection isn't enough.
    private func sendLater(at time: ContinuousClock.Instant?) {
        retry?.cancel()
        guard let time else { return }
        retry = Task {
            try? await Task.sleep(until: time, clock: .continuous)
            guard !Task.isCancelled else { return }
            if let fullUntil, fullUntil <= .now {
                self.fullUntil = nil
                for index in waiting.indices where waiting[index].problem == .full { waiting[index].problem = nil }
            }
            await send()
        }
    }

    // MARK: Pictures

    /// What is in memory, to show without a moment of nothing.
    func known(_ id: UUID, _ size: PhotoSize) -> UIImage? { memory.object(forKey: Self.key(id, size)) }

    /// The picture from the phone, else from the server. Nil when neither has it now, or nobody waits for it any more. Tries
    /// again after each of `waits`.
    func picture(_ id: UUID, _ size: PhotoSize, waits: [Duration] = []) async -> UIImage? {
        for wait in waits {
            if let image = await picture(id, size) { return image }
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return nil }
        }
        if let known = known(id, size) { return known }
        let picture = Picture(id: id, size: size), generation = resetCount
        let load = loading[picture] ?? Loading(Task { await load(picture, generation) })
        loading[picture] = load
        load.count += 1
        return await withTaskCancellationHandler {
            let image = await load.task.value
            if loading[picture] === load { loading[picture] = nil }
            return image
        } onCancel: {
            Task { @MainActor in
                load.count -= 1
                guard load.count == 0 else { return }
                load.task.cancel()
                if self.loading[picture] === load { self.loading[picture] = nil }
            }
        }
    }

    /// One picture that is being loaded, for everyone who shows it.
    private final class Loading {
        let task: Task<UIImage?, Never>
        /// Those who still wait for it.
        var count = 0
        init(_ task: Task<UIImage?, Never>) { self.task = task }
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
        guard generation == resetCount, await turns.take() else { return nil }
        defer { turns.giveBack() }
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
    func keepOnly(_ ids: Set<UUID>) async {
        for index in waiting.indices where !waiting[index].wasSeen && ids.contains(waiting[index].id) { waiting[index].wasSeen = true }
        await files.eraseSeen(except: ids)
    }

    private static func key(_ id: UUID, _ size: PhotoSize) -> NSString { "\(id) \(size)" as NSString }

    /// For tests: waits until everything is sent or has to wait.
    func waitForSending() async {
        await erasing?.value
        for _ in 0..<3 { await Task.yield() }
        while let running { await running.value }
    }
}

/// Lets only some go on at a time.
@MainActor
private final class Turns {
    private var free: Int
    private var queue: [(id: UUID, goOn: CheckedContinuation<Bool, Never>)] = []

    init(_ count: Int) { free = count }

    /// False when it was cancelled first. Else `giveBack` has to follow.
    func take() async -> Bool {
        guard !Task.isCancelled else { return false }
        guard free == 0 else {
            free -= 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { queue.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                guard let index = self.queue.firstIndex(where: { $0.id == id }) else { return }
                self.queue.remove(at: index).goOn.resume(returning: false)
            }
        }
    }

    func giveBack() { if queue.isEmpty { free += 1 } else { queue.removeFirst().goOn.resume(returning: true) } }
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
