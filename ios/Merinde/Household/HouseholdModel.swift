import Accessibility
import Foundation
import Observation

enum HouseholdState: Equatable {
    /// Waiting for the household to be read.
    case loading
    /// Signed in, but in no household yet: create or join one.
    case none
    case member(HouseholdInfo)
    /// The first load failed (offline, say); the person can retry.
    case failed(String)
}

/// Owns the household state and its actions: create, join and invite. Views read the properties and
/// call the methods.
@MainActor
@Observable
final class HouseholdModel {
    private(set) var state: HouseholdState = .loading {
        // For opening the app without internet.
        didSet {
            switch state {
            case .member(let info) where state != oldValue:
                store?.write(info, to: Self.file)
                if case .member(let old) = oldValue, old.id == info.id {
                    let left = old.memberIDs.subtracting(info.memberIDs), joined = info.memberIDs.subtracting(old.memberIDs)
                    if !left.isEmpty || !joined.isEmpty { onMembersChanged(left, joined) }
                }
            case .none: store?.erase(Self.file)
            default: break
            }
        }
    }
    /// Someone eats more or less from now on, so the plan has other parts.
    @ObservationIgnored var onPortionsSaved: () async -> Void = {}
    /// These are no longer in the household, and these are new.
    @ObservationIgnored var onMembersChanged: (_ left: Set<UUID>, _ joined: Set<UUID>) -> Void = { _, _ in }
    /// The owner's newest invite code that still works.
    private(set) var invite: InviteInfo?
    private(set) var isWorking = false
    /// What failed last, for the message next to it.
    private(set) var failure: Failure?
    var errorMessage: String? { failure?.message }
    /// Someone who has a household opened an invite link. Said once.
    private(set) var ignoredInvite = false
    /// A code from an invite link, waiting to be put into the join form.
    private(set) var pendingInviteCode: InviteCode?

    struct Failure: Equatable {
        let action: HouseholdAction
        let message: String
    }

    private let service: any HouseholdService
    private let store: PhoneStore?
    private static let file = "household.json"
    /// Counts sign-outs, so a `load()` that was waiting on the network when one happened drops its result
    /// instead of showing the previous person's household to the next one.
    private var resetCount = 0
    private var order = LoadOrder()
    /// Someone is looking whether there still is a household, or did just now.
    private var isChecking = false
    private var lastCheck: ContinuousClock.Instant?
    /// At least this long between two such looks.
    private let checkPause: Duration
    /// Counts changes made here to the person's own needs and the meal times, so a load that began before one doesn't undo it on screen.
    private var needsChanges = 0
    /// Shown on screen but not stored yet.
    private var unsavedNeeds: MemberNeeds?
    /// The same for the usual meal times.
    private var unsavedTimes: [Meal: TimeOfDay?] = [:]
    /// The same for how much each of them eats.
    private var unsavedPortions: [UUID: Double?] = [:]
    /// The `resetCount` for which portions are being saved, or nil.
    private var savingPortions: Int?
    /// The `resetCount` for which times are being saved, or nil.
    private var savingTimes: Int?
    /// How the person wants to be called, typed with Create or Join. Kept until it is stored.
    private var unsavedName: String?
    /// The server's limit for names, in Unicode scalars.
    static let maxNameLength = 80
    /// The `resetCount` for which needs are being saved, or nil.
    private var savingNeeds: Int?

    init(service: any HouseholdService, store: PhoneStore? = nil, checkPause: Duration = .seconds(5)) {
        self.checkPause = checkPause
        self.service = service
        self.store = store
    }

    /// Shows the household as this phone last knew it, until `load()` has the current one.
    func restore(for user: UUID) {
        guard state == .loading, let known = store?.read(HouseholdInfo.self, from: Self.file), known.currentUserID == user else { return }
        state = .member(known)
    }

    var household: HouseholdInfo? {
        if case .member(let info) = state { return info }
        return nil
    }

