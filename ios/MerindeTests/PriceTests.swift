import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's prices.
final class FakePriceService: PriceService, @unchecked Sendable {
    var error: Error?
    var listError: Error?
    var total = 10_000
    var list = FakePriceService.listPrices()
    /// Runs once, while an answer is on its way.
    var meanwhile: (() async -> Void)?
    private(set) var listCalls = 0

    private func wait() async {
        let hook = meanwhile
        meanwhile = nil
        await hook?()
    }

    func spending(by period: SpendingPeriod, today: Day) async throws -> [Spending] {
        let answer = [FakePriceService.spending(total, soFar: 5_000)]
        if period == .month { await wait() }
        if let error { throw error }
        return answer
    }

    func changes(today: Day) async throws -> PriceChanges { PriceChanges(currency: "RON", changes: []) }
    func prices(of product: UUID, today: Day) async throws -> ProductPrices { throw APIError.refused(.gone) }

    func listPrices(today: Day) async throws -> ListPrices {
        listCalls += 1
        let answer = list
        await wait()
        if let listError { throw listError }
        return answer
    }

    static func spending(_ total: Int, soFar: Int) -> Spending {
        Spending(currency: "RON", previousSoFar: soFar, periods: [
            Spending.Period(from: Day("2026-09-01")!, to: Day("2026-09-30")!, total: 99_999, receipts: 3, shops: []),
            Spending.Period(from: Day("2026-10-01")!, to: Day("2026-10-31")!, total: total, receipts: 1, shops: []),
        ])
    }

    static func listPrices(_ chain: String = "Lidl") -> ListPrices {
        ListPrices(currency: "RON", items: 2, cheapest: chain, shops: [ListPrices.Shop(chain: chain, total: 100, priced: 2)], split: nil)
    }
}

@MainActor
final class PricesModelTests: XCTestCase {
    private let service = FakePriceService()
    private lazy var model = PricesModel(service: service, waitTime: .zero)
    private let milk = ListItem(id: UUID(), productID: nil, name: "Lapte", quantity: 1, unit: .l)
    private let soap = ListItem(id: UUID(), productID: nil, name: "Săpun", quantity: nil, unit: nil)

    func testAFailedRefreshKeepsWhatWasThereAndSaysSo() async {
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        service.error = URLError(.timedOut)
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertTrue(model.isOld)
        XCTAssertEqual(model.spending[.month]?.first?.now?.total, 10_000)
        service.error = nil
        await model.load()
        XCTAssertFalse(model.isOld)
    }

    func testAFirstLoadThatFails() async {
        service.error = URLError(.timedOut)
        await model.load()
        XCTAssertEqual(model.state, .failed)
    }

    func testAnEarlierAnswerDoesNotReplaceALaterOne() async {
        let gate = Gate()
        var isWaiting = false
        service.meanwhile = {
            await MainActor.run { isWaiting = true }
            await gate.wait()
        }
        let slow = Task { await model.load() }
        await until { isWaiting }
        service.total = 20_000
        await model.load()
        gate.open()
        await slow.value
        XCTAssertEqual(model.spending[.month]?.first?.now?.total, 20_000)
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        service.meanwhile = { [model] in await model.reset() }
        await model.load()
        XCTAssertEqual(model.state, .loading)
        XCTAssertTrue(model.spending.isEmpty)
        service.meanwhile = { [model] in await model.reset() }
        await model.loadList(for: [milk])
        XCTAssertNil(model.list)
    }

    func testAFailureAfterSigningOutIsDropped() async {
        service.error = URLError(.timedOut)
        service.meanwhile = { [model] in await model.reset() }
        await model.load()
        XCTAssertEqual(model.state, .loading)
    }

    func testAnEarlierFailureSaysNothingAboutALaterAnswer() async {
        service.meanwhile = { [model, service] in
            await model.load()
            service.error = URLError(.timedOut)
        }
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertFalse(model.isOld)
    }

