import Foundation
import Observation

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

    @ObservationIgnored let service: any PantryService
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0

    init(service: any PantryService) {
        self.service = service
    }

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

    /// Saves the checked items and returns their ids, for Undo.
    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem.ID] {
        let generation = resetCount
        let ids = try await service.add(drafts, household: household)
        guard generation == resetCount else { return ids }
        changeCount += 1
        items += zip(ids, drafts).map { id, draft in
            PantryItem(id: id, name: draft.title, amount: draft.amount, expiresOn: draft.expiresOn, isEstimated: draft.isEstimated)
        }
        errorMessage = nil
        return ids
    }

    func undoAdd(_ ids: [PantryItem.ID]) async {
        let generation = resetCount
        do {
            try await service.undoAdd(ids)
            guard generation == resetCount else { return }
            changeCount += 1
            items.removeAll { ids.contains($0.id) }
        } catch {
            guard generation == resetCount, !Self.isCancellation(error) else { return }
            await load()
            errorMessage = String(localized: "Couldn't undo. Check the pantry and try again.")
        }
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        state = .loading
        items = []
        errorMessage = nil
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// One go at adding food: the typed or dictated text, what was read from it, and saving it.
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

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    // Unicode scalars, as the backend counts them.
    var isTooLong: Bool { trimmedText.unicodeScalars.count > Self.maxLength }
    var canRead: Bool { !trimmedText.isEmpty && !isTooLong }
    var canSave: Bool { !drafts.isEmpty && drafts.allSatisfy(\.isValid) && !isSaving }

    func read(with service: any PantryService, household: UUID) {
        guard canRead, phase != .reading else { return }
        phase = .reading
        saveError = nil
        let text = trimmedText
        task = Task {
            do {
                let found = try await service.read(text, household: household, today: Day(), language: AppLocale.language)
                if Task.isCancelled { return }
                drafts = found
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
        phase = .typing
        drafts = []
        saveError = nil
    }

    func remove(_ id: DraftItem.ID) { drafts.removeAll { $0.id == id } }

    /// The new items' ids, or nil when saving failed and the items are still here.
    func save(to pantry: PantryModel, household: UUID) async -> [PantryItem.ID]? {
        guard canSave else { return nil }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            return try await pantry.add(drafts, household: household)
        } catch {
            saveError = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't add the items. They are still here; try again.")
            return nil
        }
    }

    /// For tests: waits until reading has ended.
    func wait() async { await task?.value }
}
