import SwiftUI

/// What was read from the list, to fix before saving
/// ([Review items](../../../../docs/design/pantry-plan-list.md#review-items-pushed-inside-the-sheet)).
struct ReviewItemsView: View {
    @Bindable var model: QuickAddModel
    let onRetry: () -> Void
    let onSave: () -> Void
    let onEdit: (DraftItem.ID) -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("Review items")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(model.isSaving)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .typing, .reading: reading
        case .failed(let failure): failed(failure)
        case .checking where model.drafts.isEmpty:
            ContentUnavailableView(
                "No food found", systemImage: "questionmark.circle",
                description: Text("Go back and say what you have, for example “6 eggs, rice, spinach”."))
        case .checking: items
        }
    }

    private var reading: some View {
        List {
            Section {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: "Sour cream").font(.headline)
                        Text(verbatim: "500 g · 4 days").font(.subheadline)
                    }
                    .redacted(reason: .placeholder)
                    .listRowBackground(Color.card)
                    .accessibilityHidden(true)
                }
            } header: {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading your list…")
                }
                .textCase(nil)
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
    }

    private func failed(_ failure: AIFailure) -> some View {
        ContentUnavailableView {
            Label("Couldn't read that", systemImage: "exclamationmark.circle")
        } description: {
            Text(failure.pantryExplanation)
            Text("Your text is still here.")
        } actions: {
            Button("Try again", action: onRetry).buttonStyle(.borderedProminent)
        }
    }

    private var items: some View {
        List {
            Section {
                ForEach($model.drafts) { $draft in
                    DraftRow(draft: $draft) { onEdit(draft.id) }
                        .listRowBackground(Color.card)
                        .swipeActions {
                            Button("Remove", role: .destructive) { model.remove(draft.id) }
                                .tint(Color.beet)
                        }
                }
            } header: {
                Text("Found \(model.drafts.count) items. Dates with ~ are estimates; tap to change.")
                    .textCase(nil)
                    .font(.footnote)
            }
        }
        .scrollContentBackground(.hidden)
        .disabled(model.isSaving)
        .safeAreaInset(edge: .bottom) { action }
    }

    private var action: some View {
        VStack(spacing: 8) {
            if let error = model.saveError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
            Button(action: onSave) {
                Group {
                    if model.isSaving { ProgressView() } else { Text("Add \(model.drafts.count) items") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canSave)
        }
        .padding(16)
        .background(Color.paper)
        // Pinned, so at the largest sizes it would hide what it is about.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

private struct DraftRow: View {
    @Binding var draft: DraftItem
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout {
                Text(draft.title)
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                if draft.needsChoice {
                    Text("Which one?")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.saffron)
                }
            }
            if draft.needsChoice, let match = draft.match {
                FlowLayout {
                    choice(match.name, isOn: draft.usesMatch) { draft.usesMatch = true }
                    choice(String(localized: "New: \(draft.name)"), isOn: !draft.usesMatch) { draft.usesMatch = false }
                }
            }
            FlowLayout {
                control(draft.amount.text, systemImage: nil)
                    .accessibilityLabel("Amount: \(draft.amount.spoken)")
                control(expiry, systemImage: "calendar")
                    .accessibilityLabel(spokenExpiry)
            }
            if !draft.isValid {
                // Not a Label: a list gives its icon a wide column and moves the divider.
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text("Check the name and the amount.")
                }
                .font(.footnote)
                .foregroundStyle(Color.beet)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(draft.title)
    }

    private var expiry: String {
        draft.expiresOn.map { Expiry.text($0, isEstimated: draft.isEstimated) } ?? String(localized: "No date")
    }

    private var spokenExpiry: Text {
        guard let day = draft.expiresOn else { return Text("No expiry date") }
        return Text("Expires: \(Expiry.spoken(day, isEstimated: draft.isEstimated))")
    }

    private func control(_ text: String, systemImage: String?) -> some View {
        Button(action: onEdit) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).foregroundStyle(Color.inkSecondary) }
                Text(text).monospacedDigit()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.fill, in: Capsule())
            .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edits this item")
    }

    private func choice(_ title: String, isOn: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isOn ? .white : Color.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isOn ? Color.accentColor : Color.fill, in: Capsule())
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Fixes one item: its name, amount and expiry date.
struct DraftItemEditor: View {
    @Binding var draft: DraftItem
    let onRemove: () -> Void

    @State private var name: String
    @State private var quantity: String
    @State private var unit: PantryUnit
    @State private var level: StockLevel
    @State private var isRough: Bool

    init(draft: Binding<DraftItem>, onRemove: @escaping () -> Void) {
        _draft = draft
        self.onRemove = onRemove
        let item = draft.wrappedValue
        _name = State(initialValue: item.title)
        switch item.amount {
        case .quantity(let value, let unit):
            _quantity = State(initialValue: Amount.editable(value))
            _unit = State(initialValue: unit)
            _level = State(initialValue: .have)
            _isRough = State(initialValue: false)
        case .level(let level):
            _quantity = State(initialValue: "")
            _unit = State(initialValue: .pc)
            _level = State(initialValue: level)
            _isRough = State(initialValue: true)
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .onChange(of: name) { draft.rename(name) }
            } header: {
                Text("Name")
            } footer: {
                if !draft.hasValidName {
                    Text("Write a name of up to 80 characters.").foregroundStyle(Color.beet)
                }
            }
            .listRowBackground(Color.card)
            Section {
                Toggle("No exact amount", isOn: $isRough)
                    .tint(Color.accentColor)
                if isRough {
                    Picker("How much is left", selection: $level) {
                        ForEach(StockLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } else {
                    LabeledContent("Amount") {
                        TextField("Amount", text: $quantity, prompt: Text(verbatim: "1"))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("Unit", selection: $unit) {
                        ForEach(PantryUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text("Amount")
            } footer: {
                if !draft.hasValidAmount {
                    Text("This amount doesn't look right.").foregroundStyle(Color.beet)
                }
            }
            .listRowBackground(Color.card)
            Section {
                Toggle("Has an expiry date", isOn: hasExpiry)
                    .tint(Color.accentColor)
                if draft.expiresOn != nil {
                    DatePicker("Expires on", selection: expiry, displayedComponents: .date)
                }
            } header: {
                Text("Expiry date")
            } footer: {
                if draft.isEstimated { Text("Estimated from the kind of food.") }
            }
            .listRowBackground(Color.card)
            Button("Don't add this", role: .destructive, action: onRemove)
                .foregroundStyle(Color.beet)
                .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .navigationTitle(draft.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: [quantity, unit.rawValue, level.rawValue, "\(isRough)"]) {
            draft.amount = isRough ? .level(level) : .quantity(Amount.parse(quantity) ?? 0, unit)
        }
    }

    private var hasExpiry: Binding<Bool> {
        Binding(get: { draft.expiresOn != nil }, set: { draft.setExpiry($0 ? Day().adding(days: 7) : nil) })
    }

    private var expiry: Binding<Date> {
        Binding(get: { (draft.expiresOn ?? Day()).date }, set: { draft.setExpiry(Day($0)) })
    }
}

extension AIFailure {
    var pantryExplanation: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped before it was finished.")
        case .unavailable, .changed: String(localized: "Merinde isn't available right now. Try again in a moment.")
        case .unusableAnswer: String(localized: "Merinde couldn't make sense of the answer it got back.")
        case .refused: String(localized: "Merinde couldn't use this text. Change it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        }
    }
}
