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
        try await whileWaiting?()
        if let changeError { throw changeError }
        batches.append(batch)
        self.changes.append(changes)
        for change in changes {
            switch change {
            case .add(let draft):
                saved.append(PantryItem(
                    id: UUID(), name: draft.title, amount: draft.amount, expiresOn: draft.expiresOn, isEstimated: draft.isEstimated))
            case .take(let id, _, _): saved[saved.firstIndex { $0.id == id }!].stock.amount = .level(.out)
            case .cook: break
            case .set(let id, let amount): saved[saved.firstIndex { $0.id == id }!].stock.amount = amount
            }
        }
        return changes.count
    }

    func undo(batch: UUID) async throws {
        if let undoError { throw undoError }
        undone.append(batch)
    }

    func history(of id: PantryItem.ID) async throws -> [PantryEvent] { [] }

    var editError: Error?
    private(set) var edits: [PantryEdit] = []
    private(set) var deleted: [PantryItem.ID] = []

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        edits.append(change)
        try await whileWaiting?()
        if let editError { throw editError }
        let index = saved.firstIndex { $0.id == id }!
        saved[index].stock = change.applied(to: saved[index].stock)
        return saved[index].stock
    }

    func delete(_ id: PantryItem.ID) async throws {
        if let editError { throw editError }
        deleted.append(id)
    }
}