    func testLeavingTheTabIsNotAFailure() async {
        let gate = Gate()
        var isWaiting = false
        service.meanwhile = {
            await MainActor.run { isWaiting = true }
            await gate.wait()
        }
        let load = Task { await model.load() }
        await until { isWaiting }
        load.cancel()
        service.error = CancellationError()
        gate.open()
        await load.value
        XCTAssertEqual(model.state, .loading)
    }

    // MARK: The list

    func testAnEmptyListAsksNothing() async {
        await model.loadList(for: [milk])
        XCTAssertNotNil(model.list)
        await model.loadList(for: [])
        XCTAssertNil(model.list)
        XCTAssertEqual(service.listCalls, 1)
    }

    func testSumsOfAnotherListAreNeverShown() async {
        await model.loadList(for: [milk])
        service.listError = URLError(.notConnectedToInternet)
        await model.loadList(for: [milk])
        XCTAssertNotNil(model.list, "The same list still costs that")
        var more = milk
        more.quantity = 2
        await model.loadList(for: [more])
        XCTAssertNil(model.list)
    }

    func testOfflineOnlyTheSumsForThisListStay() async {
        await model.loadList(for: [milk, soap])
        await model.loadList(for: [soap, milk], isOffline: true)
        XCTAssertNotNil(model.list)
        await model.loadList(for: [milk], isOffline: true)
        XCTAssertNil(model.list)
        XCTAssertEqual(service.listCalls, 1)
    }

    func testNothingIsAskedWhileTicksAreOnTheirWay() async {
        await model.loadList(for: [milk], isSent: false)
        XCTAssertEqual(service.listCalls, 0)
        await model.loadList(for: [milk, soap])
        await model.loadList(for: [milk], isSent: false, isOffline: true)
        XCTAssertNil(model.list, "Offline the ticks stay on the phone, and the old sums are wrong")
    }

    func testAnEarlierFailureDoesNotHideALaterAnswer() async {
        service.meanwhile = { [model, service, soap] in
            await model.loadList(for: [soap])
            service.listError = URLError(.timedOut)
        }
        await model.loadList(for: [milk])
        XCTAssertNotNil(model.list)
    }

    func testLeavingTheTabKeepsTheSums() async {
        await model.loadList(for: [milk])
        let calls = service.listCalls
        let waiting = Task { await model.loadList(for: [milk, soap]) }
        waiting.cancel()
        await waiting.value
        XCTAssertEqual(service.listCalls, calls, "It wasn't asked for any more")
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let asked = Task { await model.loadList(for: [milk, soap]) }
        await until { service.listCalls == calls + 1 }
        asked.cancel()
        service.listError = CancellationError()
        gate.open()
        await asked.value
        XCTAssertNotNil(model.list)
    }

    func testAnAnswerForAListThatIsEmptyNowIsDropped() async {
        service.meanwhile = { [model] in await model.loadList(for: []) }
        await model.loadList(for: [milk])
        XCTAssertNil(model.list)
    }

    func testTheLatestListCounts() async {
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let slow = Task { await model.loadList(for: [milk, soap]) }
        await until { service.listCalls == 1 }
        service.list = FakePriceService.listPrices("Kaufland")
        await model.loadList(for: [milk])
        gate.open()
        await slow.value
        XCTAssertEqual(model.list?.cheapest, "Kaufland")
    }
}

/// What the numbers say. A saving or a comparison the server didn't give is never shown.
final class PriceTests: XCTestCase {
    func testThePeriodIsComparedWithTheOneBeforeUntilTheSameDay() {
        XCTAssertEqual(FakePriceService.spending(108, soFar: 100).change, 8)
        XCTAssertEqual(FakePriceService.spending(50, soFar: 100).change, -50)
        XCTAssertEqual(FakePriceService.spending(100, soFar: 100).change, 0)
        XCTAssertNil(FakePriceService.spending(100, soFar: 0).change)
        XCTAssertNil(PriceText.change(FakePriceService.spending(100, soFar: 0), .month))
        XCTAssertNil(Spending(currency: "RON", previousSoFar: 5, periods: []).change)
    }

    private func split(_ leftOut: [UUID]) -> ListPrices.Split {
        ListPrices.Split(saves: 610, total: 7810, parts: [], leftOut: leftOut)
    }

