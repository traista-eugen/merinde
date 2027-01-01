import XCTest
@testable import Merinde

/// What correcting a receipt does to its lines, and when it can be saved.
final class ReceiptLineTests: XCTestCase {
    private func found(_ name: String, allergens: [String] = [], packs: [Pack] = [], ticked: UUID? = nil) -> FoundProduct {
        FoundProduct(id: UUID(), name: name, allergens: allergens, packs: packs, tickedID: ticked)
    }

    // MARK: Allergens

    func testAnotherProductNeverChangesWhatTheReceiptNames() {
        var line = FakeReceiptService.line("Unt de arahide", allergens: ["peanuts", "milk"])
        XCTAssertFalse(line.needsCheck)
        line.choose(found("Unt", allergens: ["milk"]))
        XCTAssertEqual(line.allergens, ["peanuts", "milk"])
        XCTAssertEqual(line.hiddenAllergens, ["peanuts"])
        XCTAssertTrue(line.needsCheck, "It has to be seen")
        line.choose(new: "Unt nou")
        XCTAssertEqual(line.allergens, ["peanuts", "milk"])
        XCTAssertEqual(line.hiddenAllergens, [], "The new product is made with them")
        XCTAssertFalse(line.needsCheck)
        line.choose(found("Unt de arahide", allergens: ["milk", "peanuts"]))
        XCTAssertEqual(line.hiddenAllergens, [])
        XCTAssertFalse(line.needsCheck)
    }

    func testAnAllergenIsAskedAboutAgainForEachProduct() {
        var line = FakeReceiptService.line(allergens: ["peanuts"], hidden: ["peanuts"])
        XCTAssertTrue(line.needsCheck)
        line.confirm()
        XCTAssertFalse(line.needsCheck)
        line.choose(found("Margarină"))
        XCTAssertTrue(line.needsCheck)
        XCTAssertEqual(FakeReceiptService.draft([line]).unseenAllergens, [line])
    }

    func testAHiddenAllergenStillShowsAfterConfirming() {
        var line = FakeReceiptService.line(allergens: ["peanuts"], hidden: ["peanuts"])
        line.confirm()
        XCTAssertEqual(line.hiddenAllergens, ["peanuts"])
    }

    // MARK: The product

    func testAGuessIsCheckedOnce() {
        var line = ReceiptLine(rawText: "GARL", name: "Usturoi", paid: 100, isUncertain: true)
        XCTAssertTrue(line.needsCheck)
        line.confirm()
        XCTAssertFalse(line.needsCheck)
    }

    func testAProductThatIsGoneHasToBeReplaced() {
        var line = FakeReceiptService.line()
        line.loseProduct()
        line.confirm()
        XCTAssertTrue(line.needsCheck, "Saying it is right isn't enough")
        XCTAssertFalse(line.isValid)
        line.choose(found("Unt"))
        XCTAssertTrue(line.isValid)
        XCTAssertFalse(line.needsCheck)
    }

    func testAPackThatWasTheOtherProductsGoes() {
        var line = ReceiptLine(rawText: "SMANT", product: ReceiptProduct(id: UUID(), name: "Smântână"), name: "Smântână", pack: Pack(amount: 400, unit: .g), paid: 1)
        line.choose(found("Lapte", packs: [Pack(amount: 1, unit: .l)]))
        XCTAssertNil(line.pack)
        XCTAssertTrue(line.asksForPack)
        XCTAssertEqual(line.packs, [Pack(amount: 1, unit: .l)])
    }

    func testAPackThatIsPrintedStays() {
        var line = FakeReceiptService.line()
        line.choose(found("Margarină"))
        XCTAssertEqual(line.pack, Pack(amount: 200, unit: .g))
        line.choose(new: "Altceva")
        XCTAssertEqual(line.pack, Pack(amount: 200, unit: .g))
    }

    func testAPrintedSizeIsFoundInOtherUnits() {
        XCTAssertTrue(Pack(amount: 1500, unit: .ml).isPrinted(in: "APA PLATA 1,5L"))
        XCTAssertTrue(Pack(amount: 0.4, unit: .kg).isPrinted(in: "smant 400 g"))
        XCTAssertFalse(Pack(amount: 400, unit: .g).isPrinted(in: "SMANT 1400G"))
        XCTAssertFalse(Pack(amount: 400, unit: .g).isPrinted(in: "SMANT 400"))
    }

    func testANewNameHasToFit() {
        var line = FakeReceiptService.line()
        line.choose(new: "  ")
        XCTAssertFalse(line.isValid)
        line.choose(new: String(repeating: "a", count: 81))
        XCTAssertFalse(line.isValid)
        line.choose(new: " Unt ")
        XCTAssertTrue(line.isValid)
        XCTAssertEqual(line.name, "Unt")
    }

