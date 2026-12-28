import Foundation

/// What the app needs from the backend for households. `SupabaseHouseholdService` is the real one;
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
    /// Owners only. Makes a fresh code, valid for 48 hours and for 5 people.
    func newInvite() async throws -> InviteInfo
    /// The newest code that still works, if there is one. The database lets every member read invites;
    /// the app only asks for it, and shows it, for owners.
    func activeInvite() async throws -> InviteInfo?
}

/// The ways the backend refuses a household request. They come from the SQLSTATEs that the
/// `create_household`, `create_invite` and `join_household` functions raise (see docs/architecture.md).
enum HouseholdError: Error, Equatable {
    /// 23505: the person already belongs to a household.
    case alreadyInHousehold
    /// P0002: the code doesn't exist, is used up or has expired.
    case invalidInvite
    /// 42501: not signed in, or not the owner.
    case notAllowed

    init?(sqlState: String?) {
        switch sqlState {
        case "23505": self = .alreadyInHousehold
        case "P0002": self = .invalidInvite
        case "42501": self = .notAllowed
        default: return nil
        }
    }
}
