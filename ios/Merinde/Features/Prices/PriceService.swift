import Foundation

/// What was spent, and what things cost ([addresses](../../../../docs/api.md#spending-and-prices)).
protocol PriceService: Sendable {
    /// One entry per currency; none without receipts.
    func spending(by period: SpendingPeriod, today: Day) async throws -> [Spending]
    func changes(today: Day) async throws -> PriceChanges
    func prices(of product: UUID, today: Day) async throws -> ProductPrices
    /// Of what isn't ticked.
    func listPrices(today: Day) async throws -> ListPrices
}

struct APIPriceService: PriceService {
    let client: APIClient

    func spending(by period: SpendingPeriod, today: Day) async throws -> [Spending] {
        struct Reply: Decodable {
            struct Row: Decodable {
                struct Period: Decodable {
                    struct Shop: Decodable {
                        let chain: String?
                        let total: Int
                    }
                    let from: Day
                    let to: Day
                    let total: Int
                    let receipts: Int
                    let shops: [Shop]
                }
                let currency: String
                let previous_so_far: Int
                let periods: [Period]
            }
            let currencies: [Row]
        }
        let reply: Reply = try await client.call(
            .get, "v1/spending", query: [URLQueryItem(name: "period", value: period.rawValue), Self.today(today)])
        return reply.currencies.map { row in
            Spending(currency: row.currency, previousSoFar: row.previous_so_far, periods: row.periods.map { period in
                Spending.Period(
                    from: period.from, to: period.to, total: period.total, receipts: period.receipts,
                    shops: period.shops.map { Spending.Shop(chain: $0.chain, total: $0.total) })
            })
        }
    }

    func changes(today: Day) async throws -> PriceChanges {
        struct Reply: Decodable {
            let currency: String
            let changes: [ChangeRow]
        }
        let reply: Reply = try await client.call(.get, "v1/price-changes", query: [Self.today(today)])
        return PriceChanges(currency: reply.currency, changes: reply.changes.compactMap { row in
            row.product.map { ProductPriceChange(product: $0, change: row.change) }
        })
    }

    func prices(of product: UUID, today: Day) async throws -> ProductPrices {
        struct Reply: Decodable {
            struct Shop: Decodable {
                struct Latest: Decodable {
                    let week: Day
                    let unit_price: Int
                    let paid: Int
                    let regular: Int?
                    let loyalty_card: Bool
                    let pack: Pack?
                }
                struct Point: Decodable {
                    let week: Day
                    let unit_price: Int
                }
                let chain: String
                let now: Int?
                let latest: Latest
                let points: [Point]
            }
            let product: ReceiptProduct
            let currency: String
            let price_unit: PantryUnit?
            let cheapest: String?
            let since_last: ChangeRow?
            let shops: [Shop]
        }
        let reply: Reply = try await client.call(.get, "v1/products/\(product)/prices", query: [Self.today(today)])
        return ProductPrices(
            product: reply.product, currency: reply.currency, unit: reply.price_unit, cheapest: reply.cheapest, sinceLast: reply.since_last?.change,
            shops: reply.shops.map { shop in
                ProductPrices.Shop(
                    chain: shop.chain, now: shop.now,
                    latest: ProductPrices.Latest(
                        week: shop.latest.week, unitPrice: shop.latest.unit_price, paid: shop.latest.paid, regular: shop.latest.regular,
                        usesLoyaltyCard: shop.latest.loyalty_card, pack: shop.latest.pack),
                    points: shop.points.map { ProductPrices.Point(week: $0.week, price: $0.unit_price) })
            })
    }

    func listPrices(today: Day) async throws -> ListPrices {
        struct Reply: Decodable {
            struct Shop: Decodable {
                let chain: String
                let total: Int
                let priced: Int
            }
            struct Split: Decodable {
                struct Shop: Decodable {
                    let chain: String
                    let total: Int
                    let items: [UUID]
                }
                let saves: Int
                let total: Int
                let shops: [Shop]
                let left_out: [UUID]
            }
            let currency: String
            let items: Int
            let cheapest: String?
            let shops: [Shop]
            let split: Split?
        }
        let reply: Reply = try await client.call(.get, "v1/list/shops", query: [Self.today(today)])
        return ListPrices(
            currency: reply.currency, items: reply.items, cheapest: reply.cheapest,
            shops: reply.shops.map { ListPrices.Shop(chain: $0.chain, total: $0.total, priced: $0.priced) },
            split: reply.split.map { split in
                ListPrices.Split(
                    saves: split.saves, total: split.total,
                    parts: split.shops.map { ListPrices.Part(chain: $0.chain, total: $0.total, items: $0.items) }, leftOut: split.left_out)
            })
    }

    private static func today(_ day: Day) -> URLQueryItem { URLQueryItem(name: "today", value: day.iso) }
}

private struct ChangeRow: Decodable {
    /// Not on the product's own page.
    let product: ReceiptProduct?
    let chain: String
    let bought_on: Day
    let price_unit: PantryUnit
    let was: Int
    let now: Int
    let percent: Int
    let seen_in: Day

    var change: PriceChange {
        PriceChange(chain: chain, boughtOn: bought_on, unit: price_unit, was: was, now: now, percent: percent, seenIn: seen_in)
    }
}