    // MARK: What was ticked

    func testTheProductBringsItsTick() {
        let tick = UUID()
        var line = FakeReceiptService.line()
        line.choose(found("Smântână", ticked: tick))
        XCTAssertEqual(line.tickedID, tick)
        line.choose(new: "Altceva")
        XCTAssertNil(line.tickedID)
    }

    func testAnAnswerByHandStays() {
        let tick = UUID()
        var line = FakeReceiptService.line()
        line.link(to: tick)
        line.choose(found("Smântână"))
        XCTAssertEqual(line.tickedID, tick)
        XCTAssertFalse(line.isNotTicked)
        line.link(to: nil)
        XCTAssertTrue(line.isNotTicked)
        line.choose(found("Smântână", ticked: tick))
        XCTAssertNil(line.tickedID)
        XCTAssertTrue(line.isNotTicked, "Else the backend links it again")
        line.choose(found("Unt", ticked: UUID()))
        XCTAssertNotNil(line.tickedID, "Another food that was ticked is another question")
        XCTAssertFalse(line.isNotTicked)
        line.link(to: tick)
        XCTAssertEqual(line.tickedID, tick)
    }

    func testWithoutAnAnswerTheBackendMayLinkIt() {
        XCTAssertFalse(FakeReceiptService.line().isNotTicked)
    }

    func testWhatIsLinkedGoesAlongToThePantry() {
        var line = FakeReceiptService.line()
        line.goesToPantry = false
        line.link(to: UUID())
        XCTAssertTrue(line.goesToPantry, "Else the server doesn't fill in the amount")
    }

    func testAProductThatWasTickedGoesAlongThoughItWasReadAsNoFood() {
        var wafers = ReceiptLine(rawText: "NAPOLITANE", name: "Napolitane", paid: 300, isFood: false, allergens: ["nuts"])
        wafers.choose(found("Napolitane", ticked: UUID()))
        XCTAssertTrue(wafers.goesToPantry, "There is no switch, and the food in the pantry has to get the allergens")
        XCTAssertTrue(wafers.isFood)
        wafers.choose(found("Detergent"))
        XCTAssertFalse(wafers.goesToPantry, "It is what it was read as")
        XCTAssertFalse(wafers.isFood)
    }

    func testAProductThatWasTickedGoesAlongThoughTheSwitchWasOff() {
        var line = FakeReceiptService.line()
        line.goesToPantry = false
        line.choose(found("Smântână", ticked: UUID()))
        XCTAssertTrue(line.goesToPantry)
        line.link(to: nil)
        XCTAssertFalse(line.goesToPantry, "The switch shows again, as it was left")
    }

    func testTwoLinesCanBeTheSameTick() {
        let tick = TickedFood(id: UUID(), name: "Lapte", quantity: 2, unit: .l, level: nil)
        var draft = FakeReceiptService.draft([FakeReceiptService.line(ticked: tick.id), FakeReceiptService.line()])
        draft.ticked = [tick]
        draft.change(draft.lines[1].id) { $0.link(to: tick.id) }
        XCTAssertEqual(draft.fromList.count, 2)
    }

    // MARK: Another date

    func testACorrectedDateAsksAgainWhatWasTicked() {
        var draft = FakeReceiptService.draft([
            FakeReceiptService.line("Lapte"), FakeReceiptService.line("lapte"), FakeReceiptService.line("X"),
            ReceiptLine(name: "Pungă", paid: 50, isFood: false),
        ])
        draft.ticked = [TickedFood(id: UUID(), name: "Ouă", quantity: nil, unit: nil, level: nil)]
        XCTAssertFalse(draft.needsTicks)
        let same = draft.date
        draft.date = same
        XCTAssertFalse(draft.needsTicks)
        draft.date = Day("2026-10-20")
        XCTAssertTrue(draft.needsTicks)
        XCTAssertEqual(draft.namesToFind, ["Lapte", "Ouă"], "Each once, only food, and what the server can search for")
        draft.setTicks(from: [])
        XCTAssertFalse(draft.needsTicks)
    }

