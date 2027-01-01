#if DEBUG
import Foundation

/// Made-up receipts for SwiftUI previews and sample mode (`SampleMode`). Any photo is read as the same receipt from Lidl.
/// `-sampleReceipt` picks what happens: `fail` (can't be read, once), `other` (isn't a receipt, once), `old` (a year that
/// may be misread), `twin` (looks like one that is saved), `product` (a product is gone when saving, once), `offline`
/// (can't be sent). Debug builds only.
actor PreviewReceiptService: ReceiptService {
    private var saved: [Receipt]
    private var didFail = false
    private let delay: Duration
    private let mode = UserDefaults.standard.string(forKey: "sampleReceipt")

    init(empty: Bool = false, delay: Duration = .seconds(3)) {
        saved = empty ? [] : Self.samples
        self.delay = delay
    }

    private func failsOnce(_ name: String) -> Bool {
        guard mode == name, !didFail else { return false }
        didFail = true
        return true
    }

    func read(_ photos: [Data], _ call: AICall) async throws -> ReceiptDraft? {
        try await Task.sleep(for: delay)
        if failsOnce("fail") { throw AIFailure.interrupted }
        if failsOnce("other") { return nil }
        var draft = Self.draft(call: call)
        if mode == "old" { draft.date = Day(String(format: "%04d-10-27", call.today.year - 2)) }
        if mode == "twin" { draft.twin = ReceiptDraft.Twin(id: saved[0].info.id, info: saved[0].info) }
        return draft
    }

    func stop(_ call: AICall) async throws -> Bool { true }

    func save(_ draft: ReceiptDraft) async throws -> Receipt {
        if mode == "offline" { throw URLError(.notConnectedToInternet) }
        try await Task.sleep(for: .milliseconds(700))
        if let same = saved.first(where: { $0.info.id == draft.id }) { return same }
        if failsOnce("product") {
            throw APIError.refused(APIError.Code(rawValue: "unknown_product", about: draft.lines.lazy.compactMap(\.product?.id).first))
        }
        let receipt = Receipt(
            info: ReceiptInfo(
                id: draft.id, chain: draft.chain, branch: draft.branch, date: draft.date!, time: draft.time, currency: draft.currency!,
                total: draft.total!, saved: draft.saved, items: draft.lines.filter { $0.kind == .item }.count, createdBy: PreviewHouseholdService.me,
                createdAt: Date()),
            difference: draft.difference!, lines: draft.lines.map(Self.saved))
        saved.insert(receipt, at: 0)
        return receipt
    }

    func receipts(before: ReceiptInfo.ID?) async throws -> (receipts: [ReceiptInfo], hasMore: Bool) {
        let all = saved.map(\.info).sorted { ($0.date, $0.createdAt) > ($1.date, $1.createdAt) }
        return (Array(all.drop { before != nil && $0.id != before }.dropFirst(before == nil ? 0 : 1)), false)
    }

    func receipt(_ id: ReceiptInfo.ID) async throws -> Receipt {
        try await Task.sleep(for: .milliseconds(300))
        guard let receipt = saved.first(where: { $0.info.id == id }) else { throw APIError.refused(.gone) }
        return receipt
    }

    func delete(_ id: ReceiptInfo.ID, undoPantry: Bool) async throws {
        try await Task.sleep(for: .milliseconds(300))
        saved.removeAll { $0.info.id == id }
    }

    func products(matching query: String, on date: Day?) async throws -> [FoundProduct] {
        try await Task.sleep(for: .milliseconds(200))
        let words = PantryMatch.key(query)
        return Self.products.filter { PantryMatch.key($0.name).contains(words) }
    }

    // MARK: Samples

    private static let ro = AppLocale.language == "ro"
    private static func name(_ en: String, _ name: String) -> String { ro ? name : en }

    private static let products: [FoundProduct] = [
        (name("Garlic", "Usturoi"), []), (name("Garlic powder", "Usturoi granulat"), []), (name("Wild garlic", "Leurdă"), []),
        (name("Butter", "Unt"), ["milk"]), (name("Peanut butter", "Unt de arahide"), ["peanuts"]),
        (name("Sour cream 20%", "Smântână 20%"), ["milk"]), (name("Milk 3.5%", "Lapte 3,5%"), ["milk"]),
    ].map { FoundProduct(id: UUID(), name: $0.0, allergens: $0.1, packs: [Pack(amount: 200, unit: .g), Pack(amount: 400, unit: .g)], tickedID: nil) }

    private static func product(_ name: String) -> ReceiptProduct { ReceiptProduct(id: products.first { $0.name == name }?.id ?? UUID(), name: name) }

    static func draft(call: AICall = AICall()) -> ReceiptDraft {
        let milk = TickedFood(id: UUID(), name: name("Milk", "Lapte"), quantity: 2, unit: .l, level: nil)
        let eggs = TickedFood(id: UUID(), name: name("Eggs", "Ouă"), quantity: 10, unit: .pc, level: nil)
        let cream = TickedFood(id: UUID(), name: name("Sour cream", "Smântână"), quantity: 400, unit: .g, level: nil)
        func line(_ raw: String, _ en: String, _ local: String, _ paid: Int, _ make: (inout ReceiptLine) -> Void = { _ in }) -> ReceiptLine {
            let name = name(en, local)
            var line = ReceiptLine(rawText: raw, product: product(name), name: name, paid: paid)
            make(&line)
            return line
        }
        let garlic = name("Garlic", "Usturoi"), butter = name("Butter", "Unt"), milkName = name("Milk 3.5%", "Lapte 3,5%"), bag = name("Bag", "Pungă")
        return ReceiptDraft(
            id: UUID(), requestID: call.id, chain: "Lidl", branch: "Calea Moșilor", country: "RO", date: call.today, time: TimeOfDay("18:42"),
            currency: "RON", total: 9061,
            lines: [
                ReceiptLine(
                    rawText: "GARL 250G", product: product(garlic), name: garlic, pack: Pack(amount: 250, unit: .g), paid: 499, isUncertain: true),
                ReceiptLine(
                    rawText: "UNT ARAH. 340G", product: product(butter), name: butter, pack: Pack(amount: 340, unit: .g), paid: 1599,
                    allergens: ["peanuts"], hiddenAllergens: ["peanuts"]),
                ReceiptLine(
                    rawText: "LAPTE 3.5% 1L 2 x 6,99", product: product(milkName), name: milkName, quantity: 2, pack: Pack(amount: 1, unit: .l),
                    paid: 1398, allergens: ["milk"], tickedID: milk.id),
                line("OUA M 10BUC", "Eggs", "Ouă", 1249) { line in
                    line.pack = Pack(amount: 10, unit: .pc)
                    line.link(to: eggs.id)
                },
                ReceiptLine(
                    rawText: "TELEMEA VACA 400G", product: product("Telemea"), name: "Telemea", pack: Pack(amount: 400, unit: .g), paid: 1890,
                    discount: 300, discountLabel: "Lidl Plus", usesLoyaltyCard: true, allergens: ["milk"]),
                line("SPANAC 500G", "Spinach", "Spanac", 649) { $0.pack = Pack(amount: 500, unit: .g) },
                line("SMANT 20%", "Sour cream 20%", "Smântână 20%", 829),
                line("CEAPA GALB KG", "Onions", "Ceapă", 419) { ($0.quantity, $0.unit) = (1.2, .kg) },
                ReceiptLine(rawText: "PUNGA RAFIE", name: bag, paid: 50, isFood: false),
                ReceiptLine(kind: .deposit, rawText: "GARANTIE SGR", name: name("Deposit", "Garanție SGR"), paid: 100, isFood: false),
                ReceiptLine(
                    kind: .return, rawText: "RETUR AMBALAJ", name: name("Returned bottles", "Ambalaje returnate"), paid: 50, isFood: false),
            ],
            ticked: [milk, eggs, cream])
    }

    private static func saved(_ line: ReceiptLine) -> SavedReceiptLine {
        SavedReceiptLine(
            kind: line.kind, rawText: line.rawText, name: line.name, productID: PreviewPriceService.product(line.name) ?? line.product?.id ?? UUID(),
            quantity: line.quantity ?? 1, unit: line.unit, pack: line.pack, paid: line.paid ?? 0, discount: line.discount ?? 0,
            discountLabel: line.discountLabel, usesLoyaltyCard: line.usesLoyaltyCard,
            isFood: line.isFood, unitPrice: nil, priceUnit: nil, stock: line.tickedID != nil ? .fromList : line.goesToPantry ? .added : nil)
    }

    private static let samples: [Receipt] = {
        let ioana = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        return [("Lidl", "Calea Moșilor", 3, 18740, ioana), ("Kaufland", "Barbu Văcărescu", 9, 24310, PreviewHouseholdService.me), ("Mega Image", nil, 17, 5480, ioana)]
            .map { (chain: String, branch: String?, days: Int, total: Int, by: UUID) in
                let lines = draft().lines.map(saved), day = Day().adding(days: -days)
                return Receipt(
                    info: ReceiptInfo(
                        id: UUID(), chain: chain, branch: branch, date: day, time: TimeOfDay("18:42"), currency: "RON", total: total, saved: 300,
                        items: 9, createdBy: by, createdAt: day.date),
                    difference: 0, lines: lines)
            }
    }()
}
#endif
