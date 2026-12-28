import SwiftUI

/// Type or say what came home; the backend reads it into items to check before they are saved
/// ([Add food](../../../../docs/design/pantry-plan-list.md#add-food-sheet-medium--large)).
struct AddFoodSheet: View {
    enum Page: Hashable {
        case review
        case edit(DraftItem.ID)
    }

    let onAdded: ([PantryItem.ID]) -> Void

    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    @State private var model = QuickAddModel()
    @State private var dictation = Dictation()
    @State private var path: [Page] = []
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                // Tight enough for the microphone to show above the keyboard on the smallest phone.
                VStack(spacing: 20) {
                    field
                    VStack(spacing: 20) {
                        MicButton(dictation: dictation, text: $model.text) { isFieldFocused = false }
                        DictationStatus(dictation: dictation, idle: "Tap to speak")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .safeAreaInset(edge: .bottom) { action }
            .navigationTitle("Add food")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .review:
                    ReviewItemsView(model: model, onRetry: read, onSave: save) { path.append(.edit($0)) }
                case .edit(let id):
                    if let index = model.drafts.firstIndex(where: { $0.id == id }) {
                        DraftItemEditor(draft: draft(at: index, id)) {
                            path.removeLast()
                            model.remove(id)
                        }
                    }
                }
            }
        }
        .presentationDetents([.large])
        // A swipe down shouldn't lose a list that was read or is being saved.
        .interactiveDismissDisabled(!path.isEmpty)
        .onAppear { isFieldFocused = true }
        .onChange(of: path) { if path.isEmpty { model.backToText() } }
        .onDisappear { model.backToText() }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("6 eggs, half a bag of rice, spinach…", text: $model.text, axis: .vertical)
                .font(.title2.weight(.semibold))
                .fontDesign(.serif)
                .lineLimit(3...10)
                .focused($isFieldFocused)
                .disabled(dictation.isOn)
                .padding(16)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("What do you have?")
            if model.isTooLong {
                Label("That's too long. Add it in two parts.", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
        }
    }

    private var action: some View {
        VStack(spacing: 6) {
            Button(action: read) { Text("Read items").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canRead || dictation.isOn || !connectivity.isOnline)
            if !connectivity.isOnline {
                Text("Needs internet")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
            }
        }
        .padding(16)
        .background(Color.paper)
        // Pinned, so at the largest sizes it would hide what it is about.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// Looks the item up again on every use, since the list can change under an open editor.
    private func draft(at index: Int, _ id: DraftItem.ID) -> Binding<DraftItem> {
        let last = model.drafts[index]
        return Binding(
            get: { model.drafts.first { $0.id == id } ?? last },
            set: { new in
                if let index = model.drafts.firstIndex(where: { $0.id == id }) { model.drafts[index] = new }
            })
    }

    private func read() {
        guard let household = household.household else { return }
        isFieldFocused = false
        model.read(with: pantry.service, household: household.id)
        if path.isEmpty { path = [.review] }
    }

    private func save() {
        guard let household = household.household else { return }
        Task {
            guard let ids = await model.save(to: pantry, household: household.id) else { return }
            dismiss()
            onAdded(ids)
        }
    }
}

#if DEBUG
#Preview {
    AddFoodSheet { _ in }
        .previewEnvironment()
}
#endif
