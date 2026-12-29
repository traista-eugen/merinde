import SwiftUI

/// What was read from the list, to fix before saving
/// ([Review changes](../../../../docs/design/pantry-plan-list.md#review-changes-pushed-inside-the-sheet)).
struct ReviewItemsView: View {
    @Bindable var model: QuickAddModel
    let onRetry: () -> Void
    let onSave: () -> Void
    let onEdit: (DraftItem.ID) -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("Review changes")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(model.isSaving)
            .announces(news)
            .announces(model.saveError)
    }

    /// For VoiceOver: the list has been read, or not.
    private var news: String? {
        switch model.phase {
        case .typing, .reading: nil
        case .failed: String(localized: "Couldn't read that")
        case .checking:
            model.drafts.isEmpty ? String(localized: "No food found") : String(localized: "The list is ready to check")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .typing, .reading: reading
        case .failed(let failure): failed(failure)
        case .checking where model.drafts.isEmpty:
            ContentUnavailableView(
                "No food found", systemImage: "questionmark.circle",
                description: Text("Go back and say what you have or what ran out, for example “6 eggs, out of milk”."))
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
                Text("“\(model.trimmedText)”")
                    .italic()
                    .fontDesign(.serif)
                    .foregroundStyle(Color.inkSecondary)
                    .lineLimit(4)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            }
            Section {
                ForEach($model.drafts) { $draft in
                    DraftRow(draft: $draft, isRepeated: model.isRepeated(draft)) { onEdit(draft.id) }
                        .listRowBackground(Color.card)
                        .swipeActions {
                            Button("Remove", role: .destructive) { model.remove(draft.id) }
                                .tint(Color.beet)
                        }
                }
            } footer: {
                Text("Tap a tag to say what happened. Dates with ~ are estimates. Thrown-away food counts in the waste stats.")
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
                    if model.isSaving {
                        ProgressView()
                    } else if model.changes.allSatisfy(\.isAdd) {
                        Text("Add \(model.changes.count) items")
                    } else {
                        Text("Apply \(model.changes.count) changes")
                    }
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
    let isRepeated: Bool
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
            if draft.action != .add {
                if draft.needsChoice {
                    if draft.isUnsure {
                        Text("You said “\(draft.name)”.")
                            .font(.footnote)
                            .foregroundStyle(Color.inkSecondary)
                    }
                    FlowLayout {
                        ForEach(draft.candidates) { item in
                            choice(describe(item), isOn: item.id == draft.target?.id) { draft.target = item }
                        }
                        if draft.isUnsure {
                            choice(String(localized: "Not in the pantry"), isOn: draft.target == nil) { draft.target = nil }
                        }
                    }
                } else if let target = draft.target {
                    Text("Was: \(target.amount.text)")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel("Was: \(target.amount.spoken)")
                }
            } else if draft.needsChoice, let match = draft.match {
                FlowLayout {
                    choice(match.name, isOn: draft.usesMatch) { draft.usesMatch = true }
                    choice(String(localized: "New: \(draft.name)"), isOn: !draft.usesMatch) { draft.usesMatch = false }
                }
            }
            FlowLayout {
                ActionTag(draft: $draft)
                if draft.change != nil {
                    if draft.action.takesOut, case .level = draft.amount {
                        control(String(localized: "All of it"), systemImage: nil)
                    } else {
                        control(draft.amount.text, systemImage: nil)
                            .accessibilityLabel("Amount: \(draft.amount.spoken)")
                    }
                }
                if draft.action == .add {
                    control(expiry, systemImage: "calendar")
                        .accessibilityLabel(spokenExpiry)
                }
            }
            if draft.change == nil {
                Button("It isn't in the pantry. Pick it…", action: onEdit)
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.saffron)
            } else if isRepeated {
                problem("This food is already changed above.")
            } else if !draft.isValid {
                problem("Check the name and the amount.")
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(draft.title)
    }

    // Not a Label: a list gives its icon a wide column and moves the divider.
    private func problem(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(Color.beet)
    }

    /// "Yogurt · 1 · Tomorrow": foods with the same name differ by amount and date.
    private func describe(_ item: PantryItem) -> String {
        [item.name, item.amount.text, item.expiresOn.map { Expiry.text($0, isEstimated: item.isEstimated) }]
            .compactMap { $0 }.joined(separator: " · ")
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

/// What happened to the food; a tap changes it.
private struct ActionTag: View {
    @Binding var draft: DraftItem

    var body: some View {
        Menu {
            Picker("What happened", selection: Binding(get: { draft.action }, set: { draft.setAction($0) })) {
                ForEach(PantryAction.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: draft.action.symbol).imageScale(.small)
                Text(draft.action.title)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(draft.action.color)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(draft.action.color.opacity(0.14), in: Capsule())
            .contentShape(Rectangle().inset(by: -6))
        }
        .accessibilityLabel("What happened: \(draft.action.title)")
    }
}

/// Fixes one change: what happened, to which food, how much and its expiry date.
struct DraftItemEditor: View {
    @Binding var draft: DraftItem
    let pantry: [PantryItem]
    let onRemove: () -> Void

    @State private var name: String

    init(draft: Binding<DraftItem>, pantry: [PantryItem], onRemove: @escaping () -> Void) {
        _draft = draft
        self.pantry = pantry.filter { !$0.amount.isOut || $0.id == draft.wrappedValue.target?.id }
        self.onRemove = onRemove
        _name = State(initialValue: draft.wrappedValue.title)
    }

    var body: some View {
        Form {
            Picker("What happened", selection: Binding(get: { draft.action }, set: { draft.setAction($0) })) {
                ForEach(PantryAction.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .listRowBackground(Color.card)
            if draft.action == .add { added } else { changed }
            Button("Leave this out", role: .destructive, action: onRemove)
                .foregroundStyle(Color.beet)
                .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .navigationTitle(draft.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var changed: some View {
        Picker("Food in the pantry", selection: targetID) {
            if draft.target == nil { Text("Pick one").tag(PantryItem.ID?.none) }
            ForEach(pantry.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                Text(verbatim: "\($0.name) · \($0.amount.text)").tag(PantryItem.ID?.some($0.id))
            }
        }
        .listRowBackground(Color.card)
        if draft.action.takesOut {
            Section {
                Toggle("All of it", isOn: takesAll)
                    .tint(Color.accentColor)
                    .disabled(!canTakePart && takesAll.wrappedValue)
            }
            .listRowBackground(Color.card)
            if case .quantity = draft.amount { amountSection }
        } else {
            amountSection
        }
    }

    private var targetID: Binding<PantryItem.ID?> {
        Binding(get: { draft.target?.id }, set: { id in draft.target = pantry.first { $0.id == id } })
    }

    /// Starts again with another kind of change, which counts another amount.
    private var amountSection: some View {
        AmountSection(amount: $draft.amount, isValid: draft.hasValidAmount, allowsLevels: !draft.action.takesOut)
            .id([draft.action.rawValue, draft.target?.id.uuidString])
    }

    /// Food without a number can only go as a whole.
    private var canTakePart: Bool {
        if case .quantity = draft.target?.amount { return true }
        return false
    }

    private var takesAll: Binding<Bool> {
        Binding(
            get: { if case .level = draft.amount { true } else { false } },
            set: { draft.amount = $0 ? .level(.out) : draft.target?.amount ?? .level(.out) })
    }

    @ViewBuilder
    private var added: some View {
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
        amountSection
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
        case .busy: Self.busyExplanation
        case .unusableAnswer: String(localized: "Merinde couldn't make sense of the answer it got back.")
        case .refused: String(localized: "Merinde couldn't use this text. Change it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        }
    }
}
