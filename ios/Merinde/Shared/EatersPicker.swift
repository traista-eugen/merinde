import SwiftUI

/// Who's eating: everyone's initials, each one to tap on or off.
struct EatersPicker: View {
    @Environment(HouseholdModel.self) private var household

    /// Nil for everyone.
    @Binding var eaters: Set<UUID>?

    private var members: [HouseholdMember] { household.household?.members ?? [] }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text("Who's eating")
                Spacer(minLength: 12)
                HStack(spacing: 0) { toggles }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Who's eating")
                FlowLayout { toggles }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var toggles: some View {
        ForEach(members) { member in
            let isEating = eaters?.contains(member.userID) ?? true
            Button { toggle(member) } label: {
                InitialsCircle(
                    initials: member.initials, size: 34,
                    foreground: isEating ? .white : .inkSecondary, background: isEating ? .accentColor : .fill)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(household.household?.shownName(of: member) ?? "")
            .accessibilityValue(isEating ? Text("Eating") : Text("Not eating"))
            .accessibilityAddTraits(isEating ? .isSelected : [])
        }
    }

    private func toggle(_ member: HouseholdMember) {
        let everyone = Set(members.map(\.userID))
        var eating = eaters ?? everyone
        if eating.remove(member.userID) == nil { eating.insert(member.userID) }
        // "Everyone" stays nil, so someone who joins meanwhile is included too.
        eaters = eating == everyone ? nil : eating
    }
}

extension HouseholdInfo {
    /// "You", or the name.
    func shownName(of member: HouseholdMember) -> String {
        member.userID == currentUserID ? String(localized: "You") : member.displayName ?? String(localized: "Member")
    }
}