    func testInsteadOfIsTheSumOfTheSameThings() {
        XCTAssertEqual(split([]).insteadOf, 8420)
    }

    func testWhatIsLeftOutIsNamed() {
        let soap = ListItem(id: UUID(), productID: nil, name: "Soap", quantity: nil, unit: nil)
        XCTAssertNil(PriceText.leftOut(split([]), "Lidl", [soap]))
        XCTAssertNil(PriceText.leftOut(split([UUID()]), "Lidl", [soap]), "It isn't on the list any more")
        XCTAssertTrue(PriceText.leftOut(split([soap.id]), "Lidl", [soap])!.contains("Soap"))
        XCTAssertTrue(PriceText.leftOut(split([soap.id]), "Lidl", [soap])!.contains("Lidl"))
    }

    private func shop(_ chain: String, now: Int? = 1, points: Int = 2) -> ProductPrices.Shop {
        ProductPrices.Shop(
            chain: chain, now: now, latest: .init(week: Day("2026-10-05")!, unitPrice: 1, paid: 1, regular: nil, usesLoyaltyCard: false, pack: nil),
            points: (0..<points).map { .init(week: Day("2026-10-05")!.adding(days: $0 * 7), price: 1) })
    }

    private func prices(_ shops: [ProductPrices.Shop], cheapest: String? = nil) -> ProductPrices {
        ProductPrices(product: ReceiptProduct(id: UUID(), name: "A"), currency: "RON", unit: .kg, cheapest: cheapest, sinceLast: nil, shops: shops)
    }

    func testAShopKeepsItsPlaceInTheChartWhenAnotherIsCheapest() {
        XCTAssertEqual(prices([shop("Lidl"), shop("Kaufland")]).lines.map(\.chain), ["Kaufland", "Lidl"])
        XCTAssertEqual(prices([shop("Kaufland"), shop("Lidl")]).lines.map(\.chain), ["Kaufland", "Lidl"])
    }

    func testTheChartHasAtMostFourLinesOfShopsWithPoints() {
        let shops = ["A", "B", "C", "D", "E"].map { shop($0, points: $0 == "B" ? 0 : 1) }
        XCTAssertEqual(prices(shops + [shop("F")]).lines.map(\.chain), ["A", "C", "D", "E"])
    }

    func testAnOldPriceIsNotTheCheapestNow() {
        XCTAssertNil(prices([shop("Lidl", now: nil)], cheapest: "Lidl").cheapestShop)
        XCTAssertNil(prices([shop("Lidl")]).cheapestShop)
        XCTAssertEqual(prices([shop("Lidl")], cheapest: "Lidl").cheapestShop?.chain, "Lidl")
    }

    func testPercents() {
        XCTAssertTrue(PriceText.percent(11).hasPrefix("+"))
        XCTAssertFalse(PriceText.size(-11).contains("-"))
        XCTAssertFalse(PriceText.size(-11).contains("−"))
    }
}

final class PriceServiceTests: XCTestCase {
    private let server = FakeServer()
    private var service: APIPriceService { APIPriceService(client: server.client) }
    private var last: FakeServer.Request { server.requests.last! }
    private let id = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!
    private let today = Day("2026-10-30")!

    func testSpendingOfTwoCurrencies() async throws {
        server.replies = [.json(200, """
            {"currencies":[
              {"currency":"RON","previous_so_far":900,"periods":[{"from":"2026-10-01","to":"2026-10-31","total":1000,"receipts":2,
                "shops":[{"chain":"Lidl","total":700},{"chain":null,"total":300}]}]},
              {"currency":"EUR","previous_so_far":0,"periods":[{"from":"2026-10-01","to":"2026-10-31","total":50,"receipts":1,"shops":[]}]}]}
            """)]
        let spending = try await service.spending(by: .month, today: today)
        XCTAssertEqual(last.line, "GET /v1/spending")
        XCTAssertEqual(last.query, "period=month&today=2026-10-30")
        XCTAssertEqual(spending.map(\.currency), ["RON", "EUR"])
        XCTAssertEqual(spending[0].now?.shops, [.init(chain: "Lidl", total: 700), .init(chain: nil, total: 300)])
        XCTAssertEqual(spending[0].previousSoFar, 900)
    }

