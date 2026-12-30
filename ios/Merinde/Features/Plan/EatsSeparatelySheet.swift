import SwiftUI

/// Who gets something else when a plan is made, and at which meals
/// ([Separate food](../../../../docs/design/pantry-plan-list.md#separate-food)).
struct EatsSeparatelySheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Those who aren't eating this time.
    let away: Set<UUID>

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(
                    title: String(localized: "Eats separately"),
                    subtitle: String(localized: "Who gets something else when you make a plan. The others eat the same.")) { dismiss() }
                ForEach(household.household?.members ?? []) { card($0) }
                VStack(alignment: .leading, spacing: 8) {
                    Text("The AI is asked to use the same ingredients and work for all dishes of a meal where it can.")
                    Text("This is remembered on this phone. A meal that is in the plan already keeps who eats what.")
                }
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(16)
                .background(Color.paper)
        }
        .presentationDetents([.large])
    }

    private func card(_ member: HouseholdMember) -> some View {
        let person = member.userID, group = plan.separate.group(of: person)
        let name = household.household?.shownName(of: member) ?? ""
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    InitialsCircle(initials: member.initials, size: 36, foreground: .white, background: .accentColor).accessibilityHidden(true)
                }
                Toggle(isOn: Binding { group != nil } set: { $0 ? plan.separate.add(person) : plan.separate.remove(person) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name).font(.body.weight(.semibold)).foregroundStyle(Color.ink)
                        Text(verbatim: status(person, group)).font(.subheadline).foregroundStyle(Color.inkSecondary)
                        NeedsLines(needs: member.needs)
                    }
                }
                .tint(Color.accentColor)
            }
            if let group {
                let others = plan.separate.groups.compactMap(\.owner).filter { $0 != person }
                VStack(alignment: .leading, spacing: 14) {
                    if !others.isEmpty { choice(person, group, others: others) }
                    if group.owner == person {
                        meals(person, group)
                        wish(person, group)
                    }
                }
                // VoiceOver says whose meals and wish these are.
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: name))
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func status(_ person: UUID, _ group: EatsSeparately.Group?) -> String {
        if away.contains(person) { return String(localized: "Not eating this time") }
        guard let group, !group.meals.isEmpty else { return String(localized: "The shared dish") }
        return String(localized: "Separately: \(PlanText.meals(group.meals))")
    }

    /// A dish of their own, or the same as someone who eats separately.
    private func choice(_ person: UUID, _ group: EatsSeparately.Group, others: [UUID]) -> some View {
        FlowLayout {
            if group.owner == person || plan.separate.firstRoom(for: person) != nil {
                chip(Text("Another dish"), isOn: group.owner == person) { plan.separate.giveOwn(person) }
            }
            ForEach(others, id: \.self) { other in
                chip(Text("The same as \(PlanText.names([other], in: household.household))"), isOn: group.owner == other) {
                    plan.separate.join(person, other)
                }
            }
        }
    }

    private func meals(_ person: UUID, _ group: EatsSeparately.Group) -> some View {
        let isFull = Meal.planned.contains { !plan.separate.hasRoom(for: person, at: $0) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("At which meals").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
            FlowLayout {
                ForEach(Meal.planned, id: \.self) { meal in
                    let hasRoom = plan.separate.hasRoom(for: person, at: meal)
                    chip(Text(meal.title), isOn: group.meals.contains(meal)) { plan.separate.toggle(meal, for: person) }
                        .disabled(!hasRoom)
                        .opacity(hasRoom ? 1 : 0.4)
                }
            }
            if group.meals.isEmpty {
                Text("Pick a meal. Until then it's the shared dish.").font(.footnote).foregroundStyle(Color.beet)
            } else if isFull {
                Text("At most \(MealTable.maxOwn) separate dishes fit in a meal.").font(.footnote).foregroundStyle(Color.inkSecondary)
            }
        }
    }

    private func chip(_ text: Text, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { text.modifier(FilledChip(isOn: isOn)) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func wish(_ person: UUID, _ group: EatsSeparately.Group) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What they'd like").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).accessibilityHidden(true)
            WishField(wish: group.wish) { wish in
                plan.separate.setWish(wish, for: person)
                return plan.separate.group(of: person)?.wish ?? ""
            }
            Text(group.wish.unicodeScalars.count >= EatsSeparately.maxWish
                ? "It can't be longer than this." : "The AI keeps to their diet and allergies.")
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
        }
    }
}

/// Shows what is stored: bound to the model, it keeps what goes over the limit on screen.
private struct WishField: View {
    @State private var text: String
    /// Stores it, and says what became of it.
    private let store: (String) -> String

    init(wish: String, store: @escaping (String) -> String) {
        _text = State(initialValue: wish)
        self.store = store
    }

    var body: some View {
        TextField("For example: no meat", text: $text, axis: .vertical)
            .lineLimit(1...4)
            .padding(12)
            .background(Color.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel("What they'd like")
            .onChange(of: text) { _ = store(text) }
            .task(id: text) {
                // Once typing pauses. Cut at every key, the field misses some of the cuts and keeps more than is stored.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let stored = store(text)
                if stored != text { text = stored }
            }
    }
}
