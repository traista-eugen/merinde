#if DEBUG
import Foundation

/// Made-up prices for SwiftUI previews and sample mode (`SampleMode`). `-samplePrices` picks what is known: `none`, `euro`
/// (something was bought in euro too), `one` (no two shops are worth it) or `fail`. Debug builds only.
struct PreviewPriceService: PriceService {
    /// The sample list, so that the shops cost about what is on it.
    var list: any ShoppingListService = PreviewShoppingListService()
    var isEmpty = false

    private var mode: String? { isEmpty ? "none" : UserDefaults.standard.string(forKey: "samplePrices") }

    private func answer() async throws {
        try await Task.sleep(for: .milliseconds(300))
        if mode == "fail" { throw URLError(.timedOut) }
    }

    private static let ro = AppLocale.language == "ro"
    private static func name(_ en: String, _ ro: String) -> String { Self.ro ? ro : en }
    private static let cream = ReceiptProduct(id: UUID(uuidString: "77777777-0000-0000-0000-000000000001")!, name: name("Sour cream 20%", "Smântână 20%"))
    private static let eggs = ReceiptProduct(id: UUID(uuidString: "77777777-0000-0000-0000-000000000002")!, name: name("Eggs", "Ouă"))

    /// The product of a sample in the pantry or on the list, so that its prices open from there.
    static func product(_ name: String) -> UUID? { [cream, eggs].first { $0.name == name }?.id }

    func spending(by period: SpendingPeriod, today: Day) async throws -> [Spending] {
        try await answer()
        if mode == "none" { return [] }
        func make(_ currency: String, _ totals: [Int], _ soFar: Int, _ shops: [(String?, Int)]) -> Spending {
            let calendar = Calendar(identifier: .gregorian)
            let start = calendar.dateInterval(of: period == .week ? .weekOfYear : .month, for: today.date)!.start
            return Spending(currency: currency, previousSoFar: soFar, periods: totals.enumerated().map { index, total in
                let from = calendar.date(byAdding: period == .week ? .weekOfYear : .month, value: index - 5, to: start)!
                let to = calendar.date(byAdding: period == .week ? .weekOfYear : .month, value: 1, to: from)!
                return Spending.Period(
                    from: Day(from), to: Day(to).adding(days: -1), total: total, receipts: 4,
                    shops: shops.map { Spending.Shop(chain: $0.0, total: total * $0.1 / 100) })
            })
        }
        let shops: [(String?, Int)] = [("Lidl", 50), ("Kaufland", 32), ("Mega Image", 15), (nil, 3)]
        let lei = period == .month
            ? make("RON", [96_210, 108_840, 90_100, 102_450, 114_930, 128_400], 118_900, shops)
            : make("RON", [31_020, 0, 27_450, 35_580, 29_900, 21_870], 24_300, shops)
        return mode == "euro" ? [lei, make("EUR", [0, 0, 0, 0, 0, 4_360], 0, [("Spar", 100)])] : [lei]
    }

    func changes(today: Day) async throws -> PriceChanges {
        try await answer()
        guard mode != "none" else { return PriceChanges(currency: "RON", changes: []) }
        return PriceChanges(currency: "RON", changes: [
            ProductPriceChange(product: Self.cream, change: Self.change(today)),
            ProductPriceChange(product: Self.eggs, change: PriceChange(
                chain: "Kaufland", boughtOn: today.adding(days: -30), unit: .pc, was: 140, now: 125, percent: -11, seenIn: today.adding(days: -5))),
        ])
    }

    private static func change(_ today: Day) -> PriceChange {
        PriceChange(chain: "Lidl", boughtOn: today.adding(days: -40), unit: .kg, was: 3745, now: 4145, percent: 11, seenIn: today.adding(days: -4))
    }

    func prices(of product: UUID, today: Day) async throws -> ProductPrices {
        try await answer()
        guard mode != "none", [Self.cream.id, Self.eggs.id].contains(product) else {
            return ProductPrices(product: Self.cream, currency: "RON", unit: nil, cheapest: nil, sinceLast: nil, shops: [])
        }
        let isEggs = product == Self.eggs.id
        func shop(_ chain: String, _ prices: [Int?], pack: Double, now: Bool = true, card: Bool = false) -> ProductPrices.Shop {
            let points = prices.enumerated().compactMap { index, price in
                price.map { ProductPrices.Point(week: today.adding(days: (index - prices.count) * 14), price: $0) }
            }
            return ProductPrices.Shop(
                chain: chain, now: now ? points.last!.price : nil,
                latest: ProductPrices.Latest(
                    week: points.last!.week, unitPrice: points.last!.price, paid: Int(Double(points.last!.price) * (isEggs ? pack : pack / 1000)), regular: nil,
                    usesLoyaltyCard: card, pack: Pack(amount: pack, unit: isEggs ? .pc : .g)),
                points: points)
        }
        if isEggs {
            return ProductPrices(
                product: Self.eggs, currency: "RON", unit: .pc, cheapest: "Kaufland",
                sinceLast: PriceChange(
                    chain: "Kaufland", boughtOn: today.adding(days: -30), unit: .pc, was: 140, now: 125, percent: -11, seenIn: today.adding(days: -5)),
                shops: [
                    shop("Kaufland", [145, 145, 140, 140, 130, 125], pack: 10), shop("Lidl", [139, nil, 139, 139, 135, 135], pack: 10, card: true),
                ])
        }
        return ProductPrices(
            product: Self.cream, currency: "RON", unit: .kg, cheapest: "Kaufland", sinceLast: Self.change(today),
            shops: [
                shop("Kaufland", [3795, 3795, nil, 3695, 3595, 3475], pack: 400, card: true),
                shop("Lidl", [3745, 3745, 3745, 3745, 4145, 4145], pack: 200),
                shop("Mega Image", [4095, nil, 4095, 4245, 4245, 4245], pack: 200),
                shop("Penny", [3990, nil, nil, nil, nil, nil], pack: 370, now: false),
            ])
    }

    func listPrices(today: Day) async throws -> ListPrices {
        try await answer()
        let open = try await list.items().filter { !$0.isTicked }
        guard mode != "none", open.count >= 2 else { return ListPrices(currency: "RON", items: open.count, cheapest: nil, shops: [], split: nil) }
        let half = open.count / 2, ids = open.map(\.id)
        return ListPrices(
            currency: "RON", items: open.count, cheapest: "Lidl",
            shops: [
                ListPrices.Shop(chain: "Lidl", total: 8790, priced: open.count - 1), ListPrices.Shop(chain: "Kaufland", total: 8990, priced: open.count),
                ListPrices.Shop(chain: "Mega Image", total: 9710, priced: half),
            ],
            split: mode == "one" ? nil : ListPrices.Split(
                saves: 610, total: 7810,
                parts: [
                    ListPrices.Part(chain: "Kaufland", total: 4130, items: Array(ids[..<half])),
                    ListPrices.Part(chain: "Lidl", total: 3680, items: Array(ids[half..<(ids.count - 1)])),
                ],
                leftOut: [ids[ids.count - 1]]))
    }
}
#endif
