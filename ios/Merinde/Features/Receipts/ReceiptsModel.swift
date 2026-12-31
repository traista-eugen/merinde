import Foundation
import Observation

/// A receipt being photographed and read. The photos stay in memory only, and go once it is read.
struct ReceiptScan: Equatable {
    enum Phase: Equatable {
        /// Taking or choosing photos.
        case choosing
        case reading
        case failed(AIFailure)
        case notReceipt
    }

    var photos: [Data] = []
    var phase = Phase.choosing
    /// The same for "Try again", so it is read and paid for only once.
    var call = AICall()
}

enum SpendingRoute: Hashable {
    case receipt(ReceiptInfo.ID)
    case product(ReceiptProduct)
}

/// The household's saved receipts, and those that wait on this phone to be checked or sent.
@MainActor
@Observable
final class ReceiptsModel {
    enum State: Equatable {
        case loading, loaded
        /// The first load failed; there is nothing to show.
        case failed(String)
    }

    private(set) var state = State.loading
    private(set) var errorMessage: String?
    /// The newest purchase first.
    private(set) var receipts: [ReceiptInfo] = []
    private(set) var hasMore = false
    /// Goes up when a receipt came or went, here or on another phone. What was spent has to be asked for again.
    private(set) var revision = 0
    private(set) var isLoadingMore = false

    /// Read or reviewed, and not saved yet. On the phone until the backend has them.
    private(set) var drafts: [ReceiptDraft] = [] { didSet { if drafts != oldValue { keep() } } }
    private(set) var scan: ReceiptScan?
    /// The sheet for scanning and checking.
    var isSheetShown = false
    /// What is on it. Nil: the scan.
    private(set) var shown: ReceiptDraft.ID?
    /// The Spending tab's navigation, so that a toast can open a receipt.
    var path: [SpendingRoute] = []
    /// The person has read how prices are shared.
    private(set) var knowsSharing = false

    /// It is saved, now or after waiting.
    @ObservationIgnored var onSaved: (Receipt) async -> Void = { _ in }
    /// Something happened to a receipt, and the sheet for it isn't there.
    @ObservationIgnored var onNews: (News) -> Void = { _ in }

    enum News: Equatable {
        /// It was read, or couldn't be.
        case read(ReceiptDraft.ID), notRead
        /// One that was waiting couldn't be saved as it is.
        case needsLook(ReceiptDraft.ID)
        /// Someone has deleted it meanwhile, so it won't be saved.
        case deleted
    }

    @ObservationIgnored let service: any ReceiptService
    @ObservationIgnored private let store: PhoneStore?
    @ObservationIgnored private let settings: UserDefaults
    @ObservationIgnored private let retryTime: Duration
    /// Whose receipts these are. Nil before `start` and after signing out.
    @ObservationIgnored private var owner: (household: UUID, user: UUID)?
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts what was saved or deleted here, so a load that began before doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?

    private static let file = "receipts.json"

    init(service: any ReceiptService, store: PhoneStore? = nil, settings: UserDefaults = .standard, retryTime: Duration = .seconds(20)) {
        (self.service, self.store, self.settings, self.retryTime) = (service, store, settings, retryTime)
    }

    // MARK: What the phone keeps

    private struct Kept: Codable {
        let household: UUID
        let user: UUID
        let drafts: [ReceiptDraft]
    }

    /// Whose receipts to show, with those that this phone still keeps for them.
    func start(for household: HouseholdInfo) {
        let new = (household: household.id, user: household.currentUserID)
        if let owner {
            guard owner != new else { return }
            reset()
        }
        let kept = store?.read(Kept.self, from: Self.file)
        owner = new
        knowsSharing = settings.bool(forKey: Self.sharingKey(new.user))
        if let kept, kept.household == new.household, kept.user == new.user {
            drafts = kept.drafts
        } else if kept != nil {
            // Someone else's, from a session that ended by itself.
            store?.erase(Self.file)
        }
    }

    /// At once, since iOS may end the app any time.
    private func keep() {
        guard let owner else { return }
        if drafts.isEmpty {
            store?.erase(Self.file)
        } else {
            store?.write(Kept(household: owner.household, user: owner.user, drafts: drafts), to: Self.file)
        }
    }

    private static func sharingKey(_ user: UUID) -> String { "receipts.knowsSharing.\(user.uuidString)" }

    func acceptSharing() {
        knowsSharing = true
        if let owner { settings.set(true, forKey: Self.sharingKey(owner.user)) }
    }

    /// Back to the start when the person signs out or their household goes. What wasn't sent is lost.
    func reset() {
        pause()
        store?.erase(Self.file)
    }

    /// Back to the start when the session has ended by itself. What wasn't sent waits on the phone for the same person.
    func pause() {
        resetCount += 1
        owner = nil
        retry?.cancel()
        reading?.cancel()
        // The next person doesn't wait for this one's request.
        (sending, retry, reading) = (nil, nil, nil)
        (state, receipts, hasMore, isLoadingMore, errorMessage) = (.loading, [], false, false, nil)
        (drafts, scan, shown, isSheetShown, knowsSharing, path) = ([], nil, nil, false, false, [])
    }

