import SwiftUI

/// What the history opens on.
struct HistoryTarget: Identifiable, Hashable {
    let recipe: Recipe.ID
    let variant: RecipeVariant.ID

    var id: Self { self }
}

/// The notes stored with each version. The app and the backend write some of them in English, whatever the
/// person's language, so those are put in the reader's own language here.
enum ChangeNote {
    private static let writtenFrom = "Written from \""
    private static let restoredVersion = "Restored version "

    static func restored(_ number: Int) -> String { "\(restoredVersion)\(number)" }

    static func text(_ stored: String) -> String {
        if stored.hasPrefix(writtenFrom), stored.hasSuffix("\""), stored.count > writtenFrom.count {
            return String(localized: "Written from “\(String(stored.dropFirst(writtenFrom.count).dropLast()))”")
        }
        if stored.hasPrefix(restoredVersion), let number = Int(stored.dropFirst(restoredVersion.count)) {
            return String(localized: "Restored version \(number)")
        }
        return stored
    }
}

/// A variant's versions, newest first, any of which can be brought back
/// ([History](../../../../docs/design/recipes.md#history-sheet-large)).
struct HistorySheet: View {
    private enum Phase: Equatable {
        case loading
        case loaded([RecipeVersion])
        case failed(String)
    }

    let recipeID: Recipe.ID

    @Environment(RecipesModel.self) private var recipes
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    @State private var variantID: RecipeVariant.ID
    @State private var phase = Phase.loading
    @State private var isRestoring = false
    @State private var restoreError: String?

    init(target: HistoryTarget) {
        recipeID = target.recipe
        _variantID = State(initialValue: target.variant)
    }

    private var variants: [RecipeVariant] { recipes.recipe(recipeID)?.variants ?? [] }
    private var variantName: String { variants.first { $0.id == variantID }?.name ?? "" }

