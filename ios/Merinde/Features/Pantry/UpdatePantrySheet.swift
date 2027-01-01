import SwiftUI

/// Type or say what came home, ran out or was thrown away; the backend reads it into changes to check
/// before they are saved ([Update pantry](../../../../docs/design/pantry-plan-list.md#update-pantry-sheet-medium--large)).
struct UpdatePantrySheet: View {
    enum Page: Hashable {
        case review
        case edit(DraftItem.ID)
    }

    let onSaved: (_ batch: UUID, _ changes: [PantryChange]) -> Void
    /// The person scans a receipt instead. The sheet closes by itself.
    var onScanReceipt: () -> Void = {}

    @Environment(PantryModel.self) private var pantry
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts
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
                    Button {
                        onScanReceipt()
                        dismiss()
                    } label: { Label("Or scan a receipt", systemImage: "doc.text.viewfinder").frame(minHeight: 32) }
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .safeAreaInset(edge: .bottom) { action }
            .navigationTitle("Update pantry")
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
                        DraftItemEditor(draft: draft(at: index, id), pantry: pantry.items) {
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
        .onDisappear {
            guard let batch = model.abandon() else { return }
            Task { await pantry.takeBack(batch, isKnown: false, toasts: toasts) }
        }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("6 eggs, out of milk, threw away the yogurt…", text: $model.text, axis: .vertical)
                .font(.title2.weight(.semibold))
                .fontDesign(.serif)
                .lineLimit(3...10)
                .focused($isFieldFocused)
                .disabled(dictation.isOn)
                .padding(16)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("What do you have, and what ran out?")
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
        isFieldFocused = false
        model.read(with: pantry.service, items: pantry.items)
        if path.isEmpty { path = [.review] }
    }

    private func save() {
        Task {
            let changes = model.changes
            guard let batch = await model.save(to: pantry) else { return }
            dismiss()
            onSaved(batch, changes)
        }
    }
}

#if DEBUG
#Preview {
    UpdatePantrySheet { _, _ in }
        .previewEnvironment()
}
#endif
