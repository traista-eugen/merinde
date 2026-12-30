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
        XCTAssertEqual(needs.diets, ["vegetarian", "vegan", "pescatarian", "no pork", "halal", "low salt", "low saturated fat", "low glycemic index"])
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
        XCTAssertTrue(needs.addAllergy("  "))
        XCTAssertTrue(needs.isEmpty)
        XCTAssertTrue(needs.addAllergy(" Kiwi "))
        XCTAssertTrue(needs.addAllergy("kiwi"))
        XCTAssertEqual(needs.allergies, ["Kiwi"])
        XCTAssertTrue(needs.addAllergy(AllergyChip.lactose.title.uppercased()))
        XCTAssertTrue(needs.addAllergy("lupin"))
        XCTAssertTrue(needs.addAllergy(AllergyChip.shellfish.title))
        XCTAssertEqual(needs.allergies, ["Kiwi", "milk", "lupin", "crustaceans", "molluscs"], "Names the app knows become codes")
    }

    func testAListIsKeptWhole() {
        var needs = MemberNeeds()
        let nuts = AllergyChip.nuts.title, sesame = AllergyChip.sesame.title
        XCTAssertTrue(needs.addAllergy("kiwi, căpșuni, roșii; ananas, mango,\npapaya, banane, avocado (crud, copt), \(nuts), \(sesame), "))
        XCTAssertEqual(needs.allergies, [
            "kiwi", "căpșuni", "roșii", "ananas", "mango", "papaya", "banane", "avocado (crud, copt)", "nuts", "sesame",
        ])
    }

    func testWhatDoesntFitIsRefusedAndNeverCut() {
        var needs = MemberNeeds(allergies: ["kiwi"])
        XCTAssertFalse(needs.addAllergy("mango, " + String(repeating: "x", count: 201)))
        XCTAssertFalse(needs.addAllergy((1...50).map { "food \($0)" }.joined(separator: ",")))
        XCTAssertEqual(needs.allergies, ["kiwi"])
        XCTAssertTrue(needs.addAllergy(String(repeating: "x", count: 200)))
        XCTAssertEqual(needs.allergies.count, 2)
    }
}

/// The server does the checking; this is what the app makes of it.
final class AllergyCheckTests: XCTestCase {
    private let ana = UUID(), mihai = UUID()

