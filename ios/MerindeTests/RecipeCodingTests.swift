import XCTest
@testable import Merinde

/// The shapes the backend sends and expects (supabase/functions/recipe-generate/handler.ts).
final class RecipeCodingTests: XCTestCase {
    private let ana = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!

    func testTheRequestBody() throws {
        var request = RecipeRequest(text: " pie \n", servings: 6, usePantry: false)
        request.eaters = [ana]
        let body = try json(GenerateBody(request, today: Day("2026-10-30")!, language: "ro"))
        XCTAssertEqual(body as NSDictionary, [
            "request": "pie", "locale": "ro", "servings": 6, "usePantry": false,
            "eaters": ["aaaaaaaa-1111-1111-1111-111111111111"], "today": "2026-10-30",
        ])
    }

    func testEveryoneEatingIsLeftOutOfTheBody() throws {
        let body = try json(GenerateBody(RecipeRequest(text: "pie"), today: Day("2026-10-30")!, language: "en"))
        XCTAssertNil(body["eaters"])
    }

    func testASavedReply() throws {
        let reply = try decode(GenerateReply.self, """
            {"saved":true,"recipe":{"id":"\(ana)","variantId":"\(ana)","versionId":"\(ana)","variantName":"Original","version":1,
            "title":"Pie","cover":2,"content":{"servings":4,"total_minutes":50,"ingredients":[
            {"name":"spinach","quantity":500,"unit":"g","allergens":[],"product_id":"\(ana)"},
            {"name":"salt","quantity":null,"unit":null,"allergens":[],"product_id":null}],"steps":["Bake."]}},
            "eaters":[{"userId":"\(ana)","name":"Ana"}],"allergyConflicts":[],"uncheckedAllergies":[{"person":"Ana","allergy":"kiwi"}]}
            """).generated(by: ana, at: .distantPast)
        XCTAssertEqual(reply.saved?.original?.current.number, 1)
        XCTAssertEqual(reply.saved?.original?.current.createdBy, ana)
        XCTAssertEqual(reply.content.ingredients[0].productID, ana)
        XCTAssertNil(reply.content.ingredients[1].quantity)
        XCTAssertEqual(reply.unchecked, [UncheckedAllergy(person: "Ana", allergy: "kiwi")])
    }

    func testTheEditBody() throws {
        let request = RecipeEditRequest(variantID: ana, version: 2, text: "less salt", eaters: [ana])
        let body = try json(EditBody(request, today: Day("2026-10-30")!, language: "ro"))
        XCTAssertEqual(body as NSDictionary, [
            "variantId": "aaaaaaaa-1111-1111-1111-111111111111", "version": 2, "change": "less salt", "locale": "ro",
            "eaters": ["aaaaaaaa-1111-1111-1111-111111111111"], "today": "2026-10-30",
        ])
    }

    func testTheNewVariantBody() throws {
        let request = RecipeEditRequest(variantID: ana, version: 2, text: "no eggs", eaters: nil)
        let body = try json(NewVariantBody(request, today: Day("2026-10-30")!, language: "en"))
        XCTAssertEqual(body as NSDictionary, [
            "variantId": "aaaaaaaa-1111-1111-1111-111111111111", "version": 2, "request": "no eggs", "locale": "en",
            "today": "2026-10-30",
        ])
    }

    func testANewVariantReply() throws {
        let reply = try decode(NewVariantReply.self, """
            {"saved":true,"variant":{"id":"\(ana)","name":"No eggs","version":{"id":"\(ana)","number":1,
            "content":{"servings":4,"total_minutes":50,"ingredients":[],"steps":["Bake."]},
            "changeNote":"Yogurt instead","createdBy":"\(ana)","createdAt":"2026-10-30T10:00:00+00:00"}},
            "eaters":[],"allergyConflicts":[],"uncheckedAllergies":[]}
            """).result
        XCTAssertEqual(reply.variant?.name, "No eggs")
        XCTAssertEqual(reply.variant?.current.number, 1)
        XCTAssertEqual(reply.variant?.current.changeNote, "Yogurt instead")
    }

    func testAnEditReply() throws {
        let reply = try decode(EditReply.self, """
            {"saved":true,"version":{"id":"\(ana)","number":3,"content":{"servings":4,"total_minutes":50,"ingredients":[],"steps":["Bake."]},
            "changeNote":"Less salt","createdBy":"\(ana)","createdAt":"2026-10-30T10:00:00.123456+00:00"},
            "changes":{"ingredients":[0,2],"steps":[]},"eaters":[],"allergyConflicts":[],"uncheckedAllergies":[]}
            """).result
        XCTAssertEqual(reply.version?.number, 3)
        XCTAssertEqual(reply.version?.changeNote, "Less salt")
        XCTAssertEqual(reply.version?.createdAt.timeIntervalSince1970 ?? 0, 1_793_354_400, accuracy: 1)
        XCTAssertEqual(reply.highlights, RecipeHighlights(ingredients: [0, 2]))
    }

