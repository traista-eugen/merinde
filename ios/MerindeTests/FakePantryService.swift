import Foundation
@testable import Merinde

/// Scripted stand-in for the backend's pantry.
final class FakePantryService: PantryService, @unchecked Sendable {
    var saved: [PantryItem] = []
    var loadError: Error?
    var answer: Result<[DraftItem], Error> = .success([])
    var changeError: Error?
    var undoError: Error?
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async throws -> Void)?
    private(set) var texts: [String] = []
    private(set) var changes: [[PantryChange]] = []
    private(set) var batches: [UUID] = []
    private(set) var undone: [UUID] = []

    private(set) var calls: [AICall] = []
    /// Calls given up, and whether they were still running.
    private(set) var stopped: [AICall] = []
    var stopWorks = true

    func stop(_ call: AICall) async throws -> Bool {
        stopped.append(call)
        return stopWorks
    }

    func items() async throws -> [PantryItem] {
        let answer = saved
        try await whileWaiting?()
        if let loadError { throw loadError }
        return answer
    }

    func read(_ text: String, _ call: AICall, isShoppingList: Bool) async throws -> [DraftItem] {
        texts.append(text)
        calls.append(call)
        try await whileWaiting?()
        return try answer.get()
    }

    func change(_ changes: [PantryChange], batch: UUID) async throws -> Int {
        batches.append(batch)
        self.changes.append(changes)
        try await whileWaiting?()
        if let changeError, !losesAnswers { throw changeError }
        // The same batch again changes nothing.
        if before[batch] == nil {
            for case .take(let id, _, _) in changes where !saved.contains(where: { $0.id == id }) { throw APIError.refused(.gone) }
            before[batch] = saved
            apply(changes)
        }
        if let changeError { throw changeError }
        return changes.count
    }

    /// With `changeError`: it is saved, and only the answer gets lost.
    var losesAnswers = false
    /// The pantry before each batch that was saved.
    private var before: [UUID: [PantryItem]] = [:]

    private func apply(_ changes: [PantryChange]) {
        for change in changes {
            switch change {
            case .add(let draft):
                saved.append(PantryItem(
                    id: UUID(), name: draft.title, amount: draft.amount, expiresOn: draft.expiresOn, isEstimated: draft.isEstimated))
            case .take(let id, _, _): saved[saved.firstIndex { $0.id == id }!].stock.amount = .level(.out)
            case .cook(let id, .quantity(let less, _)):
                let index = saved.firstIndex { $0.id == id }!
                if case .quantity(let value, let unit) = saved[index].amount { saved[index].stock.amount = .quantity(max(0, value - less), unit) }
            case .cook: break
            case .set(let id, let amount): saved[saved.firstIndex { $0.id == id }!].stock.amount = amount
            }
        }
    }

    func undo(batch: UUID) async throws -> Int {
        if let undoError { throw undoError }
        undone.append(batch)
        guard let items = before.removeValue(forKey: batch) else { return 0 }
        saved = items
        return 1
    }

    func history(of id: PantryItem.ID) async throws -> [PantryEvent] { [] }

    var editError: Error?
    private(set) var edits: [PantryEdit] = []
    private(set) var deleted: [PantryItem.ID] = []

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        edits.append(change)
        try await whileWaiting?()
        if let editError, !losesAnswers { throw editError }
        guard let index = saved.firstIndex(where: { $0.id == id }) else { throw APIError.refused(.gone) }
        if let editError {
            saved[index].stock = change.applied(to: saved[index].stock)
            throw editError
        }
        saved[index].stock = change.applied(to: saved[index].stock)
        return saved[index].stock
    }

    func delete(_ id: PantryItem.ID) async throws {
        if let editError { throw editError }
        deleted.append(id)
    }
}
