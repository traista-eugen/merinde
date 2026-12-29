import SwiftUI

/// Asks for a change to the recipe above it, and says what came of it
/// ([Change bar](../../../../docs/design/recipes.md#change-bar)). There is no chat: only the last change shows.
struct ChangeBar: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity

    let recipe: Recipe
    let variant: RecipeVariant
    /// Whom the planned meal leaves out that this is open for; nil when it isn't.
    let mealLeavesOut: Set<UUID>?
    let onNotEating: (UUID) -> Void
    /// Goes up each time "+ Variant" is tapped.
    let focusRequests: Int

    @State private var text = ""
    /// What Return does: a variant after "+ Variant", else an update.
    @State private var main = RecipeChange.Kind.update
    @State private var dictation = Dictation()
    @State private var isUndoing = false
    @State private var undoFailure: AIFailure?
    @FocusState private var isFocused: Bool

    /// On this variant.
    private var change: RecipeChange? { recipes.change(on: recipe.id, variant.id) }
    private var isRunning: Bool { change?.status == .running }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool { trimmed.unicodeScalars.count > RecipeChange.maxLength }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let change, change.status == .running {
                running(change)
            } else {
                if let change { outcome(change) }
                field
                if dictation.isOn || dictation.failure != nil {
                    DictationStatus(dictation: dictation).frame(maxWidth: .infinity)
                }
                if isTooLong {
                    Label("That's too long. Keep it under \(RecipeChange.maxLength) characters.", systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(Color.beet)
                }
                if !trimmed.isEmpty, !dictation.isOn { actions }
            }
        }
        .padding(8)
        .modifier(BarBackground())
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        // Pinned over the recipe, so at the largest sizes it would hide what it is about.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onAppear { if text.isEmpty { text = change?.unfinishedText ?? "" } }
        .onChange(of: focusRequests) {
            main = .variant
            isFocused = true
        }
        // Of the recipe, not of the variant that is showing: switching to another one is no news.
        .onChange(of: recipes.changes[recipe.id]?.status) {
            guard let change = recipes.changes[recipe.id] else { return }
            text = change.textLeft(of: text)
            if change.unfinishedText == nil { main = .update }
            undoFailure = nil
            if let news = news(of: change) { AccessibilityNotification.Announcement(news).post() }
        }
    }

    /// For VoiceOver.
    private func news(of change: RecipeChange) -> String? {
        switch change.status {
        case .running: nil
        case .updated(let version, _, _): version.changeNote.map(ChangeNote.text) ?? String(localized: "Updated")
        case .added(let variant): String(localized: "“\(variant.name)” is ready")
        case .conflict(let checks, let eaters): conflictText(AllergyCheck(checks, eaters: Set(eaters), in: household.household))
        case .failed(let failure): failure.explanation(of: change.kind)
        }
    }

    private func conflictText(_ check: AllergyCheck) -> String {
        (check.warnings.map(\.sentence) + [String(localized: "Your recipe hasn't changed.")]).joined(separator: " ")
    }

    private func undoText(_ failure: AIFailure) -> String {
        failure == .changed
            ? String(localized: "Someone changed this recipe meanwhile. It stays as it is.") : String(localized: "Couldn't undo. Try again.")
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(
                "Ask for a change…", text: $text,
                prompt: connectivity.isOnline ? Text("Ask for a change…") : Text("Needs internet"), axis: .vertical
            )
            .lineLimit(1...4)
            .accessibilityLabel("Ask for a change…")
            .focused($isFocused)
            .disabled(dictation.isOn || !connectivity.isOnline)
            .submitLabel(.send)
            .padding(.vertical, 11)
            // Return sends. Some versions of iOS add a line in a field that grows instead.
            .onSubmit { submit(main) }
            .onChange(of: text) { old, new in
                guard new.contains("\n") else { return }
                text = new.replacingOccurrences(of: "\n", with: new.count == old.count + 1 ? "" : " ")
                if new.count == old.count + 1, !dictation.isOn { submit(main) }
            }
            MicButton(dictation: dictation, text: $text, size: 40) { isFocused = false }
                .padding(.vertical, 2)
                .disabled(!connectivity.isOnline)
        }
        .foregroundStyle(Color.ink)
        .padding(.leading, 16)
        .padding(.trailing, 2)
        .background(Color.card, in: shape)
        .overlay { if isFocused || !trimmed.isEmpty { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) } }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }

    private var actions: some View {
        HStack {
            Spacer()
            action("New variant", .variant)
            action("Update", .update)
        }
        .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder
    private func action(_ title: LocalizedStringKey, _ kind: RecipeChange.Kind) -> some View {
        let button = Button(title) { submit(kind) }
            .buttonBorderShape(.capsule)
            .disabled(isTooLong || !connectivity.isOnline)
        if kind == main { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }

    private func running(_ change: RecipeChange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("“\(change.text)”")
                .italic()
                .lineLimit(2)
                .foregroundStyle(Color.inkSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.card, in: shape)
            HStack(spacing: 8) {
                ProgressView().accessibilityHidden(true)
                Text(change.kind == .update ? "Updating \(name(of: change.variantID) ?? variant.name)…" : "Making a variant…")
                    .foregroundStyle(Color.inkSecondary)
                Spacer(minLength: 8)
                Button("Stop") { recipes.stopChange(of: recipe.id) }.fontWeight(.semibold).frame(minHeight: 32)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
        }
    }

    @ViewBuilder
    private func outcome(_ change: RecipeChange) -> some View {
        switch change.status {
        case .running:
            EmptyView()
        case .updated(let version, _, _):
            notice(undoFailure == nil ? "checkmark" : "exclamationmark.circle", undoFailure == nil ? .herb : .beet) {
                if let undoFailure {
                    Text(undoText(undoFailure))
                } else {
                    Text("Version \(version.number)").fontWeight(.semibold)
                        + Text(verbatim: version.changeNote.map { " · " + ChangeNote.text($0) } ?? "").foregroundColor(.inkSecondary)
                }
            } actions: {
                if undoFailure != .changed {
                    Button("Undo") { undo() }.disabled(isUndoing || !connectivity.isOnline)
                }
            }
        case .added(let variant):
            notice("checkmark", .herb) {
                Text(verbatim: name(of: variant.id) ?? variant.name).fontWeight(.semibold)
                    + Text(verbatim: variant.current.changeNote.map { " · " + ChangeNote.text($0) } ?? "").foregroundColor(.inkSecondary)
            } actions: {
                EmptyView()
            }
        case .conflict(let checks, let eaters):
            let check = AllergyCheck(checks, eaters: Set(eaters), in: household.household)
            notice("exclamationmark.triangle", .beet) {
                Text(conflictText(check)).foregroundStyle(Color.ink)
            } actions: {
                EmptyView()
            }
            if !check.canStayAway.isEmpty {
                FlowLayout {
                    ForEach(check.canStayAway) { person in
                        Button(person.notEating) {
                            onNotEating(person.id)
                            recipes.retryChange(of: recipe.id, leavingOut: person.id, meal: mealLeavesOut)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 8)
            }
        case .failed(let failure):
            notice("exclamationmark.circle", .beet) {
                Text(failure.explanation(of: change.kind)).foregroundStyle(Color.ink)
            } actions: {
                if failure != .refused, failure != .signedOut, trimmed == change.text {
                    Button("Try again") { submit(change.kind) }.disabled(!connectivity.isOnline)
                }
            }
        }
    }

    private func notice(
        _ symbol: String, _ color: Color, @ViewBuilder text: () -> some View, @ViewBuilder actions: () -> some View
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            text().frame(maxWidth: .infinity, alignment: .leading)
            actions().fontWeight(.semibold).frame(minHeight: 32)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// Its name now: it may have been renamed since.
    private func name(of id: RecipeVariant.ID) -> String? { recipe.variants.first { $0.id == id }?.name }

    private func submit(_ kind: RecipeChange.Kind) {
        guard !trimmed.isEmpty, !isTooLong, !isRunning, connectivity.isOnline else { return }
        isFocused = false
        recipes.change(recipe.id, variant, text: trimmed, kind: kind, meal: mealLeavesOut)
    }

    private func undo() {
        isUndoing = true
        Task {
            undoFailure = await recipes.undoChange(of: recipe.id)
            isUndoing = false
            AccessibilityNotification.Announcement(undoFailure.map(undoText) ?? String(localized: "The change is undone")).post()
        }
    }
}

private struct BarBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if #available(iOS 26, *) {
            // Tinted, or the buttons are hard to read over a recipe's cover.
            content.glassEffect(.regular.tint(Color.card.opacity(0.8)), in: shape)
        } else {
            content.background(.bar, in: shape).shadow(color: .black.opacity(0.14), radius: 11, y: 6)
        }
    }
}
