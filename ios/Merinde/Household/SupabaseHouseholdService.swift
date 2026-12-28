import Foundation
import Supabase

/// Households through the backend. Reads go straight to the tables, where Row Level Security shows each
/// person only their own household. Creating, joining and inviting go through the database functions
/// `create_household`, `join_household` and `create_invite`, the only way to change who belongs where.
struct SupabaseHouseholdService: HouseholdService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func current() async throws -> HouseholdInfo? {
        try await mapped {
            let userID = try await client.auth.session.user.id
            let members: [MemberRow] = try await client.from("member")
                .select("household_id, user_id, role, display_name, diets, allergies")
                .order("joined_at", ascending: true)
                .execute().value
            guard let householdID = members.first?.householdID else { return nil }
            let households: [HouseholdRow] = try await client.from("household")
                .select("id, name")
                .eq("id", value: householdID)
                .execute().value
            guard let household = households.first else { return nil }
            return HouseholdInfo(
                id: household.id,
                name: household.name,
                members: members.map(\.member),
                currentUserID: userID
            )
        }
    }

    func create(name: String) async throws {
        try await mapped { () -> Void in
            _ = try await client.rpc("create_household", params: ["name": name]).execute()
        }
    }

    func join(code: InviteCode) async throws {
        try await mapped { () -> Void in
            _ = try await client.rpc("join_household", params: ["code": code.rawValue]).execute()
        }
    }

    func setDisplayName(_ name: String) async throws {
        try await mapped { () -> Void in
            let userID = try await client.auth.session.user.id
            _ = try await client.from("member")
                .update(["display_name": name])
                .eq("user_id", value: userID)
                .execute()
        }
    }

    func setNeeds(_ needs: MemberNeeds) async throws {
        let stored: [NeedsRow] = try await mapped {
            let userID = try await client.auth.session.user.id
            return try await client.from("member")
                .update(NeedsRow(diets: needs.diets, allergies: needs.allergies))
                .eq("user_id", value: userID)
                .select("diets, allergies")
                .execute().value
        }
        // Changing no row isn't an error to the database, but an allergy that isn't stored is one to us.
        guard stored.first == NeedsRow(diets: needs.diets, allergies: needs.allergies) else { throw HouseholdError.notAllowed }
    }

    func newInvite() async throws -> InviteInfo {
        let row: InviteRow = try await mapped {
            try await client.rpc("create_invite").execute().value
        }
        guard let invite = row.info else { throw HouseholdError.notAllowed }
        return invite
    }

    func activeInvite() async throws -> InviteInfo? {
        try await mapped {
            let rows: [InviteRow] = try await client.from("invite")
                .select("code, expires_at, uses, max_uses")
                .order("created_at", ascending: false)
                .limit(10)
                .execute().value
            return rows.compactMap(\.info).first { $0.isUsable() }
        }
    }

    /// Turns the database's refusals into `HouseholdError`; anything else passes through.
    private func mapped<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as PostgrestError {
            if let refusal = HouseholdError(sqlState: error.code) { throw refusal }
            throw error
        }
    }
}

private struct HouseholdRow: Decodable {
    let id: UUID
    let name: String
}

private struct NeedsRow: Codable, Equatable {
    let diets: [String]
    let allergies: [String]
}

private struct MemberRow: Decodable {
    let householdID: UUID
    let userID: UUID
    let role: String
    let displayName: String?
    let diets: [String]
    let allergies: [String]

    enum CodingKeys: String, CodingKey {
        case householdID = "household_id"
        case userID = "user_id"
        case role, diets, allergies
        case displayName = "display_name"
    }

    var member: HouseholdMember {
        HouseholdMember(
            userID: userID,
            displayName: displayName,
            role: HouseholdMember.Role(rawValue: role) ?? .member,
            needs: MemberNeeds(diets: diets, allergies: allergies)
        )
    }
}

private struct InviteRow: Decodable {
    let code: String
    let expiresAt: Date
    let uses: Int
    let maxUses: Int

    enum CodingKeys: String, CodingKey {
        case code
        case expiresAt = "expires_at"
        case uses
        case maxUses = "max_uses"
    }

    var info: InviteInfo? {
        InviteCode(code).map { InviteInfo(code: $0, expiresAt: expiresAt, uses: uses, maxUses: maxUses) }
    }
}