    private let change = #""chain":"Lidl","bought_on":"2026-09-01","price_unit":"kg","was":3745,"now":4145,"percent":11,"seen_in":"2026-10-26""#

    func testPriceChanges() async throws {
        server.replies = [.json(200, #"{"currency":"RON","changes":[{"product":{"id":"\#(id)","name":"Smântână"},\#(change)}]}"#)]
        let changes = try await service.changes(today: today)
        XCTAssertEqual(last.line, "GET /v1/price-changes")
        XCTAssertEqual(last.query, "today=2026-10-30")
        XCTAssertEqual(changes.changes.map(\.product.id), [id])
        XCTAssertEqual(changes.changes[0].change, PriceChange(
            chain: "Lidl", boughtOn: Day("2026-09-01")!, unit: .kg, was: 3745, now: 4145, percent: 11, seenIn: Day("2026-10-26")!))
    }

    func testThePricesOfAProduct() async throws {
        server.replies = [.json(200, """
            {"product":{"id":"\(id)","name":"Smântână"},"currency":"RON","price_unit":"kg","cheapest":"Lidl","since_last":{\(change)},"shops":[
              {"chain":"Lidl","now":4145,"latest":{"week":"2026-10-26","unit_price":4145,"paid":829,"regular":900,"loyalty_card":true,
               "pack":{"amount":200,"unit":"g"}},"points":[{"week":"2026-10-26","unit_price":4145}]},
              {"chain":"Penny","now":null,"latest":{"week":"2026-08-03","unit_price":3990,"paid":3990,"regular":null,"loyalty_card":false,"pack":null},
               "points":[]}]}
            """)]
        let prices = try await service.prices(of: id, today: today)
        XCTAssertEqual(last.path.uppercased(), "/V1/PRODUCTS/\(id)/PRICES")
        XCTAssertEqual(prices.sinceLast?.percent, 11)
        XCTAssertEqual(prices.cheapestShop?.now, 4145)
        XCTAssertEqual(prices.shops[0].latest, .init(
            week: Day("2026-10-26")!, unitPrice: 4145, paid: 829, regular: 900, usesLoyaltyCard: true, pack: Pack(amount: 200, unit: .g)))
        XCTAssertNil(prices.shops[1].now)
    }

    func testAProductWithoutPrices() async throws {
        server.replies = [.json(200, """
            {"product":{"id":"\(id)","name":"Smântână"},"currency":"RON","price_unit":null,"cheapest":null,"since_last":null,"shops":[]}
            """)]
        let prices = try await service.prices(of: id, today: today)
        XCTAssertNil(prices.unit)
        XCTAssertTrue(prices.shops.isEmpty)
    }

    func testTheList() async throws {
        server.replies = [.json(200, """
            {"currency":"RON","items":6,"priced":6,"cheapest":"Lidl","shops":[{"chain":"Lidl","total":8790,"priced":5,"missing":["\(id)"]}],
             "split":{"saves":610,"total":7810,"shops":[{"chain":"Kaufland","total":4130,"items":["\(id)"]},{"chain":"Lidl","total":3680,"items":[]}],
             "left_out":["\(id)"]}}
            """)]
        let prices = try await service.listPrices(today: today)
        XCTAssertEqual(last.line, "GET /v1/list/shops")
        XCTAssertEqual(prices.cheapestShop, .init(chain: "Lidl", total: 8790, priced: 5))
        XCTAssertEqual(prices.split?.insteadOf, 8420)
        XCTAssertEqual(prices.split?.leftOut, [id])
        XCTAssertEqual(prices.split?.parts.map(\.chain), ["Kaufland", "Lidl"])
    }

    func testAListTooLittleIsKnownAbout() async throws {
        server.replies = [.json(200, #"{"currency":"RON","items":6,"priced":1,"cheapest":null,"shops":[],"split":null}"#)]
        let prices = try await service.listPrices(today: today)
        XCTAssertNil(prices.cheapestShop)
        XCTAssertNil(prices.split)
    }
}
