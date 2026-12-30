import Foundation

/// What the app needs from the server for households. `APIHouseholdService` is the real one;
/// tests use a fake.
protocol HouseholdService: Sendable {
    /// The signed-in user's household and its members, or nil when they have none yet.
    func current() async throws -> HouseholdInfo?
    /// Creates a household; the caller becomes its owner.
    func create(name: String) async throws
    func join(code: InviteCode) async throws
    /// The caller's own name in their household (members can edit only their own).
    func setDisplayName(_ name: String) async throws
    /// The caller's own diets and allergies. Throws unless they were really stored.
    func setNeeds(_ needs: MemberNeeds) async throws
    /// Anyone sets anyone's. Refused with `gone` when they left.
    func setPortion(_ portion: Double?, of member: UUID) async throws
    /// Anyone's to change. Only the named meals change; nil takes a time away.
    func setMealTimes(_ times: [Meal: TimeOfDay?]) async throws
    /// Owners only. Makes a fresh code, valid for 48 hours and for 5 people.
    func newInvite() async throws -> InviteInfo
    /// The newest code that still works, if there is one. The server lets every member read them;
    /// the app only asks for it, and shows it, for owners.
    func activeInvite() async throws -> InviteInfo?
}
