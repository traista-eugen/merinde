import Foundation

struct APIReceiptService: ReceiptService {
    let client: APIClient

    func read(_ photos: [Data], _ call: AICall) async throws -> ReceiptDraft? {
        // `Data` goes out as base64.
        let reading: ReadingRow = try await client.ask("v1/ai/receipts", call, ["photos": photos])
        return reading.is_receipt ? reading.draft(from: call) : nil
    }

    func stop(_ call: AICall) async throws -> Bool { try await client.stop(call) }

    func save(_ draft: ReceiptDraft) async throws -> Receipt {
        let saved: ReceiptRow = try await client.call(.put, "v1/receipts/\(draft.id)", body: ReceiptBody(draft))
        return saved.receipt
    }

    func receipts(before: ReceiptInfo.ID?) async throws -> (receipts: [ReceiptInfo], hasMore: Bool) {
        struct Reply: Decodable {
            let receipts: [ReceiptInfoRow]
            let more: Bool
        }
        let reply: Reply = try await client.call(
            .get, "v1/receipts", query: before.map { [URLQueryItem(name: "before", value: "\($0)")] } ?? [])
        return (reply.receipts.map(\.info), reply.more)
    }

    func receipt(_ id: ReceiptInfo.ID) async throws -> Receipt {
        let row: ReceiptRow = try await client.call(.get, "v1/receipts/\(id)")
        return row.receipt
    }

    func delete(_ id: ReceiptInfo.ID, undoPantry: Bool) async throws {
        try await client.run(.delete, "v1/receipts/\(id)", query: undoPantry ? [URLQueryItem(name: "pantry", value: "undo")] : [])
    }

    func products(matching query: String, on date: Day?) async throws -> [FoundProduct] {
        struct Reply: Decodable {
            struct Row: Decodable {
                let id: UUID
                let name: String
                let allergens: [String]
                let packs: [Known<Pack>]
                let ticked_id: UUID?
            }
            let products: [Row]
        }
        let reply: Reply = try await client.call(
            .get, "v1/products",
            query: [URLQueryItem(name: "q", value: query)] + (date.map { [URLQueryItem(name: "date", value: $0.iso)] } ?? []))
        return reply.products.map { FoundProduct(id: $0.id, name: $0.name, allergens: $0.allergens, packs: $0.packs.compactMap(\.value), tickedID: $0.ticked_id) }
    }
}

/// What this version of the app doesn't know, such as a new unit, is nil. It must not hide the rest of a receipt, or make
/// one that is saved look as if it weren't.
private struct Known<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

// MARK: Reading

private struct ReadingRow: Decodable {
    struct Shop: Decodable {
        let chain: String?
        let branch: String?
        let country: String?
    }

    struct Line: Decodable {
        let kind: String
        let raw_text: String
        let product: ReceiptProduct?
        let name: String
        let quantity: Double
        let unit: Known<PantryUnit>
        let pack: Known<Pack>?
        let packs: [Known<Pack>]
        let paid: Int
        let discount: Int
        let discount_label: String?
        let loyalty_card: Bool
        let is_food: Bool
        let uncertain: Bool
        let allergens: [String]
        let hidden_allergens: [String]
        let ticked_id: UUID?

        var line: ReceiptLine {
            let known = ReceiptLineKind(rawValue: kind)
            return ReceiptLine(
                // In another unit the number says nothing, so the person gives the amount.
                kind: known ?? .item, rawText: raw_text, product: product, name: name, quantity: unit.value == nil ? nil : quantity,
                unit: unit.value ?? .pc, pack: pack?.value, packs: packs.compactMap(\.value), paid: paid, discount: discount, discountLabel: discount_label, usesLoyaltyCard: loyalty_card, isFood: is_food,
                allergens: allergens, hiddenAllergens: hidden_allergens, tickedID: ticked_id, isUncertain: uncertain || known == nil || unit.value == nil)
        }
    }

    let is_receipt: Bool
    let shop: Shop
    let date: Day?
    let time: TimeOfDay?
    let currency: String?
    let total: Int?
    let already_saved: ReceiptInfoRow?
    let ticked: [Known<TickedFood>]
    let lines: [Line]