    var body: some View {
        NavigationStack {
            list
                .navigationTitle(Text("History · \(variantName)"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(isRestoring) }
                }
                .navigationDestination(for: RecipeVersion.ID.self) { id in
                    if case .loaded(let versions) = phase, let version = versions.first(where: { $0.id == id }) {
                        VersionView(
                            version: version, photos: photos(version), isCurrent: version == versions.first, isRestoring: isRestoring,
                            error: restoreError
                        ) { restore(version, over: versions[0]) }
                    } else if case .failed(let message) = phase {
                        failed(message)
                    }
                }
        }
        .interactiveDismissDisabled(isRestoring)
        .announces(restoreError)
        .task(id: variantID) { await load() }
        // The versions have checks of their own, as old as the recipes' were.
        .onChange(of: recipes.mayBeOutdated) { _, isOutdated in
            if !isOutdated { Task { await load(quietly: true) } }
        }
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't load", systemImage: "exclamationmark.circle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
        }
    }

    private var list: some View {
        List {
            if variants.count > 1 {
                Picker("Variant", selection: $variantID) {
                    ForEach(variants) { Text($0.name).tag($0.id) }
                }
                .disabled(isRestoring)
                .listRowBackground(Color.card)
            }
            if case .loaded(let versions) = phase {
                Section {
                    ForEach(versions) { version in
                        NavigationLink(value: version.id) { VersionRow(version: version, isCurrent: version == versions.first) }
                            .listRowBackground(Color.card)
                    }
                } footer: {
                    if versions.count == 1 { Text("Changes to this recipe will show up here.") }
                }
                if versions.count > 1 {
                    Section {
                        Button { restore(versions[1], over: versions[0]) } label: {
                            HStack {
                                Label("Undo the last change", systemImage: "arrow.uturn.backward")
                                Spacer()
                                if isRestoring { ProgressView() }
                            }
                        }
                        .disabled(isRestoring || !connectivity.isOnline)
                        .listRowBackground(Color.card)
                    } footer: {
                        if let restoreError {
                            Text(restoreError).foregroundStyle(Color.beet)
                        } else {
                            Text("Brings back version \(versions[1].number) as a new version. Nothing is lost.")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .overlay {
            switch phase {
            case .loading: ProgressView()
            case .failed(let message): failed(message)
            case .loaded: EmptyView()
            }
        }
    }

    /// `quietly` keeps showing what is there meanwhile.
    private func photos(_ version: RecipeVersion) -> RecipePhotos? {
        guard let recipe = recipes.recipe(recipeID), let variant = recipe.variants.first(where: { $0.id == variantID }) else { return nil }
        return RecipePhotos(recipe, variant, inHistory: version)
    }

    private func load(quietly: Bool = false) async {
        let variant = variantID
        if !quietly {
            phase = .loading
            restoreError = nil
        }
        do {
            let versions = try await recipes.versions(of: variant)
            if !Task.isCancelled, variant == variantID { phase = .loaded(versions) }
        } catch {
            if Task.isCancelled || variant != variantID { return }
            phase = .failed(
                AIFailure(error) == .offline
                    ? String(localized: "Needs internet. Check your connection and try again.")
                    : String(localized: "Couldn't load the history. Try again."))
        }
    }

    private func restore(_ version: RecipeVersion, over current: RecipeVersion) {
        guard !isRestoring else { return }
        isRestoring = true
        restoreError = nil
        let variant = variantID
        Task {
            defer { isRestoring = false }
            do {
                let restored = try await recipes.restore(version, in: variant, over: current)
                dismiss()
                Self.offerUndo(of: version, over: restored, backTo: current, in: variant, recipes, toasts)
            } catch {
                switch AIFailure(error) {
                case .changed:
                    // The list shows what they did.
                    await load()
                    restoreError = AIFailure.changed.explanation(of: .update)
                case .interrupted: restoreError = AIFailure.interrupted.explanation(of: .update)
                default: restoreError = String(localized: "Couldn't restore this version. Your recipe hasn't changed.")
                }
            }
        }
    }

    private static func offerUndo(
        of version: RecipeVersion, over restored: RecipeVersion, backTo previous: RecipeVersion, in variant: RecipeVariant.ID,
        _ recipes: RecipesModel, _ toasts: ToastCenter
    ) {
        toasts.show(String(localized: "Restored version \(version.number)"), actionTitle: String(localized: "Undo")) {
            undo(to: previous, over: restored, in: variant, recipes, toasts)
        }
    }

    private static func undo(
        to version: RecipeVersion, over restored: RecipeVersion, in variant: RecipeVariant.ID, _ recipes: RecipesModel, _ toasts: ToastCenter
    ) {
        Task {
            do {
                try await recipes.restore(version, in: variant, over: restored)
            } catch where AIFailure(error) == .changed {
                toasts.show(String(localized: "Someone changed this recipe meanwhile. It stays as it is."), actionTitle: String(localized: "OK")) {}
            } catch {
                toasts.show(String(localized: "Couldn't undo."), actionTitle: String(localized: "Try again")) {
                    undo(to: version, over: restored, in: variant, recipes, toasts)
                }
            }
        }
    }
}

private struct VersionRow: View {
    let version: RecipeVersion
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout {
                Text("Version \(version.number)")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                if isCurrent { Pill(text: String(localized: "Current"), color: .herb) }
            }
            if let note = version.changeNote {
                Text(ChangeNote.text(note))
                    .font(.subheadline)
                    .foregroundStyle(Color.ink)
                    .lineLimit(3)
            }
            VersionStamp(version: version)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// "Ioana · Today at 18:42"
private struct VersionStamp: View {
    let version: RecipeVersion
    @Environment(HouseholdModel.self) private var household

    var body: some View {
        let author = household.household?.members.first { $0.userID == version.createdBy }?.displayName
        Text([author, Self.when(version.createdAt)].compactMap { $0 }.joined(separator: " · "))
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
    }

    private static func when(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

/// An older version as it was, to read or bring back.
private struct VersionView: View {
    let version: RecipeVersion
    let photos: RecipePhotos?
    let isCurrent: Bool
    let isRestoring: Bool
    let error: String?
    let onRestore: () -> Void

    @Environment(Connectivity.self) private var connectivity
    @Environment(HouseholdModel.self) private var household

    var body: some View {
        ScrollViewReader { scroll in
            page { withAnimation { scroll.scrollTo(NutritionSection.id, anchor: .top) } }
        }
    }

    private func page(onShowNutrition: @escaping () -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    if let note = version.changeNote {
                        Text(ChangeNote.text(note))
                            .font(.title3.weight(.medium))
                            .fontDesign(.serif)
                            .foregroundStyle(Color.ink)
                    }
                    Label {
                        Text([Amount.minutes(version.totalMinutes), String(localized: "serves \(version.content.servings)")]
                            .joined(separator: " · "))
                    } icon: {
                        Image(systemName: "clock")
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                    VersionStamp(version: version)
                }
                OutdatedAllergiesCard()
                let check = version.check(in: household.household)
                if !check.conflicts.isEmpty { AllergyCard(check: check, isSaved: true) }
                if let unsure = check.unsure { UncheckedAllergyCard(text: unsure) }
                RecipeBody(content: version.content, times: version.times, check: check, photos: photos, nutrition: version.nutrition, onShowNutrition: onShowNutrition)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.paper)
        .navigationTitle(Text("Version \(version.number)"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if !isCurrent { action } }
    }

    private var action: some View {
        VStack(spacing: 8) {
            if let error {
                Text(error).font(.footnote).foregroundStyle(Color.beet)
            } else if !connectivity.isOnline {
                Text("Needs internet").font(.footnote).foregroundStyle(Color.inkSecondary)
            }
            Button(action: onRestore) {
                Group {
                    if isRestoring { ProgressView() } else { Text("Restore this version") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isRestoring || !connectivity.isOnline)
        }
        .padding(16)
        .background(Color.paper)
        // Pinned, so at the largest sizes it would hide what it is about.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}
