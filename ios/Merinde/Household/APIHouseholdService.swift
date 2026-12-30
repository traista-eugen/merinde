import Foundation

/// Households on our server ([addresses](../../../docs/api.md#household)).
struct APIHouseholdService: HouseholdService {
    let client: APIClient

    func current() async throws -> HouseholdInfo? {
        guard let user = client.session.userID else { throw APIError.signedOut }
        do {
            let row: HouseholdRow = try await client.call(.get, "v1/household")
            return row.info(for: user)
        } catch APIError.noHousehold {
            return nil
        }
    }

    func create(name: String) async throws {
        let _: HouseholdRow = try await client.call(.post, "v1/household", body: ["name": name])
    }

    func join(code: InviteCode) async throws {
        let _: HouseholdRow = try await client.call(.post, "v1/household/join", body: ["code": code.rawValue])
    }

    func setDisplayName(_ name: String) async throws {
        let _: HouseholdRow.Member = try await client.call(.patch, "v1/household/me", body: ["display_name": name])
    }

    func setNeeds(_ needs: MemberNeeds) async throws {
        let stored: HouseholdRow.Member = try await client.call(
            .patch, "v1/household/me", body: ["diets": needs.diets, "allergies": needs.allergies])
        // An allergy that isn't stored as it shows is an error to us.
        guard stored.needs == needs else { throw APIError.unreadable }
    }

    func setPortion(_ portion: Double?, of member: UUID) async throws {
        let stored: HouseholdRow.Member = try await client.call(.patch, "v1/household/members/\(member)", body: ["portion": portion])
        guard stored.portion == portion else { throw APIError.unreadable }
    }

    func setMealTimes(_ times: [Meal: TimeOfDay?]) async throws {
        let _: HouseholdRow = try await client.call(.patch, "v1/household", body: ["meal_times": times])
    }

    func newInvite() async throws -> InviteInfo {
        let row: InviteRow = try await client.call(.post, "v1/household/invites")
        guard let invite = row.info else { throw APIError.unreadable }
        return invite
    }

    func activeInvite() async throws -> InviteInfo? {
        struct Reply: Decodable { let invites: [InviteRow] }
        let reply: Reply = try await client.call(.get, "v1/household/invites")
        return reply.invites.compactMap(\.info).first { $0.isUsable() }
    }
}

struct HouseholdRow: Decodable {
    struct Member: Decodable {
        let user_id: UUID
        let display_name: String?
        let role: String
        let diets: [String]
        let allergies: [String]
        let portion: Double?

        var needs: MemberNeeds { MemberNeeds(diets: diets, allergies: allergies) }

        var member: HouseholdMember {
            HouseholdMember(userID: user_id, displayName: display_name, role: HouseholdMember.Role(rawValue: role) ?? .member, needs: needs, portion: portion)
        }
    }

    let id: UUID
    let name: String
    let members: [Member]
    let meal_times: [Meal: TimeOfDay]

    func info(for user: UUID) -> HouseholdInfo {
        HouseholdInfo(id: id, name: name, members: members.map(\.member), currentUserID: user, mealTimes: meal_times)
    }
}

private struct InviteRow: Decodable {
    let code: String
    let expires_at: Date
    let uses: Int
    let max_uses: Int

    var info: InviteInfo? {
        InviteCode(code).map { InviteInfo(code: $0, expiresAt: expires_at, uses: uses, maxUses: max_uses) }
    }
}
