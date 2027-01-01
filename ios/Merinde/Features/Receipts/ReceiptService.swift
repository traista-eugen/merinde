import Foundation

/// Reads, saves and lists receipts ([addresses](../../../../docs/api.md#receipts)).
protocol ReceiptService: AIService {
    /// Reads 1 to 4 JPEGs of one receipt, from top to bottom. Nothing is saved. Nil: it isn't a receipt.
    func read(_ photos: [Data], _ call: AICall) async throws -> ReceiptDraft?
    /// Saves it once, however often it is sent.
    func save(_ draft: ReceiptDraft) async throws -> Receipt
    /// The newest first; those before one that is on screen.
    func receipts(before: ReceiptInfo.ID?) async throws -> (receipts: [ReceiptInfo], hasMore: Bool)
    func receipt(_ id: ReceiptInfo.ID) async throws -> Receipt
    /// With `undoPantry`, what is left of the food it brought goes too.
    func delete(_ id: ReceiptInfo.ID, undoPantry: Bool) async throws
    /// `date` is the receipt's, for what was ticked around it.
    func products(matching query: String, on date: Day?) async throws -> [FoundProduct]
}