    // MARK: The saved ones

    /// Sends what waits, then reads the list. A failed refresh keeps the list on screen.
    func load() async {
        let generation = resetCount
        await send()
        guard generation == resetCount else { return }
        let (changes, number) = (changeCount, order.next())
        do {
            let (latest, more) = try await service.receipts(before: nil)
            guard generation == resetCount, !order.isOld(number) else { return }
            guard changes == changeCount else { return await load() }
            order.show(number)
            if state == .loaded, latest != Array(receipts.prefix(latest.count)) || (receipts.count > latest.count && !more) { revision += 1 }
            // The older ones that are on screen are read again when somebody scrolls there.
            (receipts, hasMore, state, errorMessage) = (latest, more, .loaded, nil)
        } catch {
            guard !Self.isCancellation(error), generation == resetCount, !order.isOld(number) else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load the receipts. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
    }

    func loadMore() async {
        guard hasMore, !isLoadingMore, let last = receipts.last else { return }
        let generation = resetCount
        isLoadingMore = true
        defer { if generation == resetCount { isLoadingMore = false } }
        do {
            let (older, more) = try await service.receipts(before: last.id)
            guard generation == resetCount, receipts.last?.id == last.id else { return }
            (receipts, hasMore) = (receipts + older.filter { old in !receipts.contains { $0.id == old.id } }, more)
        } catch {
            guard generation == resetCount, !Self.isCancellation(error) else { return }
            // The last one was deleted meanwhile.
            if error.isRefusal(.gone) { return await load() }
            errorMessage = String(localized: "Couldn't load the receipts. Try again.")
        }
    }

    /// False when it couldn't be deleted.
    func delete(_ id: ReceiptInfo.ID, undoPantry: Bool) async -> Bool {
        let generation = resetCount
        do {
            try await service.delete(id, undoPantry: undoPantry)
            guard generation == resetCount else { return true }
            changeCount += 1
            revision += 1
            receipts.removeAll { $0.id == id }
            return true
        } catch {
            return false
        }
    }

    // MARK: Scanning

    /// Opens the sheet: for a new receipt, or for the one that is being read.
    func startScan() {
        guard owner != nil else { return }
        shown = nil
        if scan == nil { scan = ReceiptScan() }
        isSheetShown = true
    }

    func setPhotos(_ photos: [Data]) {
        guard scan != nil, scan?.phase != .reading else { return }
        scan = ReceiptScan(photos: photos)
    }

    /// Retake: the photos go.
    func retake() { setPhotos([]) }

    var canRead: Bool { scan.map { $0.phase != .reading && (1...ReceiptPhoto.most).contains($0.photos.count) } ?? false }

    func read() {
        guard canRead, var scan else { return }
        // An answer of ours that can't be used would come back under the same id.
        if scan.phase == .failed(.unusableAnswer) || scan.phase == .notReceipt { scan.call = AICall() }
        scan.phase = .reading
        self.scan = scan
        let (generation, call, photos) = (resetCount, scan.call, scan.photos)
        reading = Task {
            let phase: ReceiptScan.Phase
            var draft: ReceiptDraft?
            do {
                draft = try await service.read(photos, call)
                phase = .notReceipt
            } catch {
                phase = .failed(AIFailure(error))
            }
            // Signed out, stopped or something else by now.
            guard generation == resetCount, self.scan?.call == call, self.scan?.phase == .reading else { return }
            let isWatched = isSheetShown && shown == nil
            if let draft {
                drafts.insert(draft, at: 0)
                self.scan = nil
                if isWatched { shown = draft.id } else { onNews(.read(draft.id)) }
            } else {
                self.scan?.phase = phase
                if !isWatched { onNews(.notRead) }
            }
        }
    }

    /// The photos stay, to read them again.
    func stopReading() {
        guard let call = scan?.call, scan?.phase == .reading else { return }
        reading?.cancel()
        scan = ReceiptScan(photos: scan?.photos ?? [])
        Task { [service] in _ = await service.giveUp(call) }
    }

    /// The sheet is closed. A reading goes on, and what couldn't be read is still there next time.
    func sheetClosed() {
        isSheetShown = false
        shown = nil
        if scan?.phase == .choosing || scan?.phase == .notReceipt { scan = nil }
    }

    // MARK: Checking

    func draft(_ id: ReceiptDraft.ID) -> ReceiptDraft? { drafts.first { $0.id == id } }

    /// Opens a receipt that waits. One that may be with the backend already can only be looked at.
    func open(_ id: ReceiptDraft.ID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        if drafts[index].status == .waiting, !drafts[index].mayBeSaved { drafts[index].status = .checking }
        shown = id
        isSheetShown = true
    }

    func change(_ id: ReceiptDraft.ID, _ change: (inout ReceiptDraft) -> Void) {
        guard let index = drafts.firstIndex(where: { $0.id == id }), drafts[index].status == .checking else { return }
        var draft = drafts[index]
        change(&draft)
        guard draft != drafts[index] else { return }
        draft.isRefused = false
        drafts[index] = draft
    }

    /// Saves it, now or when there is internet. Ends when it is saved, or has to wait, or somebody has to look again.
    func save(_ id: ReceiptDraft.ID) async {
        guard let index = drafts.firstIndex(where: { $0.id == id }), drafts[index].canSave else { return }
        drafts[index].isRefused = false
        drafts[index].status = .waiting
        await send()
    }

    /// Throws away what isn't saved. False when the backend may have it and can't be asked.
    func discard(_ id: ReceiptDraft.ID) async -> Bool {
        let generation = resetCount
        // It may be on its way.
        while let sending { await sending.value }
        guard generation == resetCount else { return true }
        // Saved while it was on its way: thrown away all the same.
        let mayBeSaved = draft(id)?.mayBeSaved ?? true
        if mayBeSaved {
            guard await delete(id, undoPantry: true) else { return false }
        }
        guard generation == resetCount else { return true }
        drafts.removeAll { $0.id == id }
        return true
    }

    /// Fills in who saved the receipt that this one looks like, and when.
    func findTwin(of id: ReceiptDraft.ID) async {
        guard let twin = draft(id)?.twin, twin.info == nil, let other = twin.id else { return }
        let known = receipts.first { $0.id == other }
        guard let info = if let known { known } else { try? await service.receipt(other).info } else { return }
        change(id) { if $0.twin?.id == other { $0.twin?.info = info } }
    }

    // MARK: Sending

    /// Sends the receipts that wait. Those it can't send stay for the next time.
    func send() async {
        while let running = sending { await running.value }
        guard owner != nil, drafts.contains(where: { $0.status == .waiting }) else { return }
        let generation = resetCount
        let task = Task { await sendAll(generation) }
        sending = task
        await task.value
    }

    private func sendAll(_ generation: Int) async {
        defer { if generation == resetCount { sending = nil } }
        var tried: Set<ReceiptDraft.ID> = []
        while generation == resetCount, let draft = drafts.first(where: { $0.status == .waiting && !tried.contains($0.id) }) {
            tried.insert(draft.id)
            // Before it goes: iOS may end the app before there is an answer.
            set(draft.id) { $0.mayBeSaved = true }
            do {
                let saved = try await service.save(draft)
                guard generation == resetCount else { return }
                changeCount += 1
                revision += 1
                drafts.removeAll { $0.id == draft.id }
                show(saved.info)
                Task { await onSaved(saved) }
            } catch {
                guard generation == resetCount else { return }
                guard keepSending(after: error, draft) else { return }
            }
        }
    }

    /// Whether the next one can go. Never drops a receipt, unless somebody has deleted it.
    private func keepSending(after error: Error, _ draft: ReceiptDraft) -> Bool {
        switch error as? APIError {
        case .refused(.gone):
            drafts.removeAll { $0.id == draft.id }
            onNews(.deleted)
            return true
        case .refused(let code):
            needsLook(draft.id) { draft in
                switch code {
                case .receiptExists: draft.twin = ReceiptDraft.Twin(id: code.about)
                case .unknownProduct:
                    // Without its id, any of them may be the one.
                    for line in draft.lines where line.product != nil && (code.about == nil || line.product?.id == code.about) {
                        draft.change(line.id) { $0.loseProduct() }
                    }
                default: draft.isRefused = true
                }
            }
            return true
        case .tooLarge:
            needsLook(draft.id) { $0.isRefused = true }
            return true
        case .signedOut, .noHousehold:
            // An answer, so it isn't saved. It waits for this person to be back.
            set(draft.id) { $0.mayBeSaved = draft.mayBeSaved }
            return false
        case .later, .unreadable:
            sendLater()
            return true
        case nil:
            // It never went out, so it can still be changed.
            if [.offline, .unavailable].contains(AIFailure(error)), error is URLError { set(draft.id) { $0.mayBeSaved = draft.mayBeSaved } }
            if !Self.isCancellation(error) { sendLater() }
            return false
        }
    }

    /// The backend's answer means that it isn't saved.
    private func needsLook(_ id: ReceiptDraft.ID, _ problem: (inout ReceiptDraft) -> Void) {
        set(id) { draft in
            (draft.status, draft.mayBeSaved) = (.checking, false)
            problem(&draft)
        }
        if !(isSheetShown && shown == id) { onNews(.needsLook(id)) }
    }

    private func set(_ id: ReceiptDraft.ID, _ change: (inout ReceiptDraft) -> Void) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        var draft = drafts[index]
        change(&draft)
        drafts[index] = draft
    }

    private func show(_ info: ReceiptInfo) {
        receipts.removeAll { $0.id == info.id }
        let index = receipts.firstIndex { ($0.date, $0.createdAt) < (info.date, info.createdAt) } ?? receipts.count
        receipts.insert(info, at: index)
    }

    /// The phone may think it has internet when the shop's signal is too weak, so a new connection isn't enough.
    private func sendLater() {
        retry?.cancel()
        retry = Task {
            try? await Task.sleep(for: retryTime)
            if !Task.isCancelled { await send() }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// For tests: waits until reading and sending have ended.
    func wait() async {
        await reading?.value
        while let sending { await sending.value }
    }
}
