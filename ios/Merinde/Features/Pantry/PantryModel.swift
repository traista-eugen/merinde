import Foundation
import Observation

/// A screen pushed in the Pantry tab.
enum PantryRoute: Hashable {
    case item(PantryItem.ID)
    /// From a reminder.
    case useSoon
}

enum PantryState: Equatable {
    case loading
    case loaded
    /// The first load failed; there is nothing to show.
    case failed(String)
}

/// Owns the household's pantry.
@MainActor
@Observable
final class PantryModel {
    private(set) var state: PantryState = .loading
    private(set) var items: [PantryItem] = []
    private(set) var errorMessage: String?
    /// The Pantry tab's navigation, so a reminder can open a screen there.
    var path: [PantryRoute] = []
    /// Goes up when something was saved, so an item's history can follow.
    private(set) var revision = 0

    @ObservationIgnored let service: any PantryService
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0

    /// Edits that show already and aren't saved yet.
    private struct Unsaved {
        var edit = PantryEdit()
        /// What to go back to when saving fails.
        var before: PantryStock
        /// Counts the edits, so only the last one is sent.
        var count = 0
        var task: Task<Void, Never>?
    }

    @ObservationIgnored private var unsaved: [PantryItem.ID: Unsaved] = [:]
    /// Taps on the stepper closer together than this are saved as one change.
    @ObservationIgnored private let editDelay: Duration

    init(service: any PantryService, editDelay: Duration = .milliseconds(600)) {
        self.service = service
        self.editDelay = editDelay
    }

    func item(_ id: PantryItem.ID) -> PantryItem? { items.first { $0.id == id } }