    func testAnEditThatBreaksAnAllergy() throws {
        let reply = try decode(EditReply.self, """
            {"saved":false,"version":null,"eaters":[{"userId":"\(ana)","name":"Ana"}],
            "allergyConflicts":[{"person":"Ana","allergy":"nuts","allergen":"nuts","ingredient":"almonds","foundBy":["tag"]}],
            "uncheckedAllergies":[]}
            """).result
        XCTAssertNil(reply.version)
        XCTAssertEqual(reply.conflicts.map(\.person), ["Ana"])
    }

    func testAConflictingReplyIsNotSaved() throws {
        let reply = try decode(GenerateReply.self, """
            {"saved":false,"recipe":{"id":null,"variantId":null,"versionId":null,"variantName":"Original","version":1,
            "title":"Trout","cover":5,"content":{"servings":4,"total_minutes":35,"ingredients":[],"steps":["Serve with almonds."]}},
            "eaters":[],"allergyConflicts":[{"person":"Mihai","allergy":"nuts","allergen":"nuts","ingredient":"Serve with almonds.","foundBy":["step"]}],
            "uncheckedAllergies":[]}
            """).generated(by: ana, at: .distantPast)
        XCTAssertNil(reply.saved)
        XCTAssertTrue(reply.conflicts[0].isInStep)
    }

    func testARecipeRowKeepsTheNewestVersionAndSkipsEmptyVariants() throws {
        let row = try decode(RecipeRow.self, """
            {"id":"\(ana)","title":"Pie","cover_colour":2,"recipe_variant":[
            {"id":"\(ana)","name":"Original","is_favourite":true,"created_at":"2026-10-30T10:00:00+00:00","recipe_version":[
            {"id":"\(ana)","version":2,"content":{"servings":2,"total_minutes":10,"ingredients":[],"steps":[]},"created_by":null,"created_at":"2026-10-30T10:00:00+00:00"}]},
            {"id":"\(UUID())","name":"Empty","is_favourite":false,"created_at":"2026-10-30T10:00:00+00:00","recipe_version":[]}]}
            """)
        XCTAssertEqual(row.recipe?.variants.map(\.name), ["Original"])
        XCTAssertEqual(row.recipe?.original?.current.number, 2)
        XCTAssertEqual(row.recipe?.isFavourite, true)
    }

    /// Found on the real backend: one row in another shape made the whole list fail.
    func testAnUnreadableRecipeDoesNotHideTheOthers() throws {
        func row(_ content: String) -> String {
            """
            {"id":"\(UUID())","title":"Pie","cover_colour":2,"recipe_variant":[
            {"id":"\(UUID())","name":"Original","is_favourite":true,"created_at":"2026-10-30T10:00:00+00:00","recipe_version":[
            {"id":"\(UUID())","version":1,"content":\(content),"created_by":null,"created_at":"2026-10-30T10:00:00+00:00"}]}]}
            """
        }
        let good = #"{"servings":2,"total_minutes":10,"ingredients":[],"steps":[]}"#
        let rows = try decode([RecipeRow].self, "[\(row(#"{"servings":2}"#)),\(row(good))]")
        XCTAssertEqual(rows.map { $0.recipe != nil }, [false, true])
    }

    func testChangeNotesAreShownInTheReadersLanguage() {
        XCTAssertEqual(ChangeNote.text("Written from \"a \"big\" pie\""), String(localized: "Written from “\("a \"big\" pie")”"))
        XCTAssertEqual(ChangeNote.text(ChangeNote.restored(2)), String(localized: "Restored version \(2)"))
        for other in ["Fără ouă", "Restored version of grandma's", "Written from \"", ""] {
            XCTAssertEqual(ChangeNote.text(other), other)
        }
    }

    func testPantrySummarySkipsWhatIsOutAndSortsWhatExpires() throws {
        let rows = try decode([PantrySummaryRow].self, """
            [{"level":null,"expires_on":"2026-11-01","product":{"canonical_name":"dill"}},
             {"level":null,"expires_on":"2026-10-30","product":{"canonical_name":"spinach"}},
             {"level":"out","expires_on":"2026-10-30","product":{"canonical_name":"milk"}},
             {"level":"have","expires_on":null,"product":{"canonical_name":"salt"}},
             {"level":null,"expires_on":"2026-10-29","product":{"canonical_name":"old yogurt"}}]
            """)
        XCTAssertEqual(PantrySummaryRow.summary(of: rows, today: Day("2026-10-30")!), PantrySummary(itemCount: 4, expiringSoon: ["spinach", "dill"]))
    }

    func testFunctionErrors() {
        XCTAssertEqual(AIFailure(status: 502, code: "invalid_output"), .unusableAnswer)
        XCTAssertEqual(AIFailure(status: 502, code: "upstream"), .unavailable)
        XCTAssertEqual(AIFailure(status: 504, code: "timeout"), .interrupted)
        XCTAssertEqual(AIFailure(status: 400, code: "bad_request"), .refused)
        XCTAssertEqual(AIFailure(status: 403, code: "no_household"), .signedOut)
        XCTAssertEqual(AIFailure(status: 500, code: nil), .unavailable)
        XCTAssertEqual(AIFailure(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(AIFailure(URLError(.networkConnectionLost)), .interrupted)
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(text.utf8))
    }
}
