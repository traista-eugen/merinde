import XCTest
@testable import Merinde

@MainActor
final class HouseholdModelTests: XCTestCase {
    private func makeModel(_ fake: FakeHouseholdService = FakeHouseholdService()) -> (HouseholdModel, FakeHouseholdService) {
        (HouseholdModel(service: fake), fake)
    }

    private func household(role: HouseholdMember.Role) -> HouseholdInfo {
        HouseholdInfo(
            id: UUID(), name: "Popescu",
            members: [HouseholdMember(userID: FakeHouseholdService.me, displayName: "Ana", role: role)],
            currentUserID: FakeHouseholdService.me)
    }

    func testOpensOfflineWithTheLastHousehold() async {
        let store = PhoneStore(folder: .temporaryDirectory.appending(path: "household-\(UUID().uuidString)"))
        let fake = FakeHouseholdService()
        let known = household(role: .member)
        fake.household = known
        await HouseholdModel(service: fake, store: store).load()

        fake.currentError = URLError(.notConnectedToInternet)
        let model = HouseholdModel(service: fake, store: store)
        model.restore(for: UUID())
        XCTAssertEqual(model.state, .loading, "someone else's stays hidden")
        model.restore(for: FakeHouseholdService.me)
        await model.load()
        XCTAssertEqual(model.state, .member(known))

        fake.currentError = nil
        fake.household = nil
        await model.load()
        XCTAssertEqual(model.state, HouseholdState.none)
        XCTAssertNil(store.read(HouseholdInfo.self, from: "household.json"), "no longer in it")
    }

    func testSigningOutForgetsTheHousehold() async {
        let store = PhoneStore(folder: .temporaryDirectory.appending(path: "household-\(UUID().uuidString)"))
        let fake = FakeHouseholdService()
        fake.household = household(role: .member)
        let model = HouseholdModel(service: fake, store: store)
        await model.load()
        model.reset()
        model.restore(for: FakeHouseholdService.me)
        XCTAssertEqual(model.state, .loading)
    }

    func testStartsLoading() {
        XCTAssertEqual(makeModel().0.state, .loading)
    }

    func testNewUserHasNoHousehold() async {
        let (model, _) = makeModel()
        await model.load()
        XCTAssertEqual(model.state, .none)
        XCTAssertNil(model.household)
    }