    func sections(matching search: String = "", today: Day = Day()) -> [(section: PantrySection, items: [PantryItem])] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return PantrySection.sort(
            items.filter { item in words.allSatisfy { item.name.localizedStandardContains($0) } }, today: today)
    }

    /// A failed refresh keeps the items on screen.
    func load() async {
        let (generation, changes) = (resetCount, changeCount)
        do {
            let latest = try await service.items()
            guard generation == resetCount else { return }
            guard changes == changeCount else { return await load() }
            items = latest
            for (id, entry) in unsaved { set(id) { entry.edit.applied(to: $0) } }
            state = .loaded
            errorMessage = nil
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load your pantry. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
    }

    /// Shows the change at once and saves it a moment later, with any that follow in between.
    func edit(_ id: PantryItem.ID, _ change: PantryEdit) {
        guard let item = item(id) else { return }
        var entry = unsaved[id] ?? Unsaved(before: item.stock)
        let previous = entry.task
        entry.edit = entry.edit.merged(with: change)
        entry.count += 1
        let count = entry.count
        entry.task = Task {
            try? await Task.sleep(for: editDelay)
            // One at a time, so an older amount can't arrive after a newer one.
            await previous?.value
            if unsaved[id]?.count == count { await save(id) }
        }
        unsaved[id] = entry
        changeCount += 1
        errorMessage = nil
        set(id) { change.applied(to: $0) }
    }

    private func save(_ id: PantryItem.ID) async {
        guard let entry = unsaved[id] else { return }
        let generation = resetCount
        do {
            let saved = try await service.edit(id, entry.edit)
            guard generation == resetCount else { return }
            changeCount += 1
            revision += 1
            if unsaved[id]?.count == entry.count {
                unsaved[id] = nil
                set(id) { _ in saved }
            } else {
                unsaved[id]?.before = saved
            }
        } catch {
            // Edits made meanwhile are sent next, with this one.
            guard generation == resetCount, unsaved[id]?.count == entry.count else { return }
            unsaved[id] = nil
            changeCount += 1
            set(id) { _ in entry.before }
            errorMessage = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't save the change. Try again.")
        }
    }

    private func set(_ id: PantryItem.ID, _ change: (PantryStock) -> PantryStock) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].stock = change(items[index].stock)
    }

    /// False when it is still there.
    func delete(_ id: PantryItem.ID) async -> Bool {
        let generation = resetCount
        do {
            try await service.delete(id)
            guard generation == resetCount else { return true }
            changeCount += 1
            unsaved[id] = nil
            items.removeAll { $0.id == id }
            return true
        } catch {
            if generation == resetCount { errorMessage = String(localized: "Couldn't delete it. Try again.") }
            return false
        }
    }

    /// Waits until every edit is saved or taken back.
    func waitForEdits() async {
        while let task = unsaved.values.first?.task { await task.value }
    }

    /// Saves the changes together, then shows the pantry as saved. `undo(batch)` takes them back.
    /// Returns how many items changed.
    @discardableResult
    func apply(_ changes: [PantryChange], batch: UUID) async throws -> Int {
        let generation = resetCount
        await waitForEdits()
        let count = try await service.change(changes, batch: batch)
        guard generation == resetCount else { return count }
        changeCount += 1
        revision += 1
        await load()
        return count
    }

    /// Shows an item as gone at once. The batch for Undo, or nil when it couldn't be saved and is back.
    func take(_ id: PantryItem.ID, _ action: PantryAction) async -> UUID? {
        await waitForEdits()
        guard let before = item(id)?.stock else { return nil }
        let (generation, batch) = (resetCount, UUID())
        changeCount += 1
        set(id) { stock in
            var stock = stock
            if case .quantity(_, let unit) = stock.amount { stock.amount = .quantity(0, unit) } else { stock.amount = .level(.out) }
            return stock
        }
        do {
            try await apply([.take(id, action, nil)], batch: batch)
            return batch
        } catch {
            if generation == resetCount {
                changeCount += 1
                set(id) { _ in before }
            }
            return nil
        }
    }

    /// False when it couldn't be taken back.
    @discardableResult
    func undo(_ batch: UUID) async -> Bool {
        let generation = resetCount
        do {
            try await service.undo(batch: batch)
            guard generation == resetCount else { return true }
            changeCount += 1
            revision += 1
            await load()
            return true
        } catch {
            guard generation == resetCount, !Self.isCancellation(error) else { return true }
            await load()
            errorMessage = String(localized: "Couldn't undo. Check the pantry and try again.")
            return false
        }
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        state = .loading
        items = []
        path = []
        unsaved = [:]
        errorMessage = nil
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// One go at updating the pantry: the typed or dictated text, what was read from it, and saving it.
@MainActor
@Observable
final class QuickAddModel {
    enum Phase: Equatable {
        case typing
        case reading
        case checking
        case failed(AIFailure)
    }

    /// The backend's limit.
    static let maxLength = 4000

    var text = ""
    var drafts: [DraftItem] = []
    private(set) var phase = Phase.typing
    private(set) var isSaving = false
    private(set) var saveError: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Kept for a retry, so changes whose answer got lost aren't made twice.
    @ObservationIgnored private var batch = UUID()
    /// Read last, without an answer yet.
    @ObservationIgnored private var asked: (text: String, call: AICall, service: any PantryService)?

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    // Unicode scalars, as the backend counts them.
    var isTooLong: Bool { trimmedText.unicodeScalars.count > Self.maxLength }
    var canRead: Bool { !trimmedText.isEmpty && !isTooLong }
    var changes: [PantryChange] { drafts.compactMap(\.change) }
    var canSave: Bool {
        !changes.isEmpty && drafts.allSatisfy { ($0.change == nil || $0.isValid) && !isRepeated($0) } && !isSaving
    }

    /// The backend changes a food once at a time.
    func isRepeated(_ draft: DraftItem) -> Bool {
        guard draft.action != .add, let target = draft.target,
            let first = drafts.first(where: { $0.action != .add && $0.target?.id == target.id })
        else { return false }
        return first.id != draft.id
    }

    func read(with service: any PantryService, items: [PantryItem]) {
        guard canRead, phase != .reading else { return }
        phase = .reading
        saveError = nil
        let text = trimmedText
        // The same text again is the same request, in case only the answer got lost.
        if asked?.text != text {
            giveUp()
            asked = (text, AICall(), service)
        }
        let call = asked!.call
        task = Task {
            do {
                let found = try await service.read(text, call, isShoppingList: false)
                if Task.isCancelled { return }
                drafts = found.map { draft in
                    var draft = draft
                    draft.look(in: items)
                    return draft
                }
                batch = UUID()
                asked = nil
                phase = .checking
            } catch {
                if !Task.isCancelled { phase = .failed(AIFailure(error)) }
            }
        }
    }

    /// Back to the text, which stays as it was.
    func backToText() {
        task?.cancel()
        task = nil
        giveUp()
        phase = .typing
        drafts = []
        saveError = nil
    }

    /// The household can only have two requests running.
    private func giveUp() {
        guard let asked else { return }
        self.asked = nil
        Task { _ = await asked.service.giveUp(asked.call) }
    }

    func remove(_ id: DraftItem.ID) { drafts.removeAll { $0.id == id } }

    /// The batch for Undo, or nil when saving failed and the changes are still here.
    func save(to pantry: PantryModel) async -> UUID? {
        guard canSave else { return nil }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            try await pantry.apply(changes, batch: batch)
            return batch
        } catch {
            saveError = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't save the changes. They are still here; try again.")
            return nil
        }
    }

    /// For tests: waits until reading has ended.
    func wait() async { await task?.value }
}