    private func household(_ allergies: [String] = ["nuts"], anasName: String? = "Ana", me: UUID? = nil) -> HouseholdInfo {
        HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: ana, displayName: anasName, role: .owner),
            HouseholdMember(userID: mihai, displayName: "Mihai", role: .member, needs: MemberNeeds(allergies: allergies)),
        ], currentUserID: me ?? ana)
    }

    private func conflict(_ allergy: String, _ allergen: String? = nil, ingredient: Int? = nil, step: Int? = nil, _ text: String) -> AllergyConflict {
        AllergyConflict(allergy: allergy, allergen: allergen, ingredient: ingredient, step: step, text: text)
    }

    func testConflictsHaveNamesAndPlaces() {
        let check = AllergyCheck([MemberCheck(userID: mihai, conflicts: [
            conflict("nuts", "nuts", ingredient: 1, "migdale"), conflict("nuts", "nuts", ingredient: 2, "nuci"), conflict("lactate", "milk", step: 0, "Adaugă lapte."),
        ], unchecked: ["kiwi"])], in: household())
        XCTAssertEqual(check.ingredients, ["migdale", "nuci"])
        XCTAssertEqual(check.warnings.map(\.person.name), ["Mihai"])
        XCTAssertEqual(
            check.notices.filter(\.isConflict), [.init(isConflict: true, text: "Mihai: \(["nuts", "milk"].map(Allergen.shown).formatted(.list(type: .and)))")])
        XCTAssertEqual(check.notes(ingredient: 0), [])
        XCTAssertEqual(check.notes(ingredient: 1).count, 1)
        XCTAssertEqual(check.notes(step: 0).count, 1, "Older versions and saved recipes show it on the step too")
        XCTAssertEqual(check.unchecked.map(\.allergy), ["kiwi"])
    }

    /// An edit can leave an allergen unsure, and the server then names the allergy as it is stored: by its code.
    func testWhatAnEditLeftUnsureHasAName() {
        let allergies = ["crustaceans", "kiwi"]
        let check = AllergyCheck([MemberCheck(userID: mihai, unchecked: allergies)], in: household(allergies), name: { "name of \($0)" })
        XCTAssertEqual(check.unchecked.map(\.allergy), ["name of crustaceans", "name of kiwi"])
        XCTAssertTrue(check.warnings.isEmpty)
    }

    func testOnlyThoseWhoEatCount() {
        let checks = [FakeRecipeService.nuts(mihai)]
        XCTAssertTrue(AllergyCheck(checks, eaters: [ana], in: household()).findings.isEmpty)
        let both = AllergyCheck(checks, eaters: [ana, mihai], in: household())
        XCTAssertEqual(both.warnings.map(\.id), [mihai])
        XCTAssertEqual(both.canStayAway.map(\.id), [mihai])
        XCTAssertTrue(AllergyCheck(checks, eaters: [mihai], in: household()).canStayAway.isEmpty, "Someone has to eat")
    }

    func testSomeoneThePhoneDoesntKnowYetIsNotDropped() {
        for eaters in [nil, [ana, UUID()]] as [Set<UUID>?] {
            let stranger = eaters?.first { $0 != ana } ?? UUID()
            let check = AllergyCheck([FakeRecipeService.nuts(stranger)], eaters: eaters, in: household())
            XCTAssertEqual(check.warnings.map(\.person), [.init(id: stranger, name: String(localized: "Member"))])
        }
    }

    func testAMemberWithoutACheckHasNothingChecked() {
        let check = AllergyCheck([], in: household(["nuts", "kiwi"]), name: { "name of \($0)" })
        XCTAssertEqual(check.unchecked.map(\.allergy), ["name of nuts", "name of kiwi"])
        XCTAssertTrue(check.warnings.isEmpty)
        XCTAssertTrue(AllergyCheck([], in: household([])).findings.isEmpty)
    }

    func testAListSaysWhatNobodyCouldCheck() {
        let kiwi = MemberCheck(userID: mihai, unchecked: ["kiwi", "kiwi", "mango"])
        XCTAssertTrue(AllergyCheck([kiwi], eaters: [ana], in: household()).notices.isEmpty)
        let list = ["kiwi", "mango"].formatted(.list(type: .and))
        let unsure = AllergyCheck.Notice(isConflict: false, text: String(localized: "check: \(list) (\("Mihai"))"))
        XCTAssertEqual(AllergyCheck([kiwi], in: household()).notices, [unsure])
        let both = AllergyCheck([kiwi, FakeRecipeService.nuts(ana)], in: household()).notices
        XCTAssertEqual(both.map(\.isConflict), [true, false])
        XCTAssertEqual(both.last, unsure)
    }

    private func list(_ names: String...) -> String { names.formatted(.list(type: .and)) }

    private func dish(_ title: String, _ check: AllergyCheck, _ variant: String = "Original", id: UUID = UUID()) -> AllergyCheck.Dish {
        AllergyCheck.Dish(id: id, title: title, variant: variant, check: check)
    }

    /// The dish changed for someone has the title of the shared one.
    func testChangedDishesCountOnTheirOwn() {
        let kiwi = AllergyCheck([MemberCheck(userID: mihai, unchecked: ["kiwi"])], in: household()), fine = AllergyCheck([MemberCheck(userID: mihai)], in: household())
        let shared = (0..<7).map { dish("D\($0)", fine) }, own = (0..<7).map { dish("D\($0)", kiwi, "Mihai's") }
        XCTAssertEqual(AllergyCheck.unsure(shared + own), .init(
            lines: ["\((0..<7).map { "D\($0) (Mihai's)" }.formatted(.list(type: .and))): kiwi (Mihai)"]), "Seven of 14, not all seven")
        let most = AllergyCheck.unsure(shared.suffix(6) + own)
        XCTAssertEqual(most, .init(common: [.init(
            allergies: "kiwi (Mihai)", titles: ["D0"] + (1..<7).map { "D\($0) (Mihai's)" }, isAll: false)]), "The variant is named where it takes that")
        // One dish at two meals, with him at only one of them.
        let id = UUID()
        XCTAssertEqual(AllergyCheck.unsure([dish("Soup", fine, id: id), dish("Soup", kiwi, id: id)]), .init(lines: ["Soup: kiwi (Mihai)"]))
    }

    func testThePlanSaysWhichRecipesItCantBeSureAbout() {
        let kiwi = MemberCheck(userID: mihai, unchecked: ["kiwi", "kiwi"])
        let both = MemberCheck(userID: mihai, unchecked: ["kiwi", "mango"])
        let soup = dish("Soup", AllergyCheck([kiwi], in: household()))
        let unsure = AllergyCheck.unsure([
            soup, dish("Cake", AllergyCheck([both], in: household())),
            dish("Pie", AllergyCheck([kiwi, FakeRecipeService.nuts(ana)], in: household())),
            dish("Salad", AllergyCheck([kiwi], eaters: [ana], in: household())), soup,
        ])
        XCTAssertEqual(unsure, AllergyCheck.Unsure(lines: [
            "\(list("Soup", "Pie")): kiwi (Mihai)", "Cake: \(list("kiwi (Mihai)", "mango (Mihai)"))",
        ]), "Three have few names. Mihai doesn't eat the salad")
        XCTAssertNil(AllergyCheck.unsure([dish("Soup", AllergyCheck([MemberCheck(userID: mihai)], in: household()))]))
        XCTAssertNil(AllergyCheck.unsure([]))
    }

    /// As with an allergy that no list of words covers: then no recipe can be checked for it.
    func testWhatNearlyAllDishesHaveIsSaidOnce() {
        let kiwi = MemberCheck(userID: mihai, unchecked: ["kiwi"]), both = MemberCheck(userID: mihai, unchecked: ["mango", "kiwi"])
        func dishes(_ count: Int, _ check: MemberCheck, _ name: String = "D") -> [AllergyCheck.Dish] {
            (0..<count).map { dish("\(name)\($0)", AllergyCheck([check], in: household())) }
        }
        let fine = MemberCheck(userID: mihai), names = (0..<43).map { "D\($0)" }
        let many = dishes(43, kiwi)
        let all = AllergyCheck.unsure(many + many)
        XCTAssertEqual(all, .init(common: [.init(allergies: "kiwi (Mihai)", titles: names, isAll: true)]), "A dish that comes twice counts once")
        // Most of them. What only a few have is still said with their names.
        let most = AllergyCheck.unsure(dishes(4, kiwi) + dishes(2, both, "E") + dishes(5, fine, "F"))
        XCTAssertEqual(most, .init(
            common: [.init(allergies: "kiwi (Mihai)", titles: ["D0", "D1", "D2", "D3", "E0", "E1"], isAll: false)],
            lines: ["\(list("E0", "E1")): mango (Mihai)"]))
        // Half isn't most.
        let half = AllergyCheck.unsure(dishes(4, kiwi) + dishes(4, fine, "F"))
        XCTAssertEqual(half, .init(lines: ["\(list("D0", "D1", "D2", "D3")): kiwi (Mihai)"]))
        // Two that all have share a line, and those of another person don't get lost in it.
        let two = AllergyCheck.unsure((0..<4).map {
            dish("D\($0)", AllergyCheck([both, MemberCheck(userID: ana, unchecked: ["kiwi"])], in: household()))
        })
        XCTAssertEqual(two?.common.map(\.allergies).count, 1)
        for allergy in ["mango (Mihai)", "kiwi (Mihai)", "kiwi (Ana)"] { XCTAssertEqual(two?.common[0].allergies.contains(allergy), true, allergy) }
        XCTAssertEqual(two?.lines, [])
    }

    func testTheOneLineSaysForHowManyDishes() {
        let all = AllergyCheck.Unsure.Common(allergies: "kiwi (Mihai)", titles: (0..<43).map(String.init), isAll: true)
        let most = AllergyCheck.Unsure.Common(allergies: "kiwi (Mihai)", titles: (0..<12).map(String.init), isAll: false)
        for text in [all.text, most.text] { XCTAssertTrue(text.contains("kiwi (Mihai)"), text) }
        XCTAssertTrue(all.text.contains("43"), all.text)
        XCTAssertTrue(most.text.contains("12"), most.text)
        XCTAssertNotEqual(all.text, AllergyCheck.Unsure.Common(allergies: "kiwi (Mihai)", titles: all.titles, isAll: false).text)
    }

    func testPlanningByHandAsksUnlessItIsSafeForEveryoneWhoEats() {
        let kiwi = MemberCheck(userID: mihai, unchecked: ["kiwi"]), fine = MemberCheck(userID: mihai)
        XCTAssertNil(AllergyCheck([fine], in: household()).planQuestion)
        XCTAssertNil(AllergyCheck([kiwi], eaters: [ana], in: household()).planQuestion)
        let unsure = AllergyCheck([kiwi], in: household())
        XCTAssertEqual(unsure.planQuestion, unsure.unsure)
        XCTAssertEqual(unsure.planQuestion?.contains("kiwi (Mihai)"), true)
        let both = AllergyCheck([kiwi, FakeRecipeService.nuts(ana)], in: household())
        XCTAssertEqual(both.planQuestion?.split(separator: "\n").count, 2, "The conflict comes first")
        XCTAssertEqual(both.planQuestion?.hasSuffix(both.unsure!), true)
    }

    func testTwoPeopleWithOneNameStayApart() {
        let other = UUID()
        var info = household()
        info = HouseholdInfo(id: info.id, name: "P", members: info.members + [HouseholdMember(userID: other, displayName: "Mihai", role: .member)], currentUserID: ana)
        XCTAssertEqual(AllergyCheck([FakeRecipeService.nuts(other)], in: household([])).warnings.count, 1)
        XCTAssertEqual(AllergyCheck([FakeRecipeService.nuts(mihai)], in: info).canStayAway.map(\.id), [mihai])
    }

    func testOnesOwnWarningWithoutAName() {
        let check = AllergyCheck([FakeRecipeService.nuts(ana)], in: household(anasName: nil))
        XCTAssertEqual(check.warnings.map(\.sentence), [String(localized: "You are allergic to \(Allergen.nuts.name).")])
        XCTAssertEqual(check.canStayAway.map(\.notEating), [String(localized: "I'm not eating")])
    }

    func testPeopleWithoutANameAreNumbered() {
        let info = household(anasName: " ", me: mihai)
        XCTAssertEqual(info.people.map(\.name), [String(localized: "Member \(1)"), "Mihai"])
        XCTAssertEqual(info.people.last?.allergies, ["nuts"])
    }
}
