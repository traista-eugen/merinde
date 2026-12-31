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
    /// Someone set the servings, or did when it was asked before. Else they are what those who eat take together.
    @State private var isServingsPicked: Bool
    private let onWrite: (RecipeRequest) -> Void

    /// `asked` is one that was sent before, with its servings.
    init(_ new: RecipeRequest = RecipeRequest(text: ""), asked: RecipeRequest? = nil, onWrite: @escaping (RecipeRequest) -> Void) {
        _request = State(initialValue: asked ?? new)
        _isServingsPicked = State(initialValue: asked != nil)
        self.onWrite = onWrite
    }

    private var members: [HouseholdMember] { household.household?.members ?? [] }
    private var together: Int? { household.household?.servings(for: recipes.knownPeople.subtracting(request.away)) }
    private var isNobodyEating: Bool { household.household?.isEmpty(without: request.away) == true }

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
        .onChange(of: together, initial: true) {
            if !isServingsPicked, let together { request.servings = together }
        }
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
                EatersPicker(away: $request.away).padding(.vertical, 6)
            }
            Divider().overlay(Color.hairline)
            Stepper(value: Binding { request.servings } set: { (request.servings, isServingsPicked) = ($0, true) }, in: RecipeRequest.servingsRange) {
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if request.usePantry, let soon = recipes.pantry?.expiringSoon, !soon.isEmpty {
                Label {
                    Text("\(soon.count) items expire in the next 2 days")
                } icon: {
                    Image(systemName: "clock").foregroundStyle(Color.saffron)
                }
            }
            if isNobodyEating {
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
            .disabled(!request.canSubmit || isNobodyEating || dictation.isOn || !connectivity.isOnline)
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
}

#if DEBUG
#Preview {
    NewRecipeSheet { _ in }
        .previewEnvironment()
}
#endif
