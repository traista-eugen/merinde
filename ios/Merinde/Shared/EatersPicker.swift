import SwiftUI

/// Who's eating: everyone's initials, each one to tap on or off.
struct EatersPicker: View {
    @Environment(HouseholdModel.self) private var household

    /// Those who aren't. Someone who joins meanwhile is eating.
    @Binding var away: Set<UUID>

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
            let isEating = !away.contains(member.userID)
            Button { away.formSymmetricDifference([member.userID]) } label: {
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
}

extension HouseholdInfo {
    /// Someone has to be eating. With one member there is nothing to pick, and they eat.
    func isEmpty(without away: Set<UUID>) -> Bool { members.count > 1 && members.allSatisfy { away.contains($0.userID) } }

    /// "You", or the name.
    func shownName(of member: HouseholdMember) -> String {
        member.userID == currentUserID ? String(localized: "You") : member.displayName ?? String(localized: "Member")
    }
}
