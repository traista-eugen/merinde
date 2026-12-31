import Foundation
@testable import Merinde

/// Scripted stand-in for the backend. Tests set it up, run the model, then read `calls`.
final class FakeHouseholdService: HouseholdService, @unchecked Sendable {
    var household: HouseholdInfo?
    var invite: InviteInfo?
    var newInviteResult: InviteInfo?
    /// Thrown by every call that is not `current` or `activeInvite`.
    var error: Error?
    var currentError: Error?
    var setNameError: Error?
    var activeInviteError: Error?
    /// Runs while `current`, `activeInvite`, `newInvite` or `join` is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async -> Void)?
    private(set) var calls: [String] = []

    func current() async throws -> HouseholdInfo? {
        calls.append("current")
        let answer = household
        await whileWaiting?()
        if let currentError { throw currentError }
        return answer
    }

    func create(name: String) async throws {
        calls.append("create \(name)")
        if let error { throw error }
        household = HouseholdInfo(
            id: UUID(), name: name,
            members: [HouseholdMember(userID: Self.me, displayName: "Ana Popescu", role: .owner)],
            currentUserID: Self.me)
    }

    func join(code: InviteCode) async throws {
        calls.append("join \(code.rawValue)")
        await whileWaiting?()
        if let error { throw error }
        household = HouseholdInfo(
            id: UUID(), name: "Popescu",
            members: [
                HouseholdMember(userID: UUID(), displayName: "Ana Popescu", role: .owner),
                HouseholdMember(userID: Self.me, displayName: nil, role: .member),
            ],
            currentUserID: Self.me)
    }

    func setDisplayName(_ name: String) async throws {
        calls.append("setDisplayName \(name)")
        if let setNameError { throw setNameError }
    }

    var needsErrors: [Error?] = []
    private(set) var savedNeeds: [MemberNeeds] = []

    /// Fails with the next of `needsErrors`, if there is one.
    func setNeeds(_ needs: MemberNeeds) async throws {
        calls.append("setNeeds")
        await whileWaiting?()
        if !needsErrors.isEmpty, let error = needsErrors.removeFirst() { throw error }
        savedNeeds.append(needs)
        household = household?.with(myNeeds: needs)
    }

    var timesError: Error?
    private(set) var savedTimes: [[Meal: TimeOfDay?]] = []

    func setMealTimes(_ times: [Meal: TimeOfDay?]) async throws {
        savedTimes.append(times)
        await whileWaiting?()
        if let timesError { throw timesError }
        for (meal, time) in times { household?.mealTimes[meal] = time }
    }

    var portionError: Error?
    private(set) var savedPortions: [(member: UUID, portion: Double?)] = []

    func setPortion(_ portion: Double?, of member: UUID) async throws {
        savedPortions.append((member, portion))
        await whileWaiting?()
        if let portionError { throw portionError }
        household = household?.with(portion: portion, of: member)
    }

    func newInvite() async throws -> InviteInfo {
        calls.append("newInvite")
        await whileWaiting?()
        if let error { throw error }
        return newInviteResult ?? InviteInfo(code: InviteCode("ABCDEFGH")!, expiresAt: .distantFuture, uses: 0, maxUses: 5)
    }

    func activeInvite() async throws -> InviteInfo? {
        calls.append("activeInvite")
        await whileWaiting?()
        if let activeInviteError { throw activeInviteError }
        return invite
    }

    static let me = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
}