    func draft(from call: AICall) -> ReceiptDraft {
        ReceiptDraft(
            id: UUID(), requestID: call.id, chain: shop.chain, branch: shop.branch, country: shop.country, date: date, time: time,
            currency: currency, total: total, lines: lines.map(\.line), ticked: ticked.compactMap(\.value),
            twin: already_saved.map { ReceiptDraft.Twin(id: $0.id, info: $0.info) })
    }
}

// MARK: Saving

private struct ReceiptBody: Encodable {
    struct Shop: Encodable {
        let chain: String?
        let branch: String?
        let country: String?
    }

    struct Line: Encodable {
        let kind: ReceiptLineKind
        let raw_text: String
        let product_id: UUID?
        let name: String
        let quantity: Double?
        let unit: PantryUnit
        let pack: Pack?
        let paid: Int?
        let discount: Int?
        let discount_label: String?
        let loyalty_card: Bool
        let is_food: Bool
        let pantry: Bool
        let ticked_id: UUID?
        /// Else the backend links food of the same product or name by itself.
        let not_ticked: Bool?
        let allergens: [String]

        /// `knowsTicks` is false when the date was corrected and nobody could ask again: what was linked for another day
        /// stays out, and the backend looks around the right one.
        init(_ line: ReceiptLine, knowsTicks: Bool) {
            (kind, raw_text, product_id, name) = (line.kind, line.rawText, line.product?.id, line.name)
            // What is weighed has no pack.
            (quantity, unit, pack) = (line.quantity, line.unit, line.unit == .pc ? line.pack : nil)
            (paid, discount, discount_label, loyalty_card) = (line.paid, line.discount, line.discountLabel, line.usesLoyaltyCard)
            (is_food, pantry) = (line.isFood, line.goesToPantry)
            ticked_id = knowsTicks || line.isLinkedByHand ? line.tickedID : nil
            not_ticked = line.isNotTicked ? true : nil
            allergens = line.allergens
        }
    }

    let request_id: UUID
    let save_anyway: Bool
    let shop: Shop
    let date: Day?
    let time: TimeOfDay?
    let currency: String?
    let total: Int?
    let lines: [Line]

    init(_ draft: ReceiptDraft) {
        (request_id, save_anyway) = (draft.requestID, draft.savesAnyway)
        shop = Shop(chain: draft.chain, branch: draft.branch, country: draft.country)
        (date, time, currency, total) = (draft.date, draft.time, draft.currency, draft.total)
        lines = draft.lines.map { Line($0, knowsTicks: !draft.needsTicks) }
    }
}

// MARK: Saved ones

private struct ReceiptInfoRow: Decodable {
    let id: UUID
    let chain: String?
    let branch: String?
    let date: Day
    let time: TimeOfDay?
    let currency: String
    let total: Int
    let saved: Int
    let items: Int
    let created_by: UUID?
    let created_at: Date

    var info: ReceiptInfo {
        ReceiptInfo(
            id: id, chain: chain, branch: branch, date: date, time: time, currency: currency, total: total, saved: saved, items: items,
            createdBy: created_by, createdAt: created_at)
    }
}

private struct ReceiptRow: Decodable {
    struct Line: Decodable {
        let kind: String
        let raw_text: String
        let name: String
        let product_id: UUID?
        let quantity: Double
        let unit: Known<PantryUnit>
        let pack: Known<Pack>?
        let paid: Int
        let discount: Int
        let discount_label: String?
        let loyalty_card: Bool
        let is_food: Bool
        let unit_price: Int?
        let price_unit: Known<PantryUnit>?
        let pantry: String?

        var line: SavedReceiptLine {
            SavedReceiptLine(
                kind: ReceiptLineKind(rawValue: kind) ?? .item, rawText: raw_text, name: name, productID: product_id, quantity: quantity,
                unit: unit.value, pack: pack?.value, paid: paid, discount: discount, discountLabel: discount_label, usesLoyaltyCard: loyalty_card,
                isFood: is_food, unitPrice: unit_price, priceUnit: price_unit?.value, stock: pantry.flatMap(SavedReceiptLine.Stock.init))
        }
    }

    private struct Rest: Decodable {
        let difference: Int
        let lines: [Line]
    }

    let receipt: Receipt

    /// The keys of the list's row, and more next to them.
    init(from decoder: Decoder) throws {
        let rest = try Rest(from: decoder)
        receipt = Receipt(info: try ReceiptInfoRow(from: decoder).info, difference: rest.difference, lines: rest.lines.map(\.line))
    }
}
