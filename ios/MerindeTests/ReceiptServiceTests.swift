import XCTest
@testable import Merinde

/// What goes to the server for receipts, and how its answers are read ([addresses](../../docs/api.md#receipts)).
final class ReceiptServiceTests: XCTestCase {
    private let server = FakeServer()
    private var service: APIReceiptService { APIReceiptService(client: server.client) }
    private var last: FakeServer.Request { server.requests.last! }
    private let id = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!
    private let tick = UUID(uuidString: "BBBBBBBB-1111-1111-1111-111111111111")!

    private var info: String {
        """
        "id":"\(id)","chain":"Lidl","branch":null,"date":"2026-10-27","time":"18:42","currency":"RON","total":1028,"saved":300,"items":1,
        "created_by":null,"created_at":"2026-10-27T16:45:00.123Z"
        """
    }

    private func reading(_ line: String = "", isReceipt: Bool = true) -> String {
        """
        {"is_receipt":\(isReceipt),"shop":{"chain":"Lidl","branch":"Calea Moșilor","country":"RO"},"date":"2026-10-27","is_old":false,"time":"18:42",
        "currency":"RON","total":1028,"difference":0,"saved":300,"already_saved":{\(info)},
        "ticked":[{"id":"\(tick)","name":"Smântână","quantity":null,"unit":null,"level":"have"}],"lines":[\(line)]}
        """
    }

    private var line: String {
        """
        {"kind":"item","raw_text":"SMANT 20% 400G","product":{"id":"\(id)","name":"Smântână 20%"},"name":"Smântână 20%","quantity":1,"unit":"pc",
        "pack":{"amount":400,"unit":"g"},"packs":[{"amount":400,"unit":"g"}],"shared_packs":[],"paid":529,"discount":300,"discount_label":"Lidl Plus",
        "loyalty_card":true,"is_food":true,"uncertain":false,"allergens":["milk","nuts"],"hidden_allergens":["nuts"],"ticked_id":"\(tick)"}
        """
    }

    func testReading() async throws {
        server.replies = [.json(200, reading(line))]
        let call = AICall()
        let read = try await service.read([Data([1, 2, 3]), Data([4])], call)
        XCTAssertEqual(last.line, "POST /v1/ai/receipts")
        XCTAssertEqual(last.json["photos"] as? [String], ["AQID", "BA=="])
        XCTAssertEqual((last.json["request_id"] as? String).flatMap(UUID.init), call.id)
        let draft = try XCTUnwrap(read)
        XCTAssertEqual(draft.requestID, call.id)
        XCTAssertNotEqual(draft.id, call.id, "The receipt has its own id")
        XCTAssertEqual([draft.chain, draft.branch, draft.country, draft.currency], ["Lidl", "Calea Moșilor", "RO", "RON"])
        XCTAssertEqual([draft.total, draft.saved], [1028, 300])
        XCTAssertEqual(draft.date, Day("2026-10-27"))
        XCTAssertEqual(draft.time, TimeOfDay("18:42"))
        XCTAssertEqual(draft.twin?.id, id)
        XCTAssertEqual(draft.twin?.info?.total, 1028)
        XCTAssertEqual(draft.ticked, [TickedFood(id: tick, name: "Smântână", quantity: nil, unit: nil, level: .have)])
        let line = draft.lines[0]
        XCTAssertEqual(line.allergens, ["milk", "nuts"])
        XCTAssertEqual(line.hiddenAllergens, ["nuts"])
        XCTAssertEqual(line.tickedID, tick)
        XCTAssertEqual(line.regularPrice, 829)
        XCTAssertTrue(line.needsCheck)
    }

    func testAPhotoOfSomethingElse() async throws {
        server.replies = [.json(200, """
            {"is_receipt":false,"shop":{"chain":null,"branch":null,"country":null},"date":null,"is_old":false,"time":null,"currency":null,"total":null,
            "difference":null,"saved":0,"already_saved":null,"ticked":[],"lines":[]}
            """)]
        let read = try await service.read([Data([1])], AICall())
        XCTAssertNil(read)
    }

