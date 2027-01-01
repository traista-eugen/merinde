import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's receipts. As the backend, it saves each id once, and one that was deleted or thrown
/// away is never saved again. (Not for ever: nobody should count on it, so the phone doesn't send one it throws away.)
@MainActor
final class FakeReceiptService: ReceiptService {
    /// What a photo is read as. Nil: it isn't a receipt.
    var reading: ReceiptDraft? = FakeReceiptService.draft()
    var readError: Error?
    /// What `save` fails with, call by call.
    var saveErrors: [Error?] = []
    /// The backend has it, and the answer is lost.
    var losesAnswer = false
    var listError: Error?
    var deleteError: Error?
    /// The backend has thrown it away, and the answer is lost.
    var losesDeleteAnswer = false
    var hasMore = false
    /// What a search finds, by what was typed.
    var products: [String: [FoundProduct]] = [:]
    var productsError: Error?
    /// Runs once, while an answer is on its way.
    var meanwhile: (() async -> Void)?

    private(set) var calls: [AICall] = []
    private(set) var stopped: [AICall] = []
    private(set) var sent: [ReceiptDraft] = []
    private(set) var deleted: [(id: UUID, undoPantry: Bool)] = []
    private(set) var pages: [UUID?] = []
    private(set) var searches: [(query: String, day: Day?)] = []
    private var gone: Set<UUID> = []
    var saved: [Receipt] = []

    private func wait() async {
        let hook = meanwhile
        meanwhile = nil
        await hook?()
    }

    func read(_ photos: [Data], _ call: AICall) async throws -> ReceiptDraft? {
        calls.append(call)
        await wait()
        if let readError { throw readError }
        return reading
    }

    func stop(_ call: AICall) async throws -> Bool {
        stopped.append(call)
        return true
    }

    func save(_ draft: ReceiptDraft) async throws -> Receipt {
        sent.append(draft)
        await wait()
        if gone.contains(draft.id) { throw APIError.refused(.gone) }
        if !saveErrors.isEmpty, let error = saveErrors.removeFirst() { throw error }
        let receipt = saved.first { $0.info.id == draft.id } ?? Self.receipt(draft.id, day: draft.date!)
        if !saved.contains(receipt) { saved.append(receipt) }
        if losesAnswer {
            losesAnswer = false
            throw URLError(.timedOut)
        }
        return receipt
    }

    func receipts(before: ReceiptInfo.ID?) async throws -> (receipts: [ReceiptInfo], hasMore: Bool) {
        pages.append(before)
        let answer = saved.map(\.info)
        await wait()
        if let listError { throw listError }
        return (answer, hasMore)
    }

    func receipt(_ id: ReceiptInfo.ID) async throws -> Receipt {
        guard let receipt = saved.first(where: { $0.info.id == id }) else { throw APIError.refused(.gone) }
        return receipt
    }

    func delete(_ id: ReceiptInfo.ID, undoPantry: Bool) async throws {
        await wait()
        if let deleteError { throw deleteError }
        gone.insert(id)
        saved.removeAll { $0.info.id == id }
        deleted.append((id, undoPantry))
        if losesDeleteAnswer { throw URLError(.timedOut) }
    }

    func products(matching query: String, on date: Day?) async throws -> [FoundProduct] {
        await note(query, date)
        if let productsError { throw productsError }
        return products[query] ?? []
    }

    /// Several searches go out at once.
    @MainActor private func note(_ query: String, _ day: Day?) async {
        searches.append((query, day))
        await wait()
    }

    nonisolated static func draft(_ lines: [ReceiptLine] = [line()]) -> ReceiptDraft {
        ReceiptDraft(
            id: UUID(), requestID: UUID(), chain: "Lidl", branch: nil, country: "RO", date: Day(), time: nil, currency: "RON",
            total: lines.reduce(0) { $0 + $1.kind.signed($1.paid ?? 0) }, lines: lines)
    }

    nonisolated static func line(_ name: String = "Unt", paid: Int = 500, allergens: [String] = [], hidden: [String] = [], ticked: UUID? = nil) -> ReceiptLine {
        ReceiptLine(
            rawText: "UNT 200G", product: ReceiptProduct(id: UUID(), name: name), name: name, pack: Pack(amount: 200, unit: .g), paid: paid,
            allergens: allergens, hiddenAllergens: hidden, tickedID: ticked)
    }

    nonisolated static func receipt(_ id: UUID = UUID(), day: Day = Day()) -> Receipt {
        Receipt(
            info: ReceiptInfo(
                id: id, chain: "Lidl", branch: nil, date: day, time: nil, currency: "RON", total: 500, saved: 0, items: 1, createdBy: nil,
                createdAt: Date(timeIntervalSince1970: 0)),
            difference: 0, lines: [])
    }
}