    func testExistingMemberLoadsTheirHousehold() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        XCTAssertEqual(model.household?.name, "Popescu")
        XCTAssertEqual(model.household?.isOwner, false)
        XCTAssertNil(model.invite)
        XCTAssertFalse(fake.calls.contains("activeInvite"), "Only owners look for invites")
    }

    func testOwnerLoadsTheirActiveInvite() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        let invite = InviteInfo(code: try XCTUnwrap(InviteCode("K7M2QX9P")), expiresAt: .distantFuture, uses: 1, maxUses: 5)
        fake.invite = invite
        await model.load()
        XCTAssertEqual(model.household?.isOwner, true)
        XCTAssertEqual(model.invite, invite)
    }

    func testReloadingShowsNewMembersAndUsedPlaces() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        let code = try XCTUnwrap(InviteCode("K7M2QX9P"))
        fake.invite = InviteInfo(code: code, expiresAt: .distantFuture, uses: 0, maxUses: 5)
        await model.load()
        XCTAssertEqual(model.household?.members.count, 1)
        XCTAssertEqual(model.invite?.uses, 0)

        // Bogdan joins from another phone.
        var members = try XCTUnwrap(fake.household).members
        members.append(HouseholdMember(userID: UUID(), displayName: "Bogdan", role: .member))
        fake.household = HouseholdInfo(id: UUID(), name: "Popescu", members: members, currentUserID: FakeHouseholdService.me)
        fake.invite = InviteInfo(code: code, expiresAt: .distantFuture, uses: 1, maxUses: 5)
        await model.load()
        XCTAssertEqual(model.household?.members.count, 2)
        XCTAssertEqual(model.invite?.uses, 1)
    }

    func testReloadDropsAnExpiredCode() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        fake.invite = InviteInfo(code: try XCTUnwrap(InviteCode("K7M2QX9P")), expiresAt: .distantFuture, uses: 0, maxUses: 5)
        await model.load()
        XCTAssertNotNil(model.invite)
        fake.invite = nil
        await model.load()
        XCTAssertNil(model.invite)
    }

    func testFailedInviteRefreshKeepsTheOldCodeAndShowsNoError() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        let invite = InviteInfo(code: try XCTUnwrap(InviteCode("K7M2QX9P")), expiresAt: .distantFuture, uses: 0, maxUses: 5)
        fake.invite = invite
        await model.load()
        fake.activeInviteError = URLError(.timedOut)
        await model.load()
        XCTAssertEqual(model.invite, invite)
        XCTAssertNil(model.errorMessage)
    }

    func testSigningOutWhileLoadingDropsTheLateAnswer() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        fake.whileWaiting = { await MainActor.run { model.reset() } }
        await model.load()
        XCTAssertEqual(model.state, .loading, "The previous person's household must not appear")
    }

    func testSigningOutWhileLoadingTheInviteDropsIt() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        fake.invite = InviteInfo(code: try XCTUnwrap(InviteCode("K7M2QX9P")), expiresAt: .distantFuture, uses: 0, maxUses: 5)
        // Reset only while the invite is read, after the household itself came back.
        let calls = Counter()
        fake.whileWaiting = { if calls.next() == 2 { await MainActor.run { model.reset() } } }
        await model.load()
        XCTAssertNil(model.invite)
    }

    func testSigningOutWhileMakingAnInviteDropsTheCode() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        fake.whileWaiting = { await MainActor.run { model.reset() } }
        await model.createInvite()
        XCTAssertNil(model.invite)
    }

    func testSigningOutWhileMakingAnInviteDropsItsError() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        fake.error = APIError.refused(.ownerOnly)
        fake.whileWaiting = { await MainActor.run { model.reset() } }
        await model.createInvite()
        XCTAssertNil(model.errorMessage)
    }

    func testFailedFirstLoadCanBeRetried() async {
        let (model, fake) = makeModel()
        fake.currentError = URLError(.notConnectedToInternet)
        await model.load()
        XCTAssertEqual(model.state, .failed("Needs internet. Check your connection and try again."))
        fake.currentError = nil
        await model.retry()
        XCTAssertEqual(model.state, .none)
    }

    func testFailedRefreshKeepsTheHouseholdOnScreen() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        fake.currentError = URLError(.timedOut)
        await model.load()
        XCTAssertNotNil(model.household)
        XCTAssertNotNil(model.errorMessage)
    }

    func testCreateTrimsTheNameAndShowsTheNewHousehold() async {
        let (model, fake) = makeModel()
        await model.create(name: "  Popescu \n")
        XCTAssertEqual(fake.calls, ["create Popescu", "current", "activeInvite"])
        XCTAssertEqual(model.household?.name, "Popescu")
        XCTAssertEqual(model.household?.isOwner, true)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isWorking)
    }

    func testCreateSavesYourNameBeforeLoading() async {
        let (model, fake) = makeModel()
        await model.create(name: "Popescu", yourName: "  Ana ")
        XCTAssertEqual(fake.calls, ["create Popescu", "setDisplayName Ana", "current", "activeInvite"])
    }

    func testJoinSavesYourName() async {
        let (model, fake) = makeModel()
        await model.join(code: "K7M2QX9P", yourName: "Bogdan")
        XCTAssertEqual(fake.calls, ["join K7M2QX9P", "setDisplayName Bogdan", "current"])
    }

    func testAFailedNameDoesNotFailTheJoin() async {
        let (model, fake) = makeModel()
        fake.setNameError = URLError(.timedOut)
        await model.join(code: "K7M2QX9P", yourName: "Bogdan")
        XCTAssertNotNil(model.household)
        XCTAssertNil(model.errorMessage)
        // Kept, and saved as soon as it works.
        fake.setNameError = nil
        await model.load()
        await model.load()
        XCTAssertEqual(fake.calls.filter { $0 == "setDisplayName Bogdan" }.count, 2)
    }

    func testTheNameIsSavedWhenTheAnswerToCreateGotLost() async {
        let (model, fake) = makeModel()
        fake.error = APIError.refused(.alreadyInHousehold)
        fake.household = household(role: .owner)
        await model.create(name: "Popescu", yourName: "Ana")
        XCTAssertNotNil(model.household)
        XCTAssertTrue(fake.calls.contains("setDisplayName Ana"))
    }

    func testTheNameCanBeChanged() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        await model.setName("  Ana Maria ")
        XCTAssertEqual(fake.calls.last(where: { $0.hasPrefix("setDisplayName") }), "setDisplayName Ana Maria")
        XCTAssertNil(model.errorMessage)
        fake.setNameError = URLError(.badServerResponse)
        await model.setName("Ana")
        XCTAssertEqual(model.failure, .init(action: .name, message: String(localized: "Your name wasn't saved. Try again.")))
    }

    func testANameThatIsTooLongSaysSoBeforeAsking() async {
        let (model, fake) = makeModel()
        let long = String(repeating: "ă", count: 81)
        await model.create(name: long)
        XCTAssertEqual(model.failure, .init(action: .create, message: String(localized: "A name can have at most \(80) characters.")))
        await model.join(code: "K7M2QX9P", yourName: long)
        XCTAssertEqual(model.failure?.action, .join)
        XCTAssertEqual(fake.calls, [])
        await model.create(name: String(repeating: "ă", count: 80))
        XCTAssertNotNil(model.household)
    }

    func testAFailureKnowsWhichButtonItBelongsTo() async {
        let (model, fake) = makeModel()
        fake.error = URLError(.notConnectedToInternet)
        await model.create(name: "Popescu")
        XCTAssertEqual(model.failure?.action, .create)
        await model.join(code: "K7M2QX9P")
        XCTAssertEqual(model.failure?.action, .join)
        await model.join(code: "nope")
        XCTAssertEqual(model.failure?.action, .join)
    }

    func testCreateNeedsAName() async {
        let (model, fake) = makeModel()
        await model.create(name: "   ")
        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(model.errorMessage, "Give your household a name.")
    }

    func testJoinAcceptsATypedCodeAndBecomesAMember() async {
        let (model, fake) = makeModel()
        await model.join(code: " k7m2-qx9p ")
        XCTAssertEqual(fake.calls, ["join K7M2QX9P", "current"])
        XCTAssertEqual(model.household?.isOwner, false)
        XCTAssertNil(model.errorMessage)
    }

    func testJoinWithAMalformedCodeNeverCallsTheBackend() async {
        let (model, fake) = makeModel()
        await model.join(code: "nope")
        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(model.errorMessage, "That code isn't valid, was used up or has expired. Ask for a new one.")
    }

    func testRefusedCodeShowsOneLine() async {
        let (model, fake) = makeModel()
        fake.error = APIError.refused(.invalidInvite)
        await model.join(code: "K7M2QX9P")
        XCTAssertEqual(model.errorMessage, "That code isn't valid, was used up or has expired. Ask for a new one.")
        XCTAssertEqual(model.state, .loading, "The state is left alone; the form stays")
        XCTAssertFalse(model.isWorking)
    }

    func testAlreadyInAHouseholdShowsThatHousehold() async {
        let (model, fake) = makeModel()
        fake.error = APIError.refused(.alreadyInHousehold)
        fake.household = household(role: .member)
        await model.join(code: "K7M2QX9P")
        XCTAssertNotNil(model.household)
        XCTAssertNil(model.errorMessage)
    }

    func testOnlyOwnersMakeInvites() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        await model.createInvite()
        XCTAssertFalse(fake.calls.contains("newInvite"))
        XCTAssertNil(model.invite)
    }

    func testOwnerMakesAnInvite() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        let invite = InviteInfo(code: try XCTUnwrap(InviteCode("K7M2QX9P")), expiresAt: .distantFuture, uses: 0, maxUses: 5)
        fake.newInviteResult = invite
        await model.load()
        await model.createInvite()
        XCTAssertEqual(model.invite, invite)
    }

    func testRefusedInviteShowsOneLine() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        fake.error = URLError(.notConnectedToInternet)
        await model.createInvite()
        XCTAssertEqual(model.errorMessage, "Needs internet. Check your connection and try again.")
    }

    func testInviteLinkFillsTheCodeUntilTheHouseholdIsJoined() async throws {
        let (model, _) = makeModel()
        model.receive(url: try XCTUnwrap(URL(string: "merinde://join?code=K7M2QX9P")))
        XCTAssertEqual(model.pendingInviteCode?.rawValue, "K7M2QX9P")
        await model.join(code: "K7M2QX9P")
        XCTAssertNil(model.pendingInviteCode)
        XCTAssertFalse(model.ignoredInvite, "It was used")
    }

    func testOtherLinksAreIgnored() throws {
        let (model, _) = makeModel()
        model.receive(url: try XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertNil(model.pendingInviteCode)
    }

    func testInviteLinkIsIgnoredForMembers() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        model.receive(url: try XCTUnwrap(URL(string: "merinde://join?code=K7M2QX9P")))
        XCTAssertNil(model.pendingInviteCode)
        XCTAssertTrue(model.ignoredInvite, "And they are told")
        model.saidInviteIsIgnored()
        XCTAssertFalse(model.ignoredInvite)
    }

    func testAnInviteLinkThatOpensTheAppIsAnsweredForMembersToo() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        model.receive(url: try XCTUnwrap(URL(string: "merinde://join?code=K7M2QX9P")))
        XCTAssertFalse(model.ignoredInvite, "Not known yet")
        await model.load()
        XCTAssertNil(model.pendingInviteCode)
        XCTAssertTrue(model.ignoredInvite)
    }

    func testSignOutResetsButKeepsALinkedCode() async throws {
        let (model, _) = makeModel()
        await model.load()
        model.receive(url: try XCTUnwrap(URL(string: "merinde://join?code=K7M2QX9P")))
        model.reset()
        XCTAssertEqual(model.state, .loading)
        XCTAssertEqual(model.pendingInviteCode?.rawValue, "K7M2QX9P")
    }

    func testSigningOutWhileJoiningDoesNotLoadForTheNextPerson() async {
        let (model, fake) = makeModel()
        fake.currentError = APIError.refused(.ownerOnly)
        fake.whileWaiting = { await MainActor.run { model.reset() } }
        await model.join(code: "K7M2QX9P", yourName: "Bogdan")
        XCTAssertEqual(fake.calls, ["join K7M2QX9P"])
        XCTAssertEqual(model.state, .loading)
    }

    func testARefreshInFlightDoesNotReplaceACodeJustMade() async throws {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        // The refresh reads the invites (its second call) before the new code exists.
        let calls = Counter()
        fake.whileWaiting = { if calls.next() == 2 { await model.createInvite() } }
        await model.load()
        XCTAssertEqual(model.invite?.code.rawValue, "ABCDEFGH")
    }

    // MARK: Two at once

    func testAnOlderAnswerDoesntReplaceANewerOne() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        let once = Once()
        fake.whileWaiting = { @MainActor in
            guard once.first() else { return }
            fake.household = nil
            await model.load()
        }
        await model.load()
        XCTAssertEqual(model.state, HouseholdState.none, "Removed from it meanwhile")
    }

    func testAnOlderFailureDoesntReplaceANewerAnswer() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        let once = Once()
        fake.whileWaiting = { @MainActor in
            guard once.first() else { return }
            await model.load()
            fake.currentError = URLError(.timedOut)
        }
        await model.load()
        XCTAssertNotNil(model.household)
        XCTAssertNil(model.errorMessage)
    }

    func testAFailedLoadIsForgottenOnceOneWorks() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        fake.currentError = URLError(.timedOut)
        await model.load()
        XCTAssertEqual(model.failure?.action, .load)
        fake.currentError = nil
        await model.load()
        XCTAssertNil(model.failure)
    }

    func testAFailedLoadDoesntHideThatAnAllergyWasntSaved() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        fake.needsErrors = [URLError(.timedOut)]
        await model.setNeeds(MemberNeeds(allergies: ["nuts"]))
        let notSaved = model.failure
        XCTAssertEqual(notSaved?.action, .needs)
        fake.currentError = URLError(.timedOut)
        await model.load()
        XCTAssertEqual(model.failure, notSaved)
        fake.currentError = nil
        await model.load()
        XCTAssertEqual(model.failure, notSaved, "Reading the household doesn't save it either")
    }

    func testTheNextPersonDoesntWaitForTheLastOnesWork() async {
        let (model, fake) = makeModel()
        let gates = [Gate(), Gate()], calls = Counter()
        fake.whileWaiting = {
            let call = calls.next()
            if call <= gates.count { await gates[call - 1].wait() }
        }
        let first = Task { await model.join(code: "K7M2QX9P") }
        await until { calls.count == 1 }
        model.reset()
        XCTAssertFalse(model.isWorking)
        let second = Task { await model.join(code: "K7M2QX9P") }
        await until { calls.count == 2 }
        gates[0].open()
        await first.value
        XCTAssertTrue(model.isWorking, "Theirs is still running")
        gates[1].open()
        await second.value
        XCTAssertFalse(model.isWorking)
        XCTAssertNotNil(model.household)
    }

    // MARK: No household any more

    func testLookingForTheHouseholdAgainAndAgainHasPauses() async throws {
        let fake = FakeHouseholdService()
        let model = HouseholdModel(service: fake, checkPause: .milliseconds(200))
        // Each look gives another reason to look.
        fake.whileWaiting = { Task { await model.checkHousehold() } }
        await model.checkHousehold()
        await model.checkHousehold()
        let start = ContinuousClock.now
        await model.checkHousehold()
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(150))
        XCTAssertLessThanOrEqual(fake.calls.count, 3)
    }

    func testAServerThatSaysNoHouseholdToEverythingIsntAskedWithoutEnd() async throws {
        let server = FakeServer(address: URL(string: "https://server.test/api")!)
        server.replies = [.problem(403, "no_household")]
        let model = HouseholdModel(service: APIHouseholdService(client: server.client))
        server.session.onNoHousehold = { Task { @MainActor in await model.checkHousehold() } }
        _ = await thrown { _ = try await APIShoppingListService(client: server.client).items() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.map(\.line), ["GET /api/v1/list", "GET /api/v1/household"])
        XCTAssertEqual(model.state, HouseholdState.none)
    }

    // MARK: Diets and allergies

    func testNeedsShowAtOnceAndAreStored() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        let nuts = MemberNeeds(diets: ["vegan"], allergies: ["nuts"])
        fake.whileWaiting = { @MainActor in XCTAssertEqual(model.household?.me?.needs, nuts) }
        await model.setNeeds(nuts)
        XCTAssertEqual(fake.savedNeeds, [nuts])
        XCTAssertEqual(model.household?.me?.needs, nuts)
        XCTAssertNil(model.errorMessage)
    }

    func testRecipesWaitForAllergiesThatAreBeingSaved() async {
        let (model, fake) = makeModel()
        await model.create(name: "Popescu")
        XCTAssertEqual(model.storedAllergies, [FakeHouseholdService.me: []])
        let seen = Counter()
        fake.whileWaiting = { if await model.storedAllergies == nil { _ = seen.next() } }
        await model.setNeeds(MemberNeeds(allergies: ["nuts"]))
        XCTAssertEqual(seen.count, 1, "The server checks for the old ones until they are stored")
        XCTAssertEqual(model.storedAllergies, [FakeHouseholdService.me: ["nuts"]])
    }

    func testNeedsThatArentStoredAreTakenBackAndSaidSo() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .owner)
        await model.load()
        await model.setNeeds(MemberNeeds(allergies: ["nuts"]))
        fake.needsErrors = [URLError(.notConnectedToInternet)]
        await model.setNeeds(MemberNeeds(allergies: ["nuts", "milk"]))
        XCTAssertEqual(model.household?.me?.needs.allergies, ["nuts"], "The screen never shows an allergy that isn't stored")
        XCTAssertEqual(model.errorMessage, HouseholdFailure.message(for: URLError(.timedOut), action: .needs))
        // And the next try works.
        await model.setNeeds(MemberNeeds(allergies: ["nuts", "milk"]))
        XCTAssertEqual(fake.savedNeeds.last?.allergies, ["nuts", "milk"])
        XCTAssertNil(model.errorMessage)
    }

    func testQuickTapsAreSavedInOrder() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        let once = Once()
        fake.whileWaiting = { @MainActor in
            guard once.first() else { return }
            await model.setNeeds(MemberNeeds(allergies: ["nuts", "milk"]))
            await model.setNeeds(MemberNeeds(allergies: ["milk"]))
        }
        await model.setNeeds(MemberNeeds(allergies: ["nuts"]))
        XCTAssertEqual(fake.savedNeeds.map(\.allergies), [["nuts"], ["milk"]])
        XCTAssertEqual(model.household?.me?.needs.allergies, ["milk"])
    }

    func testARefreshDoesntUndoAChange() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        let once = Once()
        fake.whileWaiting = { @MainActor in
            if once.first() { await model.setNeeds(MemberNeeds(allergies: ["nuts"])) }
        }
        await model.load()
        XCTAssertEqual(model.household?.me?.needs.allergies, ["nuts"])
    }

    func testNeedsSavedAfterSigningOutDontShow() async {
        let (model, fake) = makeModel()
        fake.household = household(role: .member)
        await model.load()
        fake.whileWaiting = { @MainActor in model.reset() }
        fake.needsErrors = [URLError(.timedOut)]
        await model.setNeeds(MemberNeeds(allergies: ["nuts"]))
        XCTAssertEqual(model.state, .loading)
        XCTAssertNil(model.errorMessage)
    }
}

@MainActor
private final class Once {
    private var done = false
    func first() -> Bool {
        defer { done = true }
        return !done
    }
}
