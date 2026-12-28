import XCTest
@testable import Merinde

final class MemberNeedsTests: XCTestCase {
    func testChipsStoreTheCodesOfTheDocs() {
        var needs = MemberNeeds()
        AllergyChip.allCases.forEach { needs.toggle($0) }
        XCTAssertEqual(needs.allergies, [
            "nuts", "peanuts", "gluten", "milk", "eggs", "fish", "crustaceans", "molluscs", "soy", "sesame", "celery", "mustard",
        ])
        AllergyChip.allCases.forEach { needs.toggle($0) }
        XCTAssertEqual(needs, MemberNeeds())
    }

    func testDietsAreStoredInEnglish() {
        var needs = MemberNeeds()
        Diet.allCases.forEach { needs.toggle($0) }
        XCTAssertEqual(needs.diets, ["vegetarian", "vegan", "pescatarian", "no pork", "halal", "low salt"])
    }

    func testValuesTheAppDoesntKnowAreKept() {
        var needs = MemberNeeds(diets: ["keto"], allergies: ["kiwi", "crustaceans", "lupin"])
        XCTAssertFalse(needs.has(.shellfish), "Half of it isn't all of it")
        XCTAssertEqual(needs.otherAllergies, ["kiwi", "crustaceans", "lupin"])
        needs.toggle(.shellfish)
        needs.toggle(.vegan)
        XCTAssertEqual(needs.otherAllergies, ["kiwi", "lupin"])
        XCTAssertEqual(needs.otherDiets, ["keto"])
        XCTAssertEqual(needs.diets, ["keto", "vegan"])
    }

    func testOther() {
        var needs = MemberNeeds()
        needs.addAllergy("  ")
        XCTAssertTrue(needs.isEmpty)
        needs.addAllergy(" Kiwi ")
        needs.addAllergy("kiwi")
        XCTAssertEqual(needs.allergies, ["Kiwi"])
        needs.addAllergy(AllergyChip.lactose.title.uppercased())
        needs.addAllergy("lupin")
        needs.addAllergy(AllergyChip.shellfish.title)
        XCTAssertEqual(needs.allergies, ["Kiwi", "milk", "lupin", "crustaceans", "molluscs"], "Names the app knows become codes")
        needs.addAllergy(String(repeating: "x", count: 200))
        XCTAssertEqual(needs.allergies.last?.count, MemberNeeds.maxOtherLength)
    }
}

final class AllergyCheckTests: XCTestCase {
    private func check(_ allergies: [String], _ ingredients: [(String, [String])], steps: [String] = []) -> AllergyCheck {
        AllergyCheck(
            RecipeContent(
                servings: 2, totalMinutes: 10,
                ingredients: ingredients.map { Ingredient(name: $0.0, quantity: 1, unit: "pc", allergens: $0.1, productID: nil) },
                steps: steps),
            for: [AllergyCheck.Person(id: UUID(), name: "Mihai", allergies: allergies)])
    }

    func testTagsFindTheIngredient() {
        let result = check(["nuts", "eggs"], [("migdale", ["nuts"]), ("lapte", ["milk"])])
        XCTAssertEqual(result.conflicts.map(\.ingredient), ["migdale"])
        XCTAssertEqual(result.conflicts.first?.allergen, "nuts")
        XCTAssertEqual(result.unchecked, [])
    }

    func testOwnWordsAreMatchedAndAlwaysReported() {
        let result = check(["Căpșuni"], [("căpşună coaptă", []), ("CAPSUNILE mici", []), ("lapte", [])])
        XCTAssertEqual(result.conflicts.map(\.ingredient), ["căpşună coaptă", "CAPSUNILE mici"])
        XCTAssertEqual(result.unchecked.map(\.allergy), ["Căpșuni"], "A match doesn't mean that everything was found")
        XCTAssertEqual(check(["kiwi"], [("salată de fructe", [])]).unchecked.map(\.allergy), ["kiwi"])
    }

    func testStepsCountOnlyWhenNoIngredientHasIt() {
        XCTAssertEqual(check(["kiwi"], [("kiwi", [])], steps: ["Taie kiwi."]).conflicts.map(\.isInStep), [false])
        XCTAssertEqual(check(["kiwi"], [("lapte", [])], steps: ["Servește cu kiwi."]).conflicts.map(\.isInStep), [true])
    }

    func testSeveralAllergiesInOneText() {
        let result = check(["kiwi și lupin, ananas"], [("făină", ["lupin"])])
        XCTAssertEqual(result.conflicts.map(\.allergy), ["lupin"])
        XCTAssertEqual(result.unchecked.map(\.allergy), ["kiwi", "ananas"])
    }

    func testNothingTypedIsEverLost() {
        for text in ["???", "de la", "🥝", "alergie"] {
            XCTAssertEqual(check([text], [("lapte", [])]).unchecked.count, 1, text)
        }
    }

    func testShortWordsDontMatchInsideOthers() {
        XCTAssertEqual(check(["ton"], [("tonic", []), ("roșii", [])]).conflicts, [])
        XCTAssertEqual(check(["ton"], [("ton în ulei", [])]).conflicts.count, 1)
    }

    func testPeopleWithoutANameAreNumbered() {
        let household = HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: UUID(), displayName: "Ana", role: .owner),
            HouseholdMember(userID: UUID(), displayName: " ", role: .member, needs: MemberNeeds(allergies: ["nuts"])),
        ], currentUserID: UUID())
        XCTAssertEqual(household.people.map(\.name), ["Ana", String(localized: "Member \(2)")])
        XCTAssertEqual(household.people.last?.allergies, ["nuts"])
    }
}
