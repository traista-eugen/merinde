import SwiftUI

/// How much someone eats of a dish, on top of their page ([Portion](../../../docs/design/navigation.md#household-sheet)).
/// Anyone sets anyone's.
struct PortionSection: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(Connectivity.self) private var connectivity
    let member: HouseholdMember
    let isMe: Bool

    private var portion: Double { member.portion ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isMe ? "How much you eat" : "How much they eat").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12) {
                PortionStepper(size: portion) { set($0) }
                FlowLayout {
                    ForEach(Portions.named, id: \.size) { named in
                        Button { set(named.size) } label: {
                            Text(verbatim: "\(named.title) \(Amount.number(named.size))").modifier(FilledChip(isOn: named.size == portion))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(named.size == portion ? .isSelected : [])
                    }
                }
            }
            .disabled(!connectivity.isOnline)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(isMe ? "It decides how much to cook. Anyone in your household can change it."
                    : "Anyone here can change this. It decides how much to cook.")
                // Only to themselves: to anyone else it would say that they have a goal.
                if isMe, calories.goal != nil { Text("Your calorie goal comes first. This counts for dishes without calories.") }
                if !connectivity.isOnline { Text("Needs internet") }
            }
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
        }
    }

    private func set(_ size: Double) { Task { await household.setPortion(size, of: member.userID) } }
}

extension Portions {
    /// The ones to tap.
    static var named: [(title: String, size: Double)] {
        [(String(localized: "Small"), 0.75), (String(localized: "Normal"), 1), (String(localized: "Large"), 1.5)]
    }
}

/// "1¼ servings", in quarters.
struct PortionStepper: View {
    let size: Double
    let onChange: (Double) -> Void

    var body: some View {
        Stepper(value: Binding { size } set: { onChange($0) }, in: Portions.range, step: Portions.step) {
            Text(verbatim: PortionText.servings(size)).font(.title3.bold()).fontDesign(.serif).monospacedDigit().foregroundStyle(Color.ink)
        }
        // Else its signs take the grey of the text around it, and it looks as if it was off.
        .foregroundStyle(Color.ink)
        .accessibilityValue(Text(verbatim: PortionText.servings(size)))
    }
}
