import SwiftUI

/// A member's diets and allergies ([Household sheet](../../../docs/design/navigation.md#household-sheet)).
/// Everyone sees them; only the member themselves can change them.
struct MemberNeedsView: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    let memberID: UUID

    @State private var isAddingOther = false
    @State private var other = ""
    @State private var didNotFit = false

    private var member: HouseholdMember? { household.household?.members.first { $0.userID == memberID } }
    private var isMe: Bool { household.household?.currentUserID == memberID }

    var body: some View {
        ScrollView {
            if let member {
                VStack(alignment: .leading, spacing: 22) {
                    header(member)
                    if let message = household.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(Color.beet)
                    }
                    PortionSection(member: member, isMe: isMe)
                    if isMe {
                        editor(member.needs)
                    } else {
                        summary(member)
                    }
                    footnote
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.paper)
        .navigationTitle(member.map(name) ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Other allergy", isPresented: $isAddingOther) {
            TextField("Kiwi, for example", text: $other)
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                // Alerts follow each other only once the first is gone.
                change { needs in if !needs.addAllergy(other) { Task { didNotFit = true } } }
            }
        } message: {
            Text("Merinde can't fully check for these, so each recipe will ask you to check it yourself.")
        }
        .alert("Nothing was added", isPresented: $didNotFit) {
            Button("Change it") { Task { isAddingOther = true } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("That's too long. Use a few words for each allergy, with commas between them.")
        }
    }

    private func name(_ member: HouseholdMember) -> String {
        if let name = member.displayName, !name.isEmpty { return name }
        return isMe ? String(localized: "You") : String(localized: "Member")
    }

    private func header(_ member: HouseholdMember) -> some View {
        HStack(spacing: 14) {
            InitialsCircle(initials: member.initials, size: 56, foreground: .white, background: .accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Diets and allergies")
                    .font(.title2.bold())
                    .fontDesign(.serif)
                    .foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    if isMe {
                        Text("Every recipe and plan you eat respects these.")
                    } else {
                        Text("Every recipe and plan \(name(member)) eats respects these.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
            }
        }
    }

    @ViewBuilder
    private func editor(_ needs: MemberNeeds) -> some View {
        section("Diet") {
            ForEach(Diet.allCases) { diet in
                NeedChip(title: diet.title, isOn: needs.has(diet)) { change { $0.toggle(diet) } }
            }
            ForEach(needs.otherDiets, id: \.self) { diet in
                NeedChip(title: diet, isOn: true) { change { $0.diets.removeAll { $0 == diet } } }
            }
        }
        if Diet.allCases.contains(where: { $0.isGuidance && needs.has($0) }) {
            Text("Low salt, low saturated fat and low glycemic index are guidance for the AI. Merinde doesn't measure them. If a doctor gave you a diet, follow that one.")
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
        }
        section("Allergies and intolerances") {
            ForEach(AllergyChip.allCases) { chip in
                NeedChip(title: chip.title, isOn: needs.has(chip), isAllergy: true) { change { $0.toggle(chip) } }
            }
            ForEach(needs.otherAllergies, id: \.self) { allergy in
                NeedChip(title: title(allergy), isOn: true, isAllergy: true) { change { $0.allergies.removeAll { $0 == allergy } } }
            }
            Button {
                other = ""
                isAddingOther = true
            } label: {
                Label("Other", systemImage: "plus").modifier(ChipShape(foreground: .accentColor, background: .card))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Adds an allergy that isn't listed")
        }
        if !connectivity.isOnline {
            Text("Needs internet").font(.footnote).foregroundStyle(Color.inkSecondary)
        }
    }

    @ViewBuilder
    private func summary(_ member: HouseholdMember) -> some View {
        let needs = member.needs
        if needs.isEmpty {
            Text("No diets or allergies").foregroundStyle(Color.inkSecondary)
        }
        if !needs.diets.isEmpty {
            section("Diet") {
                ForEach(needs.diets, id: \.self) { diet in
                    Text(Diet(rawValue: diet)?.title ?? diet).modifier(ChipShape(foreground: .white, background: .accentColor))
                }
            }
        }
        if !needs.allergies.isEmpty {
            section("Allergies and intolerances") {
                ForEach(AllergyChip.allCases.filter(needs.has).map(\.title) + needs.otherAllergies.map(title), id: \.self) { allergy in
                    Label(allergy, systemImage: "exclamationmark.triangle")
                        .modifier(ChipShape(foreground: Color(uiColor: .systemBackground), background: .beet))
                }
            }
        }
        Text("Only \(name(member)) can change this, on their own phone.")
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
    }

    private var footnote: some View {
        Label {
            Text("Merinde checks recipes and plans against allergies itself, not only by asking the AI. For serious allergies, still read the labels.")
        } icon: {
            Image(systemName: "checkmark.shield")
        }
        .font(.footnote)
        .foregroundStyle(Color.inkSecondary)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            FlowLayout { chips() }
                .disabled(!connectivity.isOnline)
        }
    }

    private func title(_ allergy: String) -> String {
        guard let name = Allergen(rawValue: allergy)?.name else { return allergy }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Saved at once: there is no Save button to forget.
    private func change(_ edit: (inout MemberNeeds) -> Void) {
        guard var needs = member?.needs, isMe else { return }
        edit(&needs)
        guard needs != member?.needs else { return }
        Task { [needs] in await household.setNeeds(needs) }
    }
}

private struct NeedChip: View {
    let title: String
    let isOn: Bool
    var isAllergy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isOn {
                    Label(title, systemImage: isAllergy ? "exclamationmark.triangle" : "checkmark")
                } else {
                    Text(title)
                }
            }
            .modifier(ChipShape(foreground: foreground, background: background))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var foreground: Color {
        // Beet is light in dark mode, where white on it can't be read.
        isOn ? (isAllergy ? Color(uiColor: .systemBackground) : .white) : .ink
    }

    private var background: Color { isOn ? (isAllergy ? .beet : .accentColor) : .card }
}

private struct ChipShape: ViewModifier {
    let foreground: Color
    let background: Color

    func body(content: Content) -> some View {
        content
            .labelStyle(TightLabelStyle())
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if background == .card {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.hairline)
                }
            }
            .contentShape(Rectangle())
    }
}

private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.imageScale(.small).accessibilityHidden(true)
            configuration.title
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack { MemberNeedsView(memberID: PreviewHouseholdService.me) }
        .previewEnvironment()
}
#endif