    /// Everyone's allergies as they are stored; nil while the person's own are being saved. The checks of the
    /// recipes hang on these.
    var storedAllergies: [UUID: [String]]? {
        guard unsavedNeeds == nil, let household else { return nil }
        return Dictionary(household.members.map { ($0.userID, $0.needs.allergies) }) { first, _ in first }
    }

    /// Reads the household and, for the owner, the invite code. Run it when the person signs in, whenever the
    /// Household sheet opens or is pulled down (members join and codes expire while the app is open), and to
    /// retry after a failure. A failed refresh keeps what is on screen.
    func load() async { try? await read() }

    /// `load()` that says when the household couldn't be read.
    func read() async throws {
        let (generation, changes) = (resetCount, needsChanges)
        if household != nil { await saveName() }
        guard generation == resetCount else { throw CancellationError() }
        let number = order.next()
        do {
            let info = try await service.current()
            guard generation == resetCount else { throw CancellationError() }
            guard !order.isOld(number) else { return }
            guard changes == needsChanges else { return try await read() }
            order.show(number)
            if failure?.action == .load { failure = nil }
            guard let info else {
                state = .none
                invite = nil
                return
            }
            var shown = unsavedNeeds.map(info.with(myNeeds:)) ?? info
            for (meal, time) in unsavedTimes { shown.mealTimes[meal] = time }
            for (member, portion) in unsavedPortions { shown = shown.with(portion: portion, of: member) }
            state = .member(shown)
            if pendingInviteCode != nil { ignoredInvite = true }
            pendingInviteCode = nil
            guard info.isOwner else {
                invite = nil
                return
            }
            // Assigned only once it is known, so a refresh never flashes "Invite someone". If reading the
            // code fails, the old one stays and no error is shown; the owner can make a new one.
            // A code made while this was waiting is newer than the answer, so it stays.
            let known = invite
            do {
                let latest = try await service.activeInvite()
                if generation == resetCount, order.isShown(number), invite == known { invite = latest }
            } catch {}
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { throw error }
            // A later look did read it.
            guard !order.isOld(number) else { return }
            if household == nil {
                state = .failed(HouseholdFailure.message(for: error, action: .load))
            } else if failure == nil || failure?.action == .load {
                // That something wasn't saved matters more.
                fail(.load, error)
            }
            throw error
        }
    }

    /// Another answer said that this person is in no household any more. One look at a time, with a pause between
    /// two, as reading the household can get that answer too.
    func checkHousehold() async {
        guard !isChecking else { return }
        let generation = resetCount
        isChecking = true
        defer {
            if generation == resetCount { (isChecking, lastCheck) = (false, .now) }
        }
        if let lastCheck { try? await Task.sleep(until: lastCheck + checkPause, clock: .continuous) }
        if generation == resetCount { await load() }
    }

    func retry() async {
        state = .loading
        await load()
    }

    /// Back to the start when the person signs out. A code from an invite link is kept for the next sign-in.
    func reset() {
        resetCount += 1
        isWorking = false
        (isChecking, lastCheck) = (false, nil)
        state = .loading
        store?.erase(Self.file)
        unsavedNeeds = nil
        unsavedTimes = [:]
        unsavedPortions = [:]
        unsavedName = nil
        ignoredInvite = false
        invite = nil
        failure = nil
    }