    func testAKindThatIsNewerThanTheAppHasToBeLookedAt() async throws {
        server.replies = [.json(200, reading(line.replacing("\"item\"", with: "\"tip\"").replacing(#"["nuts"]"#, with: "[]")))]
        let read = try await service.read([Data([1])], AICall())
        XCTAssertEqual(read?.toCheck.count, 1)
    }

    func testAUnitThatIsNewerThanTheAppHidesOnlyItself() async throws {
        let odd = line.replacing(#""unit":"pc""#, with: #""unit":"oz""#).replacing(#""unit":"g""#, with: #""unit":"oz""#)
        server.replies = [.json(200, reading("\(odd),\(line)").replacing(#""unit":null,"level":"have""#, with: #""unit":"oz","level":null"#))]
        let answer = try await service.read([Data([1])], AICall())
        let draft = try XCTUnwrap(answer)
        XCTAssertEqual(draft.lines.count, 2)
        XCTAssertNil(draft.lines[0].quantity, "Nobody knows how much 1 oz is here")
        XCTAssertNil(draft.lines[0].pack)
        XCTAssertEqual(draft.lines[0].packs, [])
        XCTAssertTrue(draft.lines[0].isUncertain)
        XCTAssertFalse(draft.canSave)
        XCTAssertEqual(draft.lines[1].pack, Pack(amount: 400, unit: .g))
        XCTAssertEqual(draft.ticked, [])
    }

    func testASavedReceiptWithAUnitThatIsNewerThanTheAppIsStillSaved() async throws {
        server.replies = [.json(200, """
            {\(info),"country":"RO","difference":0,"lines":[{"kind":"item","raw_text":"SMANT","name":"Smântână","product_id":"\(id)","quantity":1,"unit":"oz",
            "pack":{"amount":4,"unit":"oz"},"paid":829,"discount":0,"discount_label":null,"loyalty_card":false,"is_food":true,"unit_price":2073,
            "price_unit":"oz","pantry":"added"}]}
            """)]
        let saved = try await service.save(FakeReceiptService.draft())
        XCTAssertNil(saved.lines[0].amountText)
        XCTAssertNil(saved.lines[0].unitPriceText("RON"))
        XCTAssertEqual(saved.lines[0].paid, 829)
    }

    func testWhatWasTickedGoesAlongOnlyForTheRightDayAndNeverAgainstThePerson() async throws {
        func sent(_ change: (inout ReceiptDraft) -> Void) async throws -> [String: Any] {
            server.replies = [.json(200, #"{\#(info),"country":"RO","difference":4,"lines":[]}"#)]
            var draft = FakeReceiptService.draft([FakeReceiptService.line(ticked: tick)])
            change(&draft)
            _ = try await service.save(draft)
            return try XCTUnwrap((last.json["lines"] as? [[String: Any]])?.first)
        }
        func ticked(_ line: [String: Any]) -> UUID? { (line["ticked_id"] as? String).flatMap(UUID.init) }
        let plain = try await sent { _ in }
        XCTAssertEqual(ticked(plain), tick)
        XCTAssertNil(plain["not_ticked"])
        let otherDay = try await sent { $0.date = Day("2026-10-20") }
        XCTAssertNil(ticked(otherDay), "The backend looks around that day by itself")
        XCTAssertNil(otherDay["not_ticked"])
        let byHand = try await sent { draft in
            draft.change(draft.lines[0].id) { $0.link(to: tick) }
            draft.date = Day("2026-10-20")
        }
        XCTAssertEqual(ticked(byHand), tick)
        let no = try await sent { draft in draft.change(draft.lines[0].id) { $0.link(to: nil) } }
        XCTAssertNil(ticked(no))
        XCTAssertEqual(no["not_ticked"] as? Bool, true)
    }

    func testSavingSendsWhatWasCheckedAndTheReceiptsOwnAllergens() async throws {
        server.replies = [.json(200, reading(line)), .json(200, #"{\#(info),"country":"RO","difference":4,"lines":[]}"#)]
        let read = try await service.read([Data([1])], AICall())
        var draft = try XCTUnwrap(read)
        let butter = FoundProduct(id: UUID(), name: "Unt", allergens: ["milk"], packs: [], tickedID: nil)
        draft.change(draft.lines[0].id) { $0.choose(butter) }
        draft.lines.append(ReceiptLine(kind: .return, rawText: "SGR", name: "SGR", paid: 50, isFood: false))
        draft.isAnother()
        let saved = try await service.save(draft)
        XCTAssertEqual(last.line.uppercased(), "PUT /V1/RECEIPTS/\(draft.id)")
        XCTAssertEqual(saved.difference, 4)
        XCTAssertEqual(saved.info.id, id)
        let body = last.json
        XCTAssertEqual((body["request_id"] as? String).flatMap(UUID.init), draft.requestID)
        XCTAssertEqual(body["save_anyway"] as? Bool, true)
        XCTAssertEqual(body["shop"] as? [String: String], ["chain": "Lidl", "branch": "Calea Moșilor", "country": "RO"])
        XCTAssertEqual([body["date"], body["time"], body["currency"]] as? [String], ["2026-10-27", "18:42", "RON"])
        XCTAssertEqual(body["total"] as? Int, 1028)
        let lines = try XCTUnwrap(body["lines"] as? [[String: Any]])
        XCTAssertEqual(lines[0]["allergens"] as? [String], ["milk", "nuts"], "Whatever product was chosen")
        XCTAssertEqual((lines[0]["product_id"] as? String).flatMap(UUID.init), butter.id)
        XCTAssertEqual(lines[0]["raw_text"] as? String, "SMANT 20% 400G")
        XCTAssertEqual([lines[0]["paid"], lines[0]["discount"]] as? [Int], [529, 300])
        XCTAssertEqual([lines[0]["loyalty_card"], lines[0]["is_food"], lines[0]["pantry"]] as? [Bool], [true, true, true])
        XCTAssertEqual(lines[0]["pack"] as? NSDictionary, ["amount": 400, "unit": "g"])
        XCTAssertEqual(lines[1]["kind"] as? String, "return")
        XCTAssertEqual(lines[1]["paid"] as? Int, 50)
        XCTAssertEqual([lines[1]["is_food"], lines[1]["pantry"]] as? [Bool], [false, false])
    }

    func testARefusalSaysWhichOne() async {
        server.replies = [.json(409, #"{"error":{"code":"receipt_exists","message":"For the log.","id":"\#(id)"}}"#)]
        let error = await thrown { _ = try await service.save(FakeReceiptService.draft()) }
        guard case .refused(let code) = error as? APIError else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(code, .receiptExists)
        XCTAssertEqual(code.about, id)
    }

    func testTheSavedOnes() async throws {
        server.replies = [.json(200, #"{"receipts":[{\#(info)}],"more":true}"#)]
        let (list, more) = try await service.receipts(before: nil)
        XCTAssertEqual(last.line, "GET /v1/receipts")
        XCTAssertNil(last.query)
        XCTAssertEqual(list.map(\.id), [id])
        XCTAssertTrue(more)
        _ = try await service.receipts(before: id)
        XCTAssertEqual(last.query, "before=\(id)")
    }

    func testOneReceipt() async throws {
        server.replies = [.json(200, """
            {\(info),"country":"RO","difference":0,"lines":[{"kind":"item","raw_text":"SMANT","name":"Smântână","product_id":"\(id)","quantity":1,"unit":"pc",
            "pack":{"amount":400,"unit":"g"},"paid":829,"discount":0,"discount_label":null,"loyalty_card":false,"is_food":true,"unit_price":2073,
            "price_unit":"kg","pantry":"from_list"}]}
            """)]
        let receipt = try await service.receipt(id)
        XCTAssertEqual(receipt.lines[0].stock, .fromList)
        XCTAssertEqual(receipt.lines[0].unitPrice, 2073)
        XCTAssertEqual(receipt.lines[0].priceUnit, .kg)
    }

    func testDeletingAsksForTheFoodOnlyWhenTold() async throws {
        server.replies = [.json(204, "")]
        try await service.delete(id, undoPantry: false)
        XCTAssertEqual(last.method, "DELETE")
        XCTAssertNil(last.query)
        try await service.delete(id, undoPantry: true)
        XCTAssertEqual(last.query, "pantry=undo")
    }

    func testSearchingProducts() async throws {
        server.replies = [.json(200, """
            {"products":[{"id":"\(id)","name":"Lapte","allergens":["milk"],"packs":[{"amount":1,"unit":"l"}],"ticked_id":"\(tick)"}]}
            """)]
        let found = try await service.products(matching: "lap", on: Day("2026-10-27"))
        XCTAssertEqual(last.query, "q=lap&date=2026-10-27")
        XCTAssertEqual(found, [FoundProduct(id: id, name: "Lapte", allergens: ["milk"], packs: [Pack(amount: 1, unit: .l)], tickedID: tick)])
    }
}
