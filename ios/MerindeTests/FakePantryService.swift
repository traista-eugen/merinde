import Foundation
@testable import Merinde

/// Scripted stand-in for the backend's pantry.
final class FakePantryService: PantryService, @unchecked Sendable {
    var saved: [PantryItem] = []
    var loadError: Error?
    var answer: Result<[DraftItem], Error> = .success([])
    var addError: Error?
    var undoError: Error?
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async throws -> Void)?
    private(set) var texts: [String] = []
    private(set) var added: [[DraftItem]] = []
    private(set) var undone: [PantryItem.ID] = []

    func items() async throws -> [PantryItem] {
        let answer = saved
        try await whileWaiting?()
        if let loadError { throw loadError }
        return answer
    }

    func read(_ text: String, household: UUID, today: Day, language: String) async throws -> [DraftItem] {
        texts.append(text)
        try await whileWaiting?()
        return try answer.get()
    }

    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem.ID] {
        if let addError { throw addError }
        added.append(drafts)
        return drafts.map { _ in UUID() }
    }

    func undoAdd(_ ids: [PantryItem.ID]) async throws {
        if let undoError { throw undoError }
        undone += ids
    }
}
