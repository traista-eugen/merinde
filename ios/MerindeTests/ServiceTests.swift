import XCTest
@testable import Merinde

/// What goes to the server for each thing the app does, and how its answers are read
/// ([addresses](../../docs/api.md)).
final class ServiceTests: XCTestCase {
    private let server = FakeServer()
    private let me = FakeHouseholdService.me
    private let id = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!
    private let version = #"{"servings":2,"total_minutes":10,"ingredients":[],"steps":[]}"#

    private var last: FakeServer.Request { server.requests.last! }
    private func answer(_ json: String, status: Int = 200) { server.replies = [.json(status, json)] }

    // MARK: Household

    private var households: APIHouseholdService { APIHouseholdService(client: server.client) }
    private func member(_ allergies: String = "[]") -> String {
        #"{"user_id":"\#(me)","display_name":null,"role":"owner","diets":["vegan"],"allergies":\#(allergies),"allergy_checks":[]}"#
    }

    func testTheHousehold() async throws {
        answer(#"{"id":"\#(id)","name":"Popescu","meal_times":{"dinner":"19:00"},"members":[\#(member(#"["nuts"]"#))]}"#)
        let info = try await households.current()
        XCTAssertEqual(last.line, "GET /v1/household")
        XCTAssertEqual(info, HouseholdInfo(
            id: id, name: "Popescu",
            members: [HouseholdMember(userID: me, displayName: nil, role: .owner, needs: MemberNeeds(diets: ["vegan"], allergies: ["nuts"]))],
            currentUserID: me, mealTimes: [.dinner: TimeOfDay("19:00")!]))
    }

    func testTheUsualMealTimes() async throws {
        answer(#"{"id":"\#(id)","name":"Popescu","meal_times":{"lunch":"13:05"},"members":[\#(member())]}"#)
        try await households.setMealTimes([.lunch: TimeOfDay(minutes: 13 * 60 + 5), .dinner: nil])
        XCTAssertEqual(last.line, "PATCH /v1/household")
        XCTAssertEqual(last.json, ["meal_times": ["lunch": "13:05", "dinner": NSNull()] as [String: Any]])
    }

    func testNoHouseholdIsAnAnswerOnlyWhenAskedForIt() async throws {
        let told = Told()
        server.session.onNoHousehold = { told.count += 1 }
        server.replies = [.problem(403, "no_household")]
        let info = try await households.current()
        XCTAssertNil(info)
        XCTAssertEqual(told.count, 0)
        let error = await thrown { _ = try await lists.items() }
        XCTAssertEqual(error as? APIError, .noHousehold)
        XCTAssertEqual(told.count, 1, "The app has to show the setup")
    }

    func testCreatingAndJoining() async throws {
        answer(#"{"id":"\#(id)","name":"Popescu","meal_times":{},"members":[\#(member())]}"#)
        try await households.create(name: "Popescu")
        XCTAssertEqual(last.line, "POST /v1/household")
        XCTAssertEqual(last.json, ["name": "Popescu"])
        try await households.join(code: InviteCode("K7M2QX9P")!)
        XCTAssertEqual(last.line, "POST /v1/household/join")
        XCTAssertEqual(last.json, ["code": "K7M2QX9P"])
    }

    func testNeedsCountAsSavedOnlyAsTheServerHasThem() async throws {
        answer(member(#"["nuts"]"#))
        try await households.setNeeds(MemberNeeds(diets: ["vegan"], allergies: ["nuts"]))
        XCTAssertEqual(last.line, "PATCH /v1/household/me")
        XCTAssertEqual(last.json, ["diets": ["vegan"], "allergies": ["nuts"]])
        answer(member())
        let error = await thrown { try await households.setNeeds(MemberNeeds(diets: ["vegan"], allergies: ["nuts"])) }
        XCTAssertNotNil(error)
    }

    func testTheNewestInviteThatStillWorks() async throws {
        func invite(_ code: String, _ expires: String, _ uses: Int) -> String {
            #"{"id":"\#(UUID())","code":"\#(code)","expires_at":"\#(expires)","uses":\#(uses),"max_uses":5}"#
        }
        let later = "2099-01-01T00:00:00.000Z"
        answer(#"{"invites":[\#(invite("AAAAAAAA", later, 5)),\#(invite("BBBBBBBB", "2020-01-01T00:00:00Z", 0)),\#(invite("CCCCCCCC", later, 1))]}"#)
        let found = try await households.activeInvite()
        XCTAssertEqual(found?.code.rawValue, "CCCCCCCC")
        answer(invite("DDDDDDDD", later, 0))
        let made = try await households.newInvite()
        XCTAssertEqual(last.line, "POST /v1/household/invites")
        XCTAssertEqual(made.code.rawValue, "DDDDDDDD")
    }

    // MARK: Pantry

    private var pantry: APIPantryService { APIPantryService(client: server.client) }
    private var spinach: String {
        #"{"id":"\#(id)","product_id":null,"name":"Spanac","category":"vegetables_fresh","quantity":500,"unit":"g","level":null,"expires_on":"2026-11-02","expiry_estimated":true}"#
    }

    func testThePantry() async throws {
        answer(#"{"items":[\#(spinach)]}"#)
        let items = try await pantry.items()
        XCTAssertEqual(items, [PantryItem(
            id: id, name: "Spanac", category: "vegetables_fresh", amount: .quantity(500, .g), expiresOn: Day("2026-11-02"), isEstimated: true)])
    }

    func testThePantryKeepsWhatAReceiptWarnedAbout() async throws {
        answer(#"{"items":[\#(spinach.replacing(#""category""#, with: #""allergens":["milk","peanuts"],"category""#))]}"#)
        let items = try await pantry.items()
        XCTAssertEqual(items[0].allergens, ["milk", "peanuts"])
        XCTAssertNotNil(Allergen.contained(items[0].allergens))
        XCTAssertNil(Allergen.contained([]))
    }

    func testABatchOfChangesAndTakingItBack() async throws {
        answer(#"{"items":[\#(spinach)]}"#)
        let count = try await pantry.change([.take(id, .used, .quantity(200, .g))], batch: id)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(last.line, "PUT /v1/pantry/batches/\(id)")
        XCTAssertEqual(last.json, ["changes": [["action": "used", "item_id": id.uuidString, "quantity": 200, "unit": "g"] as [String: Any]]])
        answer(#"{"undone":1}"#)
        try await pantry.undo(batch: id)
        XCTAssertEqual(last.line, "DELETE /v1/pantry/batches/\(id)")
    }

    func testEditingAnItem() async throws {
        answer(spinach)
        let stock = try await pantry.edit(id, PantryEdit(expiry: .unknown))
        XCTAssertEqual(last.line, "PATCH /v1/pantry/\(id)")
        XCTAssertEqual(last.json, ["expires_on": NSNull()])
        XCTAssertEqual(stock.expiresOn, Day("2026-11-02"))
    }

    func testAnItemsHistory() async throws {
        answer(#"""
            {"events":[{"id":"\#(id)","reason":"bought","change":500,"unit":"g","level":null,"quantity_before":0,"unit_before":"g",
            "level_before":null,"user_id":"\#(me)","occurred_at":"2026-10-30T10:00:00.000Z","from_list":true}]}
            """#)
        let events = try await pantry.history(of: id)
        XCTAssertEqual(last.line, "GET /v1/pantry/\(id)/events")
        XCTAssertEqual(events.map(\.isFromList), [true])
        XCTAssertEqual(events.map(\.reason), [.bought])
    }

    // MARK: Recipes

    private var recipes: APIRecipeService { APIRecipeService(client: server.client) }
    private func versionJSON(_ number: Int, _ content: String? = nil, times: String = "null", more: String = "") -> String {
        #"""
        {"id":"\#(id)","number":\#(number),"content":\#(content ?? version),"change_note":"Less salt","created_by":null,
        "created_at":"2026-10-30T10:00:00.123Z","checks":[\#(checkJSON)],"times":\#(times)\#(more)}
        """#
    }
    private var checkJSON: String {
        #"{"user_id":"\#(me)","conflicts":[{"allergy":"alune","allergen":"nuts","ingredient":1,"step":null,"text":"alune"}],"unchecked":["kiwi"]}"#
    }
    private var check: MemberCheck {
        MemberCheck(
            userID: me, conflicts: [AllergyConflict(allergy: "alune", allergen: "nuts", ingredient: 1, step: nil, text: "alune")], unchecked: ["kiwi"])
    }
    private func recipeJSON(_ content: String? = nil) -> String {
        #"{"id":"\#(UUID())","title":"Pie","cover_colour":2,"variants":[{"id":"\#(id)","name":"Original","is_favourite":true,"current":\#(versionJSON(2, content))}]}"#
    }

    /// Found on the real backend: one row in another shape made the whole list fail.
    func testAnUnreadableRecipeDoesNotHideTheOthers() async throws {
        answer(#"{"recipes":[\#(recipeJSON(#"{"servings":2}"#)),\#(recipeJSON())]}"#)
        let found = try await recipes.recipes()
        XCTAssertEqual(found.map(\.title), ["Pie"])
        XCTAssertEqual(found.first?.original?.current.number, 2)
        XCTAssertEqual(found.first?.isFavourite, true)
        XCTAssertEqual(found.first?.original?.current.checks, [check])
        XCTAssertEqual(found.first?.editedAt.timeIntervalSince1970 ?? 0, 1_793_354_400.123, accuracy: 0.001)
    }

    func testRestoringSaysWhatWasThere() async throws {
        let current = UUID()
        answer(versionJSON(4), status: 201)
        let saved = try await recipes.restore(id, in: id, over: current)
        XCTAssertEqual(last.line, "POST /v1/variants/\(id)/versions")
        XCTAssertEqual(last.json, ["restore": id.uuidString, "current": current.uuidString])
        XCTAssertEqual(saved.number, 4)
    }

    func testVariants() async throws {
        answer(#"{"id":"\#(id)","name":"No salt","is_favourite":true}"#)
        try await recipes.rename(variant: id, to: "No salt")
        XCTAssertEqual(last.line, "PATCH /v1/variants/\(id)")
        XCTAssertEqual(last.json, ["name": "No salt"])
        try await recipes.setFavourite(true, variant: id)
        XCTAssertEqual(last.json, ["is_favourite": true])
        answer("", status: 204)
        try await recipes.delete(variant: id)
        XCTAssertEqual(last.line, "DELETE /v1/variants/\(id)")
        try await recipes.delete(recipe: id)
        XCTAssertEqual(last.line, "DELETE /v1/recipes/\(id)")
    }

    // MARK: Plan

    private var plans: APIPlanService { APIPlanService(client: server.client) }

    func testThePlan() async throws {
        answer(#"""
            {"meals":[{"id":"\#(id)","planned_on":"2026-10-30","meal":"lunch","dish":0,"variant_id":null,"servings":null,"to_cook":2,"parts":[{"user_id":"\#(me)","part":1.25}],"cooked_amount":1600,"cooked_unit":"g","cooked_servings":3,"left_out":["\#(id)"],"for_people":null,"eaters":["\#(me)"],
            "cooked_at":"2026-10-30T10:00:00.000Z","ready_at":"07:05","no_ready_time":false,"cook_id":"\#(me)"}]}
            """#)
        let meals = try await plans.meals(from: Day("2026-10-30")!)
        XCTAssertEqual(last.query, "from=2026-10-30&dishes=all")
        XCTAssertEqual(meals, [PlannedMeal(
            id: id, place: MealPlace(day: Day("2026-10-30")!, meal: .lunch), variantID: nil, servings: nil, toCook: 2,
            parts: [EaterPart(person: me, size: 1.25)], cookedServings: 3, leftOut: [id],
            eaters: [me], isCooked: true,
            timing: MealTiming(ready: .at(TimeOfDay(minutes: 7 * 60 + 5)), cook: me))])
    }

    private var dish: String {
        #"""
        {"id":"\#(id)","planned_on":"2026-10-30","meal":"lunch","dish":0,"variant_id":null,"servings":null,"to_cook":4,"parts":[],"cooked_amount":null,
        "cooked_unit":null,"cooked_servings":null,"left_out":[],"for_people":null,"eaters":null,"cooked_at":null,"ready_at":null,"no_ready_time":false,"cook_id":null}
        """#
    }

    func testThePartsOfADish() async throws {
        answer(dish)
        let meal = try await plans.setPart(1.25, id)
        XCTAssertEqual(meal.toCook, 4)
        XCTAssertNil(meal.servings)
        XCTAssertEqual(last.line, "PUT /v1/plan/\(id)/part")
        XCTAssertEqual(last.json, ["part": 1.25])
        _ = try await plans.setPart(nil, id)
        XCTAssertEqual(last.json, ["part": NSNull()], "Worked out again")
    }

    func testHowManyWereCooked() async throws {
        answer(dish)
        _ = try await plans.setCooked(true, servings: 6, id)
        XCTAssertEqual(last.line, "PATCH /v1/plan/\(id)")
        XCTAssertEqual(last.query, "dishes=all")
        XCTAssertEqual(last.json, ["cooked": true, "cooked_servings": 6])
        _ = try await plans.setCooked(true, servings: nil, id)
        XCTAssertEqual(last.json, ["cooked": true])
    }

    func testARecipeWithoutAChosenNumberSaysNone() async throws {
        answer(#"{"meals":[]}"#)
        _ = try await plans.set([MealChoice(slot: MealSlot(MealPlace(day: Day("2026-10-30")!, meal: .lunch)), variantID: id, servings: nil)])
        XCTAssertNil(((last.json["meals"] as? [[String: Any]])?.first)?["servings"])
    }

    // MARK: Portions and the calorie goal

    func testThePortionOfAMember() async throws {
        answer(#"{"user_id":"\#(id)","display_name":null,"role":"member","diets":[],"allergies":[],"allergy_checks":[],"portion":1.5}"#)
        try await households.setPortion(1.5, of: id)
        XCTAssertEqual(last.line, "PATCH /v1/household/members/\(id)")
        XCTAssertEqual(last.json, ["portion": 1.5])
        let error = await thrown { try await households.setPortion(2, of: id) }
        XCTAssertNotNil(error, "The server has another one")
    }

    private var goals: APICalorieGoalService { APICalorieGoalService(client: server.client) }

    func testTheCalorieGoal() async throws {
        answer(#"{"goal":null}"#)
        let none = try await goals.goal()
        XCTAssertNil(none)
        XCTAssertEqual(last.line, "GET /v1/me/calorie-goal")
        answer(#"{"goal":{"kcal":1850,"shares":{"breakfast":20,"lunch":40,"dinner":40,"snack":0},"consent_version":"7","consented_at":"2026-10-30T10:00:00.000Z"}}"#)
        let goal = try await goals.goal()
        XCTAssertEqual(goal?.kcal, 1_850)
        XCTAssertEqual(goal.map { goal in Meal.allCases.map { goal.shares[$0] } }, [20, 40, 40, 0])
        var next = goal!
        next.kcal = 1_900
        let saved = try await goals.save(next)
        XCTAssertEqual(saved, goal, "What the server says counts")
        XCTAssertEqual(last.line, "PUT /v1/me/calorie-goal")
        XCTAssertEqual(last.json, [
            "kcal": 1_900, "shares": ["breakfast": 20, "lunch": 40, "dinner": 40, "snack": 0], "consent_version": "7",
        ])
        answer("", status: 204)
        try await goals.delete()
        XCTAssertEqual(last.line, "DELETE /v1/me/calorie-goal")
    }

    func testPickingMealsSaysWhatWasThere() async throws {
        let day = Day("2026-10-30")!, lunch = MealPlace(day: day, meal: .lunch), dinner = MealPlace(day: day, meal: .dinner)
        func row(_ meal: String, _ planned: Bool, kept: String = "cooked") -> String {
            #"{"planned_on":"2026-10-30","meal":"\#(meal)","dish":0,"planned":\#(planned),"kept":\#(planned ? "null" : "\"\(kept)\""),"id":"\#(me)","variant_id":"\#(id)"}"#
        }
        answer(#"{"meals":[\#(row("lunch", true)),\#(row("dinner", false)),\#(row("snack", false, kept: "changed"))]}"#)
        let done = try await plans.set([
            MealChoice(slot: MealSlot(lunch), variantID: id, servings: 2), MealChoice(slot: MealSlot(dinner, replaces: [me], leftOut: [me]), variantID: id, servings: 4),
        ])
        XCTAssertEqual(done, SavedChoices(dishes: [lunch: [SavedChoices.Dish(id: me, dish: 0, variantID: id)]], cooked: [dinner]))
        XCTAssertEqual(last.line, "POST /v1/plan")
        XCTAssertEqual(last.json, ["meals": [
            ["planned_on": "2026-10-30", "meal": "lunch", "variant_id": id.uuidString, "servings": 2, "replaces": NSNull(), "left_out": [String]()] as [String: Any],
            ["planned_on": "2026-10-30", "meal": "dinner", "variant_id": id.uuidString, "servings": 4, "replaces": [me.uuidString], "left_out": [me.uuidString]],
        ]])
    }

    func testAMealWithSeparateFood() async throws {
        func row(_ dish: Int, _ people: String, cooked: String = "null") -> String {
            #"""
            {"id":"\#(id)","planned_on":"2026-10-30","meal":"dinner","dish":\#(dish),"variant_id":"\#(me)","servings":1,"left_out":[],"for_people":\#(people),
            "eaters":["\#(me)"],"cooked_at":\#(cooked),"ready_at":null,"no_ready_time":false,"cook_id":null}
            """#
        }
        answer(#"{"meals":[\#(row(0, "null")),\#(row(7, "[\"\(id)\"]"))]}"#)
        let meals = try await plans.meals(from: Day("2026-10-30")!)
        XCTAssertEqual(meals.map(\.dish), [0, 7])
        XCTAssertEqual(meals.map(\.forPeople), [nil, [id]])
    }

    func testChangingAMealSendsAllItsDishes() async throws {
        let dinner = MealPlace(day: Day("2026-10-30")!, meal: .dinner), stays = UUID(), cooked = UUID()
        func row(_ dish: Int) -> String {
            #"{"planned_on":"2026-10-30","meal":"dinner","dish":\#(dish),"planned":true,"kept":null,"id":"\#(me)","variant_id":null}"#
        }
        answer(#"{"meals":[\#(row(0)),\#(row(1))]}"#)
        let done = try await plans.set([MealChoice(
            slot: MealSlot(dinner, replaces: [stays, cooked]), shared: DishChoice(food: .stays(stays), servings: 3),
            own: [DishChoice(food: .stays(cooked)), DishChoice(food: .recipe(id), servings: 1, people: [me], cook: .some(nil))])])
        XCTAssertEqual(done.dishes[dinner]?.map(\.dish), [0, 1])
        XCTAssertEqual(last.json, ["meals": [[
            "planned_on": "2026-10-30", "meal": "dinner", "id": stays.uuidString, "servings": 3, "replaces": [stays.uuidString, cooked.uuidString],
            "left_out": [String](),
            "own_dishes": [
                ["id": cooked.uuidString],
                ["variant_id": id.uuidString, "servings": 1, "for_people": [me.uuidString], "cook_id": NSNull()],
            ] as [[String: Any]],
        ] as [String: Any]]])
    }

    func testPlanningSeparateFood() async throws {
        let day = Day("2026-10-30")!, dan = UUID()
        func place(_ meal: Meal) -> MealPlace { MealPlace(day: day, meal: meal) }
        func dish(_ title: String, _ eater: UUID, _ checks: String) -> String {
            #"{"dish":0,"id":null,"variant_id":null,"title":"\#(title)","eaters":["\#(eater)"],"checks":[\#(checks)]}"#
        }
        func row(_ meal: String, _ kept: String, title: String = "null", checks: String = "", dishes: String = "null") -> String {
            #"""
            {"planned_on":"2026-10-30","meal":"\#(meal)","planned":false,"kept":"\#(kept)","id":null,"variant_id":null,"title":\#(title),"checks":[\#(checks)],
            "dishes":\#(dishes)}
            """#
        }
        let unsure = #"{"user_id":"\#(dan)","conflicts":[],"unchecked":["kiwi"]}"#
        let dishes = "[\(dish("Roast", me, "")),\(dish("Tort", dan, unsure))]"
        answer(#"""
            {"meals":[\#(row("breakfast", "failed")),\#(row("lunch", "too_many")),\#(row("dinner", "allergy", title: "\"Tort\"", checks: unsure, dishes: dishes)),
            \#(row("snack", "a reason from later"))],"eaters":["\#(me)","\#(dan)"]}
            """#)
        let slot = MealSlot(place(.dinner), own: [OwnWish(people: [dan], wish: "Soup"), OwnWish(people: [id])])
        let result = try await plans.plan(PlanRequest(slots: [slot], preferFavourites: false, wish: nil), call)
        XCTAssertEqual(last.json["meals"] as? NSArray, [[
            "planned_on": "2026-10-30", "meal": "dinner", "replaces": NSNull(),
            "own_dishes": [["for_people": [dan.uuidString], "request": "Soup"], ["for_people": [id.uuidString]]],
        ] as [String: Any]])
        XCTAssertEqual(result, PlanResult(
            kept: [place(.snack)],
            blocked: [BlockedMeal(place: place(.dinner), dishes: [
                // Only for the one who would eat it.
                BlockedMeal.Dish(title: "Tort", checks: [MemberCheck(userID: dan, unchecked: ["kiwi"])], eaters: [dan]),
            ])],
            failed: [place(.breakfast)], tooMany: [place(.lunch)]))
    }

    func testRemovingMealsAndCooking() async throws {
        answer("", status: 204)
        try await plans.remove([id])
        XCTAssertEqual(last.line, "POST /v1/plan/remove")
        XCTAssertEqual(last.query, "dishes=all")
        XCTAssertEqual(last.json, ["ids": [id.uuidString]])
        answer(#"{"id":"\#(id)","planned_on":"2026-10-30","meal":"lunch","dish":0,"variant_id":null,"servings":null,"left_out":[],"for_people":null,"eaters":null,"cooked_at":null,"ready_at":null,"no_ready_time":true,"cook_id":null}"#)
        _ = try await plans.setCooked(false, servings: nil, id)
        XCTAssertEqual(last.line, "PATCH /v1/plan/\(id)")
        XCTAssertEqual(last.query, "dishes=all")
        XCTAssertEqual(last.json, ["cooked": false])
        // Only what changes, and null for the usual time.
        try await plans.setTiming(TimingChange(ready: .at(TimeOfDay(minutes: 19 * 60))), id)
        XCTAssertEqual(last.line, "PATCH /v1/plan/\(id)")
        XCTAssertEqual(last.query, "dishes=all")
        XCTAssertEqual(last.json, ["ready_at": "19:00", "no_ready_time": false])
        try await plans.setTiming(TimingChange(ready: .never), id)
        XCTAssertEqual(last.json, ["ready_at": NSNull(), "no_ready_time": true])
        try await plans.setTiming(TimingChange(ready: .usual, cook: me), id)
        XCTAssertEqual(last.json, ["ready_at": NSNull(), "no_ready_time": false, "cook_id": me.uuidString])
        try await plans.setTiming(TimingChange(cook: me), id)
        XCTAssertEqual(last.json, ["cook_id": me.uuidString])
    }

    /// As Undo does. Without a timing the server keeps that of the meal it replaces.
    func testPuttingAMealBackWithItsTime() async throws {
        let dinner = MealPlace(day: Day("2026-10-30")!, meal: .dinner)
        answer(#"{"meals":[]}"#)
        _ = try await plans.set([
            MealChoice(slot: MealSlot(dinner), variantID: id, servings: 2, timing: MealTiming(ready: .at(TimeOfDay(minutes: 1140)), cook: nil)),
        ])
        XCTAssertEqual(last.json, ["meals": [[
            "planned_on": "2026-10-30", "meal": "dinner", "variant_id": id.uuidString, "servings": 2, "replaces": NSNull(), "left_out": [String](),
            "ready_at": "19:00", "no_ready_time": false, "cook_id": NSNull(),
        ] as [String: Any]]])
    }

    // MARK: Shopping list

    private var lists: APIShoppingListService { APIShoppingListService(client: server.client) }
    private func itemJSON(_ isFood: String = "null") -> String {
        #"""
        {"id":"\#(id)","product_id":null,"name":"Lapte","quantity":2,"unit":"l","category":null,"is_food":\#(isFood),"checked":true,
        "checked_by":"\#(me)","checked_at":"2026-10-30T10:00:00.000Z","created_by":null}
        """#
    }

    func testTheList() async throws {
        answer(#"{"items":[\#(itemJSON()),\#(itemJSON("false"))]}"#)
        let items = try await lists.items()
        XCTAssertEqual(items.map(\.isFood), [true, false])
        XCTAssertEqual(items[0].tickedBy, me)
        XCTAssertEqual(items[0].amountText, "2 l")
    }

    func testAddingAndTakingBackExactlyThat() async throws {
        answer(#"{"additions":[{"id":"\#(id)","added":false,"quantity":3,"previous_quantity":null}]}"#)
        let additions = try await lists.add([NeededFood(name: "Lapte", quantity: 3, unit: .l, isFood: true), NeededFood(name: "Saci")])
        XCTAssertEqual(last.line, "POST /v1/list")
        XCTAssertEqual(last.json, ["items": [["name": "Lapte", "quantity": 3, "unit": "l", "is_food": true] as [String: Any], ["name": "Saci"]]])
        answer("", status: 204)
        try await lists.undo(additions)
        XCTAssertEqual(last.line, "POST /v1/list/undo")
        XCTAssertEqual(last.json, ["additions": [["id": id.uuidString, "added": false, "quantity": 3, "previous_quantity": NSNull()] as [String: Any]]])
    }

    func testTicksSayWhenTheyWereMade() async throws {
        let refused = UUID(), made = Date().addingTimeInterval(-60)
        answer(#"{"ticks":[{"item_id":"\#(id)","result":"outdated"},{"item_id":"\#(refused)","result":"refused"},{"item_id":null,"result":"refused"}]}"#)
        let unusable = try await lists.tick([ListTick(item: id, isTicked: true, at: made, by: me)])
        XCTAssertEqual(unusable, [refused])
        XCTAssertEqual(last.line, "POST /v1/list/ticks")
        let tick = try XCTUnwrap((last.json["ticks"] as? [[String: Any]])?.first)
        XCTAssertEqual(tick["item_id"] as? String, id.uuidString)
        XCTAssertEqual(tick["checked"] as? Bool, true)
        func time(_ value: Any?) throws -> Date { try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(XCTUnwrap(value as? String)) }
        XCTAssertEqual(try time(last.json["sent_at"]).timeIntervalSince(try time(tick["at"])), 60, accuracy: 5)
    }

    func testChangingAndRestoringAnItem() async throws {
        answer(itemJSON())
        try await lists.setAmount(id, quantity: nil, unit: nil)
        XCTAssertEqual(last.line, "PATCH /v1/list/\(id)")
        XCTAssertEqual(last.json, ["quantity": NSNull()], "Left out, the old amount would stay")
        try await lists.restore(ListItem(id: id, productID: nil, name: "Saci", quantity: 1, unit: .pc, saidToBeFood: false))
        XCTAssertEqual(last.line, "PUT /v1/list/\(id)")
        XCTAssertEqual(last.json, ["name": "Saci", "quantity": 1, "unit": "pc", "is_food": false])
        answer("", status: 204)
        try await lists.clear([id])
        XCTAssertEqual(last.line, "POST /v1/list/clear")
        XCTAssertEqual(last.json, ["ids": [id.uuidString]])
    }

    // MARK: AI

    private let call = AICall(today: Day("2026-10-30")!, language: "ro")
    private func body(_ rest: [String: Any]) -> NSDictionary {
        NSDictionary(dictionary: rest.merging(["request_id": call.id.uuidString, "today": "2026-10-30", "locale": "ro"]) { $1 })
    }

    func testWritingARecipe() async throws {
        answer(#"{"saved":true,"recipe":\#(recipeJSON()),"draft":null,"eaters":["\#(me)"],"checks":[\#(checkJSON)]}"#)
        let made = try await recipes.generate(RecipeRequest(text: " plăcintă ", servings: 6, usePantry: false, eaters: [me]), call)
        XCTAssertEqual(last.line, "POST /v1/ai/recipes")
        XCTAssertEqual(last.json, body(["request": "plăcintă", "servings": 6, "use_pantry": false, "eaters": [me.uuidString]]))
        XCTAssertGreaterThan(last.wait, 165, "The server answers by then")
        XCTAssertEqual(made.saved?.title, "Pie")
        XCTAssertEqual(made.checks, [check])
        XCTAssertEqual(made.eaters, [me])
    }

    func testARecipeAgainstAnAllergyIsADraft() async throws {
        answer(#"{"saved":false,"recipe":null,"draft":{"title":"Tort","cover_colour":3,"content":\#(twoSteps),"times":\#(timesJSON)},"eaters":["\#(me)"],"checks":[\#(checkJSON)]}"#)
        let made = try await recipes.generate(RecipeRequest(text: "tort"), call)
        XCTAssertNil(made.saved)
        XCTAssertEqual([made.title, "\(made.cover)"], ["Tort", "3"])
        XCTAssertEqual(made.content.servings, 2)
        XCTAssertEqual(made.times?.totalMinutes, 100)
        XCTAssertEqual(made.checks, [check])
    }

    func testEditingARecipe() async throws {
        let request = RecipeEditRequest(variantID: id, version: 2, text: "less salt", eaters: nil)
        answer(#"{"saved":true,"version":\#(versionJSON(3)),"changes":{"ingredients":[0,2],"steps":[1]},"eaters":["\#(me)"],"checks":[]}"#)
        let edited = try await recipes.edit(request, call)
        XCTAssertEqual(last.line, "POST /v1/ai/edits")
        XCTAssertEqual(last.json, body(["variant_id": id.uuidString, "version": 2, "change": "less salt"]))
        XCTAssertEqual(edited.version?.number, 3)
        XCTAssertEqual(edited.highlights, RecipeHighlights(ingredients: [0, 2], steps: [1]))
        answer(#"{"saved":false,"version":null,"changes":null,"eaters":["\#(me)"],"checks":[\#(checkJSON)]}"#)
        let refused = try await recipes.edit(request, call)
        XCTAssertNil(refused.version)
        XCTAssertEqual(refused.checks, [check])
    }

    private let twoSteps = #"{"servings":2,"total_minutes":10,"ingredients":[],"steps":["Roast.","Make the salad."]}"#
    private let timesJSON = #"""
        {"total_minutes":100,"hands_on_minutes":25,"steps":[
        {"name":"Roast","minutes":85,"hands_off":true,"during":null,"uses":[1],"cook_through":true},
        {"name":"Salad","minutes":15,"hands_off":false,"during":1,"uses":[],"cook_through":false}]}
        """#
    private func timed(_ times: String) -> String {
        versionJSON(2, twoSteps, times: times)
    }

    /// Not times at all, too few of them, a step of no minutes or of more than a day, and a total nothing can add up to.
    private var badTimes: [String] {
        func of(_ minutes: Int, total: Int = 20) -> String {
            #"{"total_minutes":\#(total),"hands_on_minutes":5,"steps":[{"minutes":5,"hands_off":false,"during":null},{"minutes":\#(minutes),"hands_off":false,"during":null}]}"#
        }
        return [
            #"{"total_minutes":5}"#, #"{"total_minutes":5,"hands_on_minutes":5,"steps":[]}"#, of(0), of(-5), of(1441), of(.max), of(5, total: .max),
        ]
    }

    // MARK: Nutrition

    private let numbers = #"{"kcal":512.4,"protein":20,"carbs":30.5,"fat":10,"saturated_fat":4}"#
    private func nutritionJSON(_ values: String, _ lines: String, _ more: String = #","estimated":true,"incomplete":false,"can_ask":false"#) -> String {
        #"{"per_serving":\#(values),"ingredients":[\#(lines)]\#(more)}"#
    }
    private let oneFood = #"{"servings":2,"total_minutes":10,"ingredients":[{"name":"ulei","quantity":1,"unit":"l","allergens":[],"product_id":null}],"steps":[]}"#
    private let oil = #"{"source":"label","estimated":false,"kcal":240,"left_in_pan":true,"missing":null}"#

    private func read(_ nutrition: String?) async throws -> RecipeVersion {
        answer(#"{"versions":[\#(versionJSON(2, oneFood, more: nutrition.map { ",\"nutrition\":" + $0 } ?? ""))]}"#)
        let versions = try await recipes.versions(of: id)
        XCTAssertEqual(versions.first?.checks, [check], "Whatever the numbers are")
        return try XCTUnwrap(versions.first)
    }

    func testNutritionIsRead() async throws {
        let full = try await read(nutritionJSON(numbers, oil)).nutrition
        XCTAssertEqual(full, RecipeNutrition(
            perServing: .init(kcal: 512.4, protein: 20, carbs: 30.5, fat: 10, saturated: 4), isEstimated: true,
            lines: [.init(source: .label, kcal: 240, isLeftInPan: true)]))
        let open = try await read(nutritionJSON(
            "null", #"{"source":null,"estimated":false,"kcal":null,"left_in_pan":false,"missing":"not_estimated"}"#, #","estimated":true,"incomplete":true,"can_ask":true"#)).nutrition
        XCTAssertEqual(open, RecipeNutrition(isEstimated: true, isIncomplete: true, canAsk: true, lines: [.init(missing: .notEstimated)]))
    }

    /// From a server that doesn't have them yet, or that says something this app can't read.
    func testNutritionThatCantBeReadIsNone() async throws {
        for odd in [nil, "null", "5", "{}", nutritionJSON(numbers, ""), nutritionJSON(numbers, oil + "," + oil), #"{"per_serving":\#(numbers),"ingredients":null}"#] {
            let version = try await read(odd)
            XCTAssertNil(version.nutrition, odd ?? "none")
        }
    }

    /// Never a number that looks whole.
    func testANullIsUnknownAndNotZero() async throws {
        for odd in [#""fat":10"#: #""fat":null"#, "20": "-1", "512.4": "1e300", #","saturated_fat":4"#: ""] {
            let nutrition = try await read(nutritionJSON(numbers.replacingOccurrences(of: odd.key, with: odd.value), oil)).nutrition
            XCTAssertNotNil(nutrition)
            XCTAssertNil(nutrition?.perServing, odd.value)
        }
        let bare = try await read(nutritionJSON(numbers, oil, #","estimated":null,"incomplete":null,"can_ask":null"#)).nutrition
        XCTAssertEqual([bare?.isEstimated, bare?.isIncomplete, bare?.canAsk], [true, true, false])
        let unsure = try await read(nutritionJSON(numbers, oil, #","estimated":null,"incomplete":false,"can_ask":false"#)).nutrition
        XCTAssertEqual([unsure?.isEstimated, unsure?.isIncomplete], [true, false])
        for line in ["null", "{}", oil.replacingOccurrences(of: "240", with: "null"), #"{"kcal":5,"missing":"no_value"}"#, #"{"kcal":5,"missing":"something_new"}"#] {
            let nutrition = try await read(nutritionJSON(numbers, line, #","estimated":false,"incomplete":false,"can_ask":false"#)).nutrition
            XCTAssertEqual(nutrition?.lines, [.init(missing: .noValue)], line)
            XCTAssertEqual([nutrition?.isIncomplete, nutrition?.isEstimated], [true, true], line)
        }
        let source = try await read(nutritionJSON(numbers, #"{"source":"new","kcal":5}"#)).nutrition
        XCTAssertEqual(source?.lines, [.init(isEstimated: true, kcal: 5)])
    }

    func testAskingForNutrition() async throws {
        let other = UUID()
        answer(#"{"versions":[{"id":"\#(id)","nutrition":\#(nutritionJSON(numbers, oil))},{"id":"\#(other)","nutrition":null}],"left":3}"#)
        let made = try await recipes.nutrition(of: [id, other], call)
        XCTAssertEqual(last.line, "POST /v1/ai/nutrition")
        XCTAssertEqual(last.json, body(["version_ids": [id.uuidString, other.uuidString]]))
        XCTAssertEqual(made.versions.keys.map { $0 }, [id])
        XCTAssertEqual(made.versions[id]?.perServing?.saturated, 4)
        XCTAssertEqual(made.left, 3)
    }

    func testTheLongestStepIsADay() async throws {
        answer(#"{"version":\#(timed(timesJSON.replacingOccurrences(of: "85", with: "1440")))}"#)
        let version = try await recipes.addStepTimes(to: id, version: 2, call)
        XCTAssertEqual(version.times?.steps[0].minutes, 1440)
    }

    /// A draft that couldn't be read would hide why it isn't saved.
    func testBadTimesDontHideAnAllergy() async throws {
        for times in badTimes {
            answer(#"{"saved":false,"recipe":null,"draft":{"title":"Tort","cover_colour":3,"content":\#(twoSteps),"times":\#(times)},"eaters":["\#(me)"],"checks":[\#(checkJSON)]}"#)
            let made = try await recipes.generate(RecipeRequest(text: "tort"), call)
            XCTAssertNil(made.times, times)
            XCTAssertEqual(made.checks, [check])
        }
    }

    func testAddingStepTimes() async throws {
        answer(#"{"version":\#(timed(timesJSON))}"#)
        let version = try await recipes.addStepTimes(to: id, version: 2, call)
        XCTAssertEqual(last.line, "POST /v1/ai/step-times")
        XCTAssertEqual(last.json, body(["variant_id": id.uuidString, "version": 2]))
        XCTAssertEqual(version.times, RecipeTimes(totalMinutes: 100, handsOnMinutes: 25, steps: [
            .init(name: "Roast", minutes: 85, handsOff: true, during: nil, uses: [1], cookThrough: true),
            .init(name: "Salad", minutes: 15, handsOff: false, during: 1),
        ]))
        XCTAssertEqual(version.totalMinutes, 100, "Not what the recipe said before")
    }

    /// From an older server, or one that says it in another way: the times still count.
    func testTheTimesCountWithoutWhatAStepUses() async throws {
        for (old, new) in [(#","uses":[1],"cook_through":true"#, ""), (#""uses":[1],"cook_through":true"#, #""uses":"1","cook_through":null"#)] {
            answer(#"{"version":\#(timed(timesJSON.replacingOccurrences(of: old, with: new)))}"#)
            let version = try await recipes.addStepTimes(to: id, version: 2, call)
            XCTAssertEqual(version.times?.steps.first, .init(name: "Roast", minutes: 85, handsOff: true, during: nil), new)
        }
    }

    func testTimesThatCantBeReadAreNoTimes() async throws {
        for times in ["null"] + badTimes {
            answer(#"{"versions":[\#(timed(times))]}"#)
            let versions = try await recipes.versions(of: id)
            let version = try XCTUnwrap(versions.first)
            XCTAssertNil(version.times)
            XCTAssertEqual(version.totalMinutes, 10)
            answer(#"{"version":\#(timed(times))}"#)
            let error = await thrown { _ = try await recipes.addStepTimes(to: id, version: 2, call) }
            XCTAssertEqual(error as? AIFailure, .unusableAnswer)
        }
    }

    func testMakingAVariant() async throws {
        answer(#"{"saved":true,"variant":{"id":"\#(id)","name":"No salt","is_favourite":false,"current":\#(versionJSON(1))},"eaters":[],"checks":[]}"#)
        let made = try await recipes.makeVariant(RecipeEditRequest(variantID: id, version: 2, text: "no salt", eaters: [me]), call)
        XCTAssertEqual(last.line, "POST /v1/ai/variants")
        XCTAssertEqual(last.json, body(["variant_id": id.uuidString, "version": 2, "request": "no salt", "eaters": [me.uuidString]]))
        XCTAssertEqual(made.variant?.name, "No salt")
    }

    func testPlanningMeals() async throws {
        let day = Day("2026-10-30")!
        func row(_ meal: String, _ kept: String?) -> String {
            #"""
            {"planned_on":"2026-10-30","meal":"\#(meal)","planned":\#(kept == nil),"kept":\#(kept.map { "\"\($0)\"" } ?? "null"),"id":null,"variant_id":null,
            "title":"Tort","checks":[\#(kept == "allergy" ? checkJSON : "")]}
            """#
        }
        answer(#"{"meals":[\#(row("breakfast", nil)),\#(row("lunch", "changed")),\#(row("snack", "cooked")),\#(row("dinner", "allergy"))],"eaters":["\#(me)"]}"#)
        let slots = [MealSlot(MealPlace(day: day, meal: .breakfast), replaces: [id], leftOut: [id]), MealSlot(MealPlace(day: day, meal: .dinner), leftOut: [id])]
        let result = try await plans.plan(PlanRequest(slots: slots, preferFavourites: true, wish: "Use dill"), call)
        XCTAssertEqual(last.line, "POST /v1/ai/plan")
        XCTAssertEqual(last.json, body([
            "meals": [
                ["planned_on": "2026-10-30", "meal": "breakfast", "replaces": [id.uuidString]] as [String: Any],
                ["planned_on": "2026-10-30", "meal": "dinner", "replaces": NSNull()],
            ],
            "request": "Use dill", "prefer_favourites": true, "left_out": [id.uuidString],
        ]))
        _ = try await plans.plan(PlanRequest(slots: [], preferFavourites: true, wish: nil, replaced: [id]), call)
        XCTAssertEqual((last.json as? [String: Any])?["replaced_variants"] as? [String], [id.uuidString])
        XCTAssertEqual(result, PlanResult(
            planned: [slots[0].place], kept: [MealPlace(day: day, meal: .lunch)], cooked: [MealPlace(day: day, meal: .snack)],
            blocked: [BlockedMeal(place: slots[1].place, dishes: [BlockedMeal.Dish(title: "Tort", checks: [check], eaters: [me])])]))
    }

    func testReadingAList() async throws {
        answer(#"""
            {"items":[{"name":"Lapte","is_food":true,"action":"add","quantity":2,"unit":"l","level":null,"expires_on":"2026-11-06","expiry_estimated":true,
            "product":{"id":"\#(id)","name":"Lapte 3,5%","default_unit":"ml","score":0.8}},
            {"name":"Detergent","is_food":false,"action":"add","quantity":null,"unit":null,"level":"have","expires_on":null,"expiry_estimated":false,"product":null}]}
            """#)
        let items = try await pantry.read("2 l lapte, detergent", call, isShoppingList: true)
        XCTAssertEqual(last.line, "POST /v1/ai/list")
        XCTAssertEqual(last.json, body(["text": "2 l lapte, detergent", "shopping": true]))
        XCTAssertEqual(items.map(\.name), ["Lapte", "Detergent"])
        XCTAssertEqual(items[0].amount, .quantity(2, .l))
        XCTAssertEqual(items[0].match?.id, id)
        XCTAssertEqual(items[0].expiresOn, Day("2026-11-06"))
        XCTAssertEqual(items.map { NeededFood($0).isFood }, [true, false], "The list has to know")
    }

    private func ask(_ pauses: [Duration] = [.zero, .zero]) async throws -> String {
        struct Reply: Decodable { let word: String }
        let reply: Reply = try await server.client.ask("v1/ai/list", call, ["text": "a"], pauses: pauses)
        return reply.word
    }

    func testALostAnswerIsAskedForAgainWithTheSameBody() async throws {
        server.replies = [.failure(.networkConnectionLost), .failure(.notConnectedToInternet), .json(200, #"{"word":"b"}"#)]
        let word = try await ask()
        XCTAssertEqual(word, "b")
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertEqual(Set(server.requests.map(\.json)).count, 1)
    }

    /// What a proxy says while our server restarts isn't our server's answer.
    func testAProxysAnswerIsAskedForAgainToo() async throws {
        for status in [502, 503] {
            server.replies = [.json(status, "<html>", ["Retry-After": "1"]), .json(200, #"{"word":"b"}"#)]
            let word = try await ask()
            XCTAssertEqual(word, "b", "\(status)")
        }
    }

    func testWhatIsKnownAfterNoAnswer() async {
        server.replies = [.failure(.notConnectedToInternet)]
        var error = await thrown { _ = try await ask() }
        XCTAssertEqual(error.map(AIFailure.init), .offline, "Nothing went out")
        XCTAssertEqual(server.requests.count, 1)
        server.replies = [.failure(.timedOut), .failure(.notConnectedToInternet)]
        error = await thrown { _ = try await ask() }
        XCTAssertEqual(error.map(AIFailure.init), .interrupted, "The first may have been saved")
        XCTAssertEqual(server.requests.count, 4)
    }

    func testRefusalsAreNotRepeated() async {
        let answers: [(Int, String, AIFailure)] = [
            (400, "ai_refused", .refused), (400, "text_too_long", .refused), (409, "changed", .changed), (404, "gone", .changed),
            (429, "ai_busy", .busy), (502, "invalid_output", .unusableAnswer), (503, "ai_unavailable", .unavailable), (504, "timeout", .interrupted),
            (403, "no_household", .signedOut), (401, "not_signed_in", .signedOut),
        ]
        for (status, code, failure) in answers {
            server.replies = [.problem(status, code)]
            let count = server.requests.count
            let error = await thrown { _ = try await ask() }
            XCTAssertEqual(error.map(AIFailure.init), failure, code)
            XCTAssertEqual(server.requests.count, count + 1, code)
        }
    }

    func testStopping() async throws {
        answer(#"{"stopped":false}"#)
        let stopped = try await recipes.stop(call)
        XCTAssertFalse(stopped)
        XCTAssertEqual(last.line, "DELETE /v1/ai/requests/\(call.id)")
    }

    // MARK: Live updates

    private func parse(_ text: String) -> [LiveEvent] {
        var parser = EventParser()
        return text.utf8.compactMap { parser.read($0) }
    }

    func testReadingTheStream() {
        XCTAssertEqual(
            parse("event: connected\ndata: {}\n\n: ping\n\nevent: changed\ndata: {\"table\":\"shopping_list_item\"}\n\n"), [.connected, .changed(.list)])
        XCTAssertEqual(parse("event:changed\r\ndata:{\"table\":\"member\"}\r\n\r\n"), [.changed(.household)])
        XCTAssertEqual(parse("event: changed\ndata: {\"table\":\"new_table\"}\n\nevent: later\ndata: {}\n\ndata: x\n\n"), [], "Not for this version")
        XCTAssertEqual(parse("event: changed\ndata: {\"table\":\"recipe\"}\n"), [], "Not finished")
    }

    func testTheStreamConnectsAgainAfterItEnds() async {
        server.replies = [
            .stream(["event: connected\nda", "ta: {}\n\n"], ends: true), .failure(.networkConnectionLost), .problem(503, "unavailable"),
            .stream(["event: connected\ndata: {}\n\nevent: changed\ndata: {\"table\":\"recipe\"}\n\n"], ends: false),
        ]
        var events: [LiveEvent] = []
        for await event in EventStream(client: server.client, wait: .milliseconds(1)).events() {
            events.append(event)
            if events.count == 3 { break }
        }
        XCTAssertEqual(events, [.connected, .connected, .changed(.recipes)])
        XCTAssertEqual(server.requests.map(\.line), Array(repeating: "GET /v1/live", count: 4))
        XCTAssertEqual(last.wait, 60)
    }

    func testTheStreamStopsWithTheSession() async {
        server.replies = [.problem(401, "not_signed_in")]
        for await _ in EventStream(client: server.client, wait: .milliseconds(1)).events() { XCTFail("Nothing to hear") }
        XCTAssertNil(server.session.token)
        XCTAssertEqual(server.requests.count, 1)
    }
}

private final class Told: @unchecked Sendable { var count = 0 }
