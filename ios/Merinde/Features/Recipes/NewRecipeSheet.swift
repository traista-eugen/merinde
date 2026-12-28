import SwiftUI

/// Asks what to cook ([New recipe](../../../../docs/design/recipes.md#new-recipe-sheet-medium--large)).
/// Also reopens a request that failed, to change it.
struct NewRecipeSheet: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    @State private var request: RecipeRequest
    @State private var dictation = Dictation()
    @FocusState private var isFieldFocused: Bool
    private let onWrite: (RecipeRequest) -> Void

    init(request: RecipeRequest = RecipeRequest(text: ""), onWrite: @escaping (RecipeRequest) -> Void) {
        _request = State(initialValue: request)
        self.onWrite = onWrite
    }

    private var members: [HouseholdMember] { household.household?.members ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field
                    FlowLayout {
                        ForEach(Self.suggestions, id: \.self) { suggestion in
                            Button(suggestion) { add(suggestion) }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(Color.ink)
                        }
                    }
                    options
                    footer
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .safeAreaInset(edge: .bottom) { action }
            .navigationTitle("New recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { isFieldFocused = true }
        .task { await recipes.loadPantrySummary() }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("What do you feel like?", text: $request.text, axis: .vertical)
                .font(.title2.weight(.semibold))
                .fontDesign(.serif)
                .lineLimit(3...8)
                .focused($isFieldFocused)
                .disabled(dictation.isOn)
                .padding(16)
                // Room for the microphone.
                .padding(.bottom, 44)
                .overlay(alignment: .bottomTrailing) {
                    MicButton(dictation: dictation, text: $request.text, size: 44) { isFieldFocused = false }
                        .padding(12)
                }
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if dictation.isOn || dictation.failure != nil {
                DictationStatus(dictation: dictation).frame(maxWidth: .infinity)
            }
            if request.isTooLong {
                Label("That's too long. Keep it under \(RecipeRequest.maxLength) characters.", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
        }
    }

    private var options: some View {
        VStack(spacing: 0) {
            Toggle("Use what's in the pantry", isOn: $request.usePantry)
                .tint(Color.accentColor)
                .padding(.vertical, 10)
            if members.count > 1 {
                Divider().overlay(Color.hairline)
                eaters
            }
            Divider().overlay(Color.hairline)
            Stepper(value: $request.servings, in: RecipeRequest.servingsRange) {
                LabeledContent("Servings") {
                    Text(request.servings, format: .number).monospacedDigit().foregroundStyle(Color.ink)
                }
            }
            .padding(.vertical, 10)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var eaters: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text("Who's eating")
                Spacer(minLength: 12)
                eaterButtons
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Who's eating")
                FlowLayout { eaterToggles }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
    }

    private var eaterButtons: some View {
        HStack(spacing: 0) { eaterToggles }
    }

    private var eaterToggles: some View {
        ForEach(members) { member in
            let isEating = isEating(member)
            Button { toggle(member) } label: {
                InitialsCircle(
                    initials: member.initials, size: 34,
                    foreground: isEating ? .white : .inkSecondary, background: isEating ? .accentColor : .fill)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name(of: member))
            .accessibilityValue(isEating ? Text("Eating") : Text("Not eating"))
            .accessibilityAddTraits(isEating ? .isSelected : [])
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if request.usePantry, let soon = recipes.pantry?.expiringSoon, !soon.isEmpty {
                Label {
                    Text("\(soon.count) items expire in the next 2 days")
                } icon: {
                    Image(systemName: "clock").foregroundStyle(Color.saffron)
                }
            }
            if request.eaters?.isEmpty == true {
                Label("Pick at least one person.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.beet)
            } else {
                Text("Diets and allergies of everyone eating are respected.")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.inkSecondary)
        .padding(.horizontal, 16)
    }

    private var action: some View {
        VStack(spacing: 6) {
            Button {
                dismiss()
                onWrite(request)
            } label: {
                Text("Write recipe").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!request.canSubmit || dictation.isOn || !connectivity.isOnline)
            if !connectivity.isOnline {
                Text("Needs internet")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
            }
        }
        .padding(16)
        .background(Color.paper)
    }

    /// They go into the field, so the cook can change them.
    private static var suggestions: [String] {
        [
            String(localized: "Use what's expiring"), String(localized: "Quick dinner"), String(localized: "Soup"),
            String(localized: "Vegetarian"), String(localized: "Kid-friendly"),
        ]
    }

    private func add(_ suggestion: String) {
        let typed = request.trimmedText
        request.text = typed.isEmpty ? suggestion : "\(typed), \(suggestion.lowercased())"
    }

    private func isEating(_ member: HouseholdMember) -> Bool {
        request.eaters?.contains(member.userID) ?? true
    }

    private func toggle(_ member: HouseholdMember) {
        let everyone = Set(members.map(\.userID))
        var eating = request.eaters ?? everyone
        if eating.remove(member.userID) == nil { eating.insert(member.userID) }
        // "Everyone" stays nil, so someone who joins meanwhile is included too.
        request.eaters = eating == everyone ? nil : eating
    }

    private func name(of member: HouseholdMember) -> String {
        if member.userID == household.household?.currentUserID { return String(localized: "You") }
        return member.displayName ?? String(localized: "Member")
    }
}

#if DEBUG
#Preview {
    NewRecipeSheet { _ in }
        .previewEnvironment()
}
#endif
