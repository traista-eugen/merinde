import Foundation

struct HouseholdMember: Equatable, Codable, Sendable, Identifiable {
    enum Role: String, Codable, Equatable, Sendable {
        case owner, member
    }

    let userID: UUID
    /// From Sign in with Apple, if the person shared a name; they can change it later.
    let displayName: String?
    let role: Role
    var needs = MemberNeeds()
    /// Servings they eat of a dish, set by anyone in the household. Nil counts as 1.
    var portion: Double?

    var id: UUID { userID }

    /// One or two letters for the member's face: the first letters of the first two words of the name, or "?".
    var initials: String {
        let words = (displayName ?? "").split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "?" : letters
    }
}

/// The signed-in user's household, with everyone in it.
struct HouseholdInfo: Equatable, Encodable, Sendable {
    let id: UUID
    let name: String
    let members: [HouseholdMember]
    let currentUserID: UUID
    /// When each meal is usually ready. A meal without a time isn't in it.
    var mealTimes: [Meal: TimeOfDay] = [:]

    var me: HouseholdMember? { members.first { $0.userID == currentUserID } }
    var isOwner: Bool { me?.role == .owner }
    var memberIDs: Set<UUID> { Set(members.map(\.userID)) }

    func with(myNeeds needs: MemberNeeds) -> HouseholdInfo {
        var members = members
        for index in members.indices where members[index].userID == currentUserID { members[index].needs = needs }
        return HouseholdInfo(id: id, name: name, members: members, currentUserID: currentUserID, mealTimes: mealTimes)
    }

    func with(portion: Double?, of member: UUID) -> HouseholdInfo {
        var members = members
        for index in members.indices where members[index].userID == member { members[index].portion = portion }
        return HouseholdInfo(id: id, name: name, members: members, currentUserID: currentUserID, mealTimes: mealTimes)
    }
}

extension HouseholdInfo: Decodable {
    /// The phone may have kept one from before there were meal times.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id), name: try values.decode(String.self, forKey: .name),
            members: try values.decode([HouseholdMember].self, forKey: .members),
            currentUserID: try values.decode(UUID.self, forKey: .currentUserID),
            mealTimes: try values.decodeIfPresent([Meal: TimeOfDay].self, forKey: .mealTimes) ?? [:])
    }
}

/// An invite code the owner can share. A code works for a short time and for a few people.
struct InviteInfo: Equatable, Sendable {
    let code: InviteCode
    let expiresAt: Date
    let uses: Int
    let maxUses: Int

    func isUsable(at date: Date = Date()) -> Bool {
        expiresAt > date && uses < maxUses
    }
}