    /// `yourName` is optional: it is how the person shows in the member list.
    func create(name: String, yourName: String = "") async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail(.create, String(localized: "Give your household a name.")) }
        guard fits(trimmed, .create), keep(yourName, .create) else { return }
        let generation = resetCount
        await perform(.create) {
            try await self.service.create(name: trimmed)
            await self.showNewHousehold(generation: generation)
        }
    }

    /// `text` is what the person typed or pasted: a code, with or without a dash, or an invite link.
    func join(code text: String, yourName: String = "") async {
        guard let code = InviteCode(text) else { return fail(.join, APIError.refused(.invalidInvite)) }
        guard keep(yourName, .join) else { return }
        let generation = resetCount
        await perform(.join) {
            try await self.service.join(code: code)
            await self.showNewHousehold(generation: generation)
        }
    }

    /// Changes the person's own name in the household.
    func setName(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, fits(trimmed, .name) else { return }
        let generation = resetCount
        await perform(.name) {
            try await self.service.setDisplayName(trimmed)
            guard generation == self.resetCount else { return }
            self.unsavedName = nil
            await self.load()
        }
    }

    /// Owners only: makes a fresh code, and the old one stays valid until it runs out.
    func createInvite() async {
        guard household?.isOwner == true else { return }
        let generation = resetCount
        await perform(.invite) {
            let latest = try await self.service.newInvite()
            if generation == self.resetCount { self.invite = latest }
        }
    }

    /// Shows the person's own diets and allergies at once and stores them. Quick taps are saved one after the
    /// other, the latest last. If saving fails, the screen goes back to what is stored and says so.
    func setNeeds(_ needs: MemberNeeds) async {
        guard let before = household, var stored = before.me?.needs else { return }
        let generation = resetCount
        unsavedNeeds = needs
        needsChanges += 1
        failure = nil
        state = .member(before.with(myNeeds: needs))
        // The save that is running picks this one up.
        guard savingNeeds != generation else { return }
        savingNeeds = generation
        defer { if savingNeeds == generation { savingNeeds = nil } }
        while let next = unsavedNeeds {
            do {
                try await service.setNeeds(next)
                guard generation == resetCount else { return }
                stored = next
                needsChanges += 1
                if unsavedNeeds == next { unsavedNeeds = nil }
            } catch {
                guard generation == resetCount else { return }
                unsavedNeeds = nil
                needsChanges += 1
                if let household { state = .member(household.with(myNeeds: stored)) }
                fail(.needs, error)
                AccessibilityNotification.Announcement(errorMessage ?? "").post()
                return
            }
        }
    }

    /// Changes when a meal is usually ready; nil takes the time away. Shows at once, and the latest is saved last, as in
    /// `setNeeds`. If saving fails, the screen goes back to what is stored.
    func setMealTime(_ time: TimeOfDay?, for meal: Meal) async {
        guard var info = household, info.mealTimes[meal] != time else { return }
        let generation = resetCount, before = info.mealTimes
        unsavedTimes[meal] = .some(time)
        needsChanges += 1
        failure = nil
        info.mealTimes[meal] = time
        state = .member(info)
        // The save that is running picks this one up.
        guard savingTimes != generation else { return }
        savingTimes = generation
        defer { if savingTimes == generation { savingTimes = nil } }
        var stored = before
        while !unsavedTimes.isEmpty {
            let next = unsavedTimes
            do {
                try await service.setMealTimes(next)
                guard generation == resetCount else { return }
                for (meal, time) in next { stored[meal] = time }
                needsChanges += 1
                unsavedTimes = unsavedTimes.filter { next[$0.key] != $0.value }
            } catch {
                guard generation == resetCount else { return }
                let lost = unsavedTimes.keys
                unsavedTimes = [:]
                needsChanges += 1
                if var info = household {
                    for meal in lost { info.mealTimes[meal] = stored[meal] }
                    state = .member(info)
                }
                fail(.mealTimes, error)
                AccessibilityNotification.Announcement(errorMessage ?? "").post()
                return
            }
        }
    }

    /// Changes how much someone eats of a dish. Shows at once, and the latest is saved last, as in `setNeeds`. If saving
    /// fails, the screen goes back to what is stored.
    func setPortion(_ portion: Double, of member: UUID) async {
        guard let before = household, before.members.contains(where: { $0.userID == member && $0.portion != portion }) else { return }
        let generation = resetCount
        unsavedPortions[member] = .some(portion)
        needsChanges += 1
        failure = nil
        state = .member(before.with(portion: portion, of: member))
        // The save that is running picks this one up.
        guard savingPortions != generation else { return }
        savingPortions = generation
        let (hasSaved, isGone) = await sendPortions(before, generation)
        // Only now that it doesn't count as saving any more: these wait for the network, and what is tapped meanwhile has to
        // be sent by itself.
        if isGone { await load() }
        if hasSaved, generation == resetCount { await onPortionsSaved() }
    }

    /// What isn't saved yet, until nothing else is. `isGone`: they left, and this phone didn't know yet.
    private func sendPortions(_ before: HouseholdInfo, _ generation: Int) async -> (hasSaved: Bool, isGone: Bool) {
        defer { if savingPortions == generation { savingPortions = nil } }
        var stored = before, hasSaved = false
        while let (member, next) = unsavedPortions.first {
            do {
                try await service.setPortion(next, of: member)
                guard generation == resetCount else { return (false, false) }
                stored = stored.with(portion: next, of: member)
                hasSaved = true
                needsChanges += 1
                if unsavedPortions[member] == .some(next) { unsavedPortions[member] = nil }
            } catch {
                guard generation == resetCount else { return (false, false) }
                let lost = unsavedPortions.keys
                unsavedPortions = [:]
                needsChanges += 1
                if var info = household {
                    for member in lost {
                        info = info.with(portion: stored.members.first { $0.userID == member }?.portion, of: member)
                    }
                    state = .member(info)
                }
                fail(.portion, error)
                AccessibilityNotification.Announcement(errorMessage ?? "").post()
                return (hasSaved, error.isRefusal)
            }
        }
        return (hasSaved, false)
    }

    /// Called when the app is opened from an invite link. People already in a household have nothing to join.
    func receive(url: URL) {
        guard let code = InviteLink.code(from: url) else { return }
        if household == nil { pendingInviteCode = code } else { ignoredInvite = true }
    }

    func saidInviteIsIgnored() { ignoredInvite = false }

    func clearError() { failure = nil }

    private func fail(_ action: HouseholdAction, _ message: String) { failure = Failure(action: action, message: message) }
    private func fail(_ action: HouseholdAction, _ error: Error) { fail(action, HouseholdFailure.message(for: error, action: action)) }

    private func fits(_ name: String, _ action: HouseholdAction) -> Bool {
        if name.unicodeScalars.count <= Self.maxNameLength { return true }
        fail(action, String(localized: "A name can have at most \(Self.maxNameLength) characters."))
        return false
    }

    /// For when the person is in a household. False when it is too long.
    private func keep(_ yourName: String, _ action: HouseholdAction) -> Bool {
        let trimmed = yourName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fits(trimmed, action) else { return false }
        unsavedName = trimmed.isEmpty ? nil : trimmed
        return true
    }

    /// After creating or joining. If the person signed out meanwhile, there is nobody to show it to.
    private func showNewHousehold(generation: Int) async {
        guard generation == resetCount else { return }
        pendingInviteCode = nil
        await saveName()
        guard generation == resetCount else { return }
        await load()
    }

    /// A name that fails to save is not worth failing a household that was just made or joined: it is saved with
    /// the next load.
    private func saveName() async {
        guard let name = unsavedName else { return }
        let generation = resetCount
        do {
            try await service.setDisplayName(name)
        } catch {
            guard error.isRefusal else { return }
        }
        if generation == resetCount, unsavedName == name { unsavedName = nil }
    }

    private func perform(_ action: HouseholdAction, _ work: () async throws -> Void) async {
        guard !isWorking else { return }
        let generation = resetCount
        isWorking = true
        failure = nil
        // Not for the next person, who may be working on something of their own.
        defer { if generation == resetCount { isWorking = false } }
        do {
            try await work()
        } catch {
            // Signed out while waiting: the next person must not see this one's error.
            guard !Self.isCancellation(error), generation == resetCount else { return }
            fail(action, error)
            if error.isRefusal(.alreadyInHousehold) {
                // The screen was out of date, or the answer to an earlier try got lost: show the household they are in.
                await showNewHousehold(generation: generation)
                if household != nil { failure = nil }
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