    func testTheTicksOfAnotherDate() {
        func tick(_ name: String) -> TickedFood { TickedFood(id: UUID(), name: name, quantity: 1, unit: .l, level: nil) }
        let old = tick("Lapte"), stays = tick("Smântână"), byHand = tick("Ouă"), new = UUID(), other = UUID()
        let milk = FakeReceiptService.line("Lapte", ticked: old.id), cream = FakeReceiptService.line("Smântână Zuzu", ticked: stays.id)
        var eggs = FakeReceiptService.line("Ouă M"), butter = FakeReceiptService.line("Unt"), rejected = FakeReceiptService.line("Iaurt", ticked: other)
        eggs.link(to: byHand.id)
        rejected.link(to: nil)
        butter.choose(new: "Unt de țară")
        var draft = FakeReceiptService.draft([milk, cream, eggs, butter, rejected])
        draft.ticked = [old, stays, byHand]
        draft.date = Day("2026-10-20")
        func product(_ line: ReceiptLine, _ tick: UUID?) -> FoundProduct {
            FoundProduct(id: line.product?.id ?? UUID(), name: line.name, allergens: [], packs: [], tickedID: tick)
        }
        draft.setTicks(from: [
            product(milk, nil), product(butter, new), product(rejected, other),
            FoundProduct(id: UUID(), name: "Smântână", allergens: [], packs: [], tickedID: stays.id),
        ])
        XCTAssertNil(draft.lines[0].tickedID, "Of the wrong days")
        XCTAssertEqual(draft.lines[1].tickedID, stays.id, "Still around that day, under another name")
        XCTAssertEqual(draft.lines[2].tickedID, byHand.id, "The person said so")
        XCTAssertEqual(draft.lines[3].tickedID, new, "A new product by its name")
        XCTAssertNil(draft.lines[4].tickedID, "The person said no")
        XCTAssertEqual(draft.ticked.map(\.id), [stays.id, byHand.id, new, other])
        XCTAssertEqual(draft.ticked[0], stays, "With its amount")
    }

    func testWhereEachLineShows() {
        let tick = TickedFood(id: UUID(), name: "Lapte", quantity: 1, unit: .l, level: nil)
        let other = TickedFood(id: UUID(), name: "Ouă", quantity: nil, unit: nil, level: nil)
        let uncertain = ReceiptLine(name: "Usturoi", paid: 1, tickedID: tick.id, isUncertain: true)
        let linked = FakeReceiptService.line(ticked: tick.id), plain = FakeReceiptService.line()
        var draft = FakeReceiptService.draft([uncertain, linked, plain])
        draft.ticked = [tick, other]
        XCTAssertEqual(draft.toCheck, [uncertain])
        XCTAssertEqual(draft.fromList, [linked])
        XCTAssertEqual(draft.matched, [plain])
        XCTAssertEqual(draft.unmatchedTicks, [other])
    }

    // MARK: Food and amounts

    func testABagIsForSpendingOnlyUntilSomebodySaysItIsFood() {
        var bag = ReceiptLine(name: "Pungă", paid: 50, isFood: false)
        XCTAssertFalse(bag.goesToPantry)
        XCTAssertFalse(bag.isFood)
        XCTAssertFalse(bag.asksForPack)
        bag.goesToPantry = true
        XCTAssertTrue(bag.isFood)
    }

    func testOnlyAnItemGoesToThePantry() {
        XCTAssertFalse(ReceiptLine(kind: .deposit, name: "SGR", paid: 50).goesToPantry)
        XCTAssertFalse(ReceiptLine(kind: .return, name: "SGR", paid: 50).goesToPantry)
    }

    func testAmounts() {
        func text(_ quantity: Double, _ unit: PantryUnit, _ pack: Pack?) -> String? {
            ReceiptLine(name: "A", quantity: quantity, unit: unit, pack: pack, paid: 1).amountText
        }
        XCTAssertEqual(text(1, .pc, Pack(amount: 400, unit: .g)), "400 g")
        XCTAssertEqual(text(2, .pc, Pack(amount: 400, unit: .g)), "2 × 400 g")
        XCTAssertNil(text(1, .pc, nil))
        XCTAssertNil(text(1, .pc, .piece))
        XCTAssertEqual(text(3, .kg, nil), "3 kg")
        XCTAssertEqual(text(0.345, .kg, nil), "\(0.345.formatted()) kg", "As the scale says")
        XCTAssertEqual(text(0.004, .kg, nil), "\(0.004.formatted()) kg")
        XCTAssertNil(ReceiptLine(name: "A", quantity: nil, paid: 1).amountText)
    }

    // MARK: Before saving

    func testAReturnIsTakenOffTheSum() {
        let lines = [
            FakeReceiptService.line(paid: 1000), ReceiptLine(kind: .deposit, name: "SGR", paid: 50), ReceiptLine(kind: .return, name: "SGR", paid: 150),
        ]
        var draft = FakeReceiptService.draft(lines)
        XCTAssertEqual(draft.total, 900)
        XCTAssertEqual(draft.difference, 0)
        draft.total = 1329
        XCTAssertEqual(draft.difference, 429)
        draft.total = nil
        XCTAssertNil(draft.difference)
    }

    func testWhatMustBeThereToSave() {
        let whole = FakeReceiptService.draft()
        XCTAssertTrue(whole.canSave)
        func without(_ change: (inout ReceiptDraft) -> Void) -> Bool {
            var draft = whole
            change(&draft)
            return draft.canSave
        }
        XCTAssertFalse(without { $0.date = nil })
        XCTAssertFalse(without { $0.total = nil })
        XCTAssertFalse(without { $0.currency = nil })
        XCTAssertFalse(without { $0.lines.append(ReceiptLine(name: "", paid: 1)) })
        XCTAssertFalse(without { $0.lines[0].paid = nil })
        XCTAssertFalse(without { $0.lines[0].discount = nil })
        for quantity in [nil, 0, 0.0001, 100_001] { XCTAssertFalse(without { $0.lines[0].quantity = quantity }) }
        for pack in [0, 0.0001, 100_001] { XCTAssertFalse(without { $0.lines[0].pack = Pack(amount: pack, unit: .g) }) }
        XCTAssertTrue(without { ($0.lines[0].quantity, $0.lines[0].pack) = (0.001, Pack(amount: 100_000, unit: .g)) })
        XCTAssertFalse(without { $0.lines = Array(repeating: $0.lines[0], count: 201) })
        XCTAssertFalse(without { $0.status = .waiting })
        XCTAssertFalse(without { ($0.country, $0.currency) = (nil, "EUR") }, "Euros don't say which country")
        XCTAssertTrue(without { $0.country = nil })
        XCTAssertTrue(without { $0.chain = nil })
    }

    func testAnOldYearIsAskedAboutOnce() {
        let today = Day("2026-10-27")!
        var draft = FakeReceiptService.draft()
        for (date, isOdd) in [("2026-10-27", false), ("2025-10-27", false), ("2025-10-26", true), ("2026-10-28", true), ("2024-12-01", true)] {
            draft.date = Day(date)
            XCTAssertEqual(draft.hasOddDate(today: today), isOdd, date)
        }
        draft.confirmDate()
        XCTAssertFalse(draft.hasOddDate(today: today))
        draft.date = Day("2023-10-27")
        XCTAssertTrue(draft.hasOddDate(today: today), "Another date is another question")
    }

    func testAnAmountNobodyKnowsHasNoDifference() {
        var draft = FakeReceiptService.draft([FakeReceiptService.line(), FakeReceiptService.line()])
        draft.lines[1].paid = nil
        XCTAssertNil(draft.difference)
        draft.lines[0].discount = 100
        draft.lines[1].discount = nil
        XCTAssertEqual(draft.saved, 100)
        XCTAssertNil(draft.lines[1].regularPrice)
    }

    // MARK: Money

    func testWhatCantBeReadIsNothingAndNotTheLastNumber() {
        XCTAssertEqual(TypedAmount.money("1,23", isOptional: false), 123)
        XCTAssertNil(TypedAmount.money("1.234", isOptional: false))
        XCTAssertNil(TypedAmount.money("", isOptional: false))
        XCTAssertEqual(TypedAmount.money(" ", isOptional: true), 0, "No discount")
        XCTAssertNil(TypedAmount.money("1.234", isOptional: true))
        XCTAssertNil(TypedAmount.money(TypedAmount.unread, isOptional: true), "Opened again, it still can't be read")
        XCTAssertEqual(TypedAmount.quantity("0,345"), 0.345)
        for text in ["", "0", "1,2,3", "100001", "0,0001"] { XCTAssertNil(TypedAmount.quantity(text), text) }
    }

    func testMoneyIsWrittenAsThePhoneDoes() {
        let ro = Locale(identifier: "ro_RO"), us = Locale(identifier: "en_US")
        XCTAssertEqual(Money.text(1029, "RON", locale: ro).replacing("\u{a0}", with: " "), "10,29 RON")
        XCTAssertEqual(Money.text(1029, "EUR", locale: us), "€10.29")
        XCTAssertEqual(Money.plain(123_456, locale: ro), "1.234,56")
        XCTAssertEqual(Money.editable(123_450, locale: ro), "1234,50")
        XCTAssertEqual(Money.plain(5, locale: us), "0.05")
    }

    func testTypedMoney() {
        for (text, amount) in [("8,29", 829), ("8.3", 830), ("8", 800), ("0,05", 5), ("1.234,56", 123_456), ("1,234.56", 123_456), (" 10,29 ", 1029), ("1.234.567", 123_456_700 > Money.most ? nil : 0)] as [(String, Int?)] {
            XCTAssertEqual(Money.parse(text), amount, text)
        }
        for text in ["", "1.234", "8,2,9", "8,293", "-5", "abc", "1.234.56", "12,34,56", "1000000,01"] { XCTAssertNil(Money.parse(text), text) }
        XCTAssertEqual(Money.parse(Money.editable(829)), 829)
    }
}
