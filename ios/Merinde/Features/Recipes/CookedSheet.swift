import Observation
import SwiftUI

/// What cooking a recipe takes out of the pantry, before and while it is saved.
@MainActor
@Observable
final class CookedModel {
    /// The recipe as written.
    let content: RecipeContent
    var servings: Int
    /// Positions of the ingredients the cook didn't take from the pantry.
    var skipped: Set<Int> = []
    private(set) var isSaving = false
    private(set) var didFail = false

    /// Sent, and nobody knows whether it was saved: the answer got lost.
    private struct Sent {
        let batch = UUID()
        let changes: [PantryChange]
        let servings: Int
        let skipped: Set<Int>
        /// The pantry it was worked out from. A newer one may have it subtracted already.
        let items: [PantryItem]
    }

    private var sent: Sent?

    struct Outcome: Equatable {
        /// For Undo. Nil when nothing was subtracted.
        var batch: UUID?
        var count = 0
        /// The planned meal that is marked as cooked now, or may be.
        var planned: PlannedMeal.ID?
        /// The food is subtracted, but the planned meal couldn't be marked.
        var isUnmarked = false
    }

    /// The meal to mark, when nobody knows whether that was saved.
    private var marking: PlannedMeal.ID?

    /// Whether saving marks a planned meal, also one that may be marked already, as the plan can show by now.
    func marksMeal(_ variant: RecipeVariant.ID, in plan: PlanModel) -> Bool { marking != nil || plan.nextToCook(variant, opened: opened) != nil }

    /// The planned dish the recipe was opened from, if it was.
    private let opened: PlannedMeal.ID?

    init(_ content: RecipeContent, servings: Int, opened: PlannedMeal.ID? = nil) {
        self.content = content
        self.servings = servings
        self.opened = opened
    }

    var ingredients: [Ingredient] { content.scaled(to: servings).ingredients }

    func stock(in items: [PantryItem]) -> RecipeStock {
        RecipeStock(ingredients, in: PantryIndex(sent?.items ?? items), leavingOut: skipped)
    }

    /// One per food, also when two ingredients take from it.
    static func changes(_ stock: RecipeStock) -> [PantryChange] {
        var order: [PantryItem.ID] = []
        var amounts: [PantryItem.ID: (Double, PantryUnit)] = [:]
        for use in stock.ingredients.flatMap(\.uses) {
            guard case .quantity(let value, let unit) = use.amount else { continue }
            if amounts[use.item] == nil { order.append(use.item) }
            amounts[use.item] = ((amounts[use.item]?.0 ?? 0) + value, unit)
        }
        return order.map { .cook($0, .quantity(amounts[$0]!.0, amounts[$0]!.1)) }
    }

    /// Nil when nothing could be saved. Without anything to subtract, it only marks the planned meal.
    func save(_ variant: RecipeVariant.ID, in pantry: PantryModel, plan: PlanModel) async -> Outcome? {
        guard !isSaving else { return nil }
        (isSaving, didFail) = (true, false)
        defer { isSaving = false }
        do {
            var outcome = try await subtract(from: pantry)
            // Also when someone used the food already: the meal was eaten.
            do {
                outcome.planned = try await mark(variant, in: plan)
            } catch {
                guard outcome.batch != nil else { throw error }
                (outcome.isUnmarked, outcome.planned) = (true, marking)
                marking = nil
            }
            return outcome
        } catch {
            didFail = true
            return nil
        }
    }

    /// Marks the planned dish it was opened from, or the next one with this recipe, and the same one when it is tried again.
    private func mark(_ variant: RecipeVariant.ID, in plan: PlanModel) async throws -> PlannedMeal.ID? {
        guard let meal = marking ?? plan.nextToCook(variant, opened: opened)?.id else { return nil }
        marking = meal
        do {
            try await plan.setCooked(true, servings: servings, meal)
            marking = nil
            return meal
        } catch {
            // Refused or never sent is certain.
            if error.isRefusal || AIFailure(error) == .offline { marking = nil }
            // Someone took it out of the plan.
            if error.isRefusal { await plan.load() }
            throw error
        }
    }

    private func subtract(from pantry: PantryModel) async throws -> Outcome {
        if let sent, sent.servings != servings || sent.skipped != skipped {
            // Something else now. Take the first back, and count again from what is there then.
            try await pantry.service.undo(batch: sent.batch)
            guard await pantry.load() else { throw AIFailure.unavailable }
            self.sent = nil
        }
        let before = sent
        let now = before ?? Sent(
            changes: Self.changes(stock(in: pantry.items)), servings: servings, skipped: skipped, items: pantry.items)
        guard !now.changes.isEmpty else { return Outcome() }
        sent = now
        do {
            let count = try await pantry.apply(now.changes, batch: now.batch)
            sent = nil
            return Outcome(batch: count > 0 ? now.batch : nil, count: count)
        } catch {
            // Refused or never sent is certain.
            if error.isRefusal { sent = nil } else if AIFailure(error) == .offline { sent = before }
            throw error
        }
    }

    /// The person leaves. What may have been saved without them knowing has to be taken back.
    func abandon() -> Outcome? {
        defer { (sent, marking) = (nil, nil) }
        guard !isSaving, sent != nil || marking != nil else { return nil }
        return Outcome(batch: sent?.batch, planned: marking)
    }
}

extension CookedModel.Outcome {
    /// Takes it back. Nil when that is done, else what is still to do. `isKnown` is false when it may never have been saved.
    @MainActor
    func undone(in pantry: PantryModel, _ plan: PlanModel, isKnown: Bool = true) async -> Self? {
        var left = self
        if let batch, await pantry.undo(batch, isKnown: isKnown) { left.batch = nil }
        if let planned {
            do {
                try await plan.setCooked(false, planned)
                left.planned = nil
            } catch where error.isRefusal {
                // It isn't in the plan any more.
                left.planned = nil
            } catch {}
        }
        return left.batch == nil && left.planned == nil ? nil : left
    }
}

/// Subtracts what was cooked from the pantry
/// ([Cooked it](../../../../docs/design/recipes.md#cooked-it-sheet-medium)).
struct CookedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts

    @State private var model: CookedModel

    private let variant: RecipeVariant.ID

    init(variant: RecipeVariant, servings: Int, opened: PlannedMeal.ID? = nil) {
        self.variant = variant.id
        _model = State(initialValue: CookedModel(variant.current.content, servings: servings, opened: opened))
    }

    var body: some View {
        let stock = model.stock(in: pantry.items)
        let changes = CookedModel.changes(stock)
        NavigationStack {
            Group {
                switch pantry.state {
                case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't load", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") { Task { await pantry.load() } }.buttonStyle(.borderedProminent)
                    }
                case .loaded: rows(stock, changes)
                }
            }
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("Cooked it")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.isSaving) } }
            .safeAreaInset(edge: .bottom) { if pantry.state == .loaded { action(changes) } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.isSaving)
        // Someone may have cooked since the recipe was opened.
        .task { await pantry.load() }
        .onDisappear {
            if let sent = model.abandon() { undo(sent, isKnown: false) }
        }
    }

    private func rows(_ stock: RecipeStock, _ changes: [PantryChange]) -> some View {
        List {
            Section {
                Stepper(value: $model.servings, in: 1...max(RecipeRequest.servingsRange.upperBound, model.content.servings)) {
                    Text("Serves \(model.servings)").monospacedDigit()
                }
            }
            .listRowBackground(Color.card)
            Section {
                ForEach(Array(zip(model.ingredients, stock.ingredients).enumerated()), id: \.offset) { index, row in
                    CookedRow(ingredient: row.0, stock: row.1, isSkipped: model.skipped.contains(index)) {
                        model.skipped.formSymmetricDifference([index])
                    }
                }
            } footer: {
                if changes.isEmpty, model.skipped.isEmpty { Text("Nothing in this recipe can be subtracted from your pantry.") }
            }
            .listRowBackground(Color.card)
        }
        .disabled(model.isSaving)
        .scrollContentBackground(.hidden)
    }

    /// A planned meal can be marked as cooked although the pantry doesn't list any of it.
    private var isPlanned: Bool { model.marksMeal(variant, in: plan) }

    private func action(_ changes: [PantryChange]) -> some View {
        VStack(spacing: 8) {
            if model.didFail {
                Label("Couldn't save it. Try again.", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
            Button(action: save) {
                Group { if model.isSaving { ProgressView() } else { Text(changes.isEmpty && isPlanned ? "Mark as cooked" : "Subtract from pantry") } }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled((changes.isEmpty && !isPlanned) || model.isSaving || !connectivity.isOnline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.paper)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .announces(model.didFail ? String(localized: "Couldn't save it. Try again.") : nil)
    }

    private func save() {
        Task {
            guard let saved = await model.save(variant, in: pantry, plan: plan) else { return }
            dismiss()
            if saved.count > 0 {
                let subtracted = String(localized: "Subtracted \(saved.count) items")
                let text = saved.isUnmarked
                    ? "\(subtracted). " + String(localized: "The planned meal couldn't be marked as cooked.") : subtracted
                toasts.show(text, actionTitle: String(localized: "Undo")) { undo(saved) }
            } else if saved.planned != nil {
                toasts.show(String(localized: "Marked as cooked"), actionTitle: String(localized: "Undo")) { undo(saved) }
            } else {
                toasts.show(String(localized: "Someone used these already"), actionTitle: String(localized: "OK")) {}
            }
        }
    }

    private func undo(_ saved: CookedModel.Outcome, isKnown: Bool = true) {
        Task {
            guard let left = await saved.undone(in: pantry, plan, isKnown: isKnown) else { return }
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) { undo(left, isKnown: isKnown) }
        }
    }
}

extension PantryModel {
    /// Takes a batch back, also after the sheet that sent it is gone.
    func takeBack(_ batch: UUID, isKnown: Bool = true, toasts: ToastCenter) async {
        if await !undo(batch, isKnown: isKnown) {
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) {
                Task { await self.takeBack(batch, isKnown: isKnown, toasts: toasts) }
            }
        }
    }
}

private struct CookedRow: View {
    let ingredient: Ingredient
    let stock: IngredientStock
    let isSkipped: Bool
    let toggle: () -> Void

    private var canBeSkipped: Bool { isSkipped || !stock.uses.isEmpty }
    private var isOn: Bool { !stock.uses.isEmpty }

    var body: some View {
        if canBeSkipped {
            Button(action: toggle) { content }
                .buttonStyle(.plain)
                .accessibilityRepresentation { Toggle(isOn: Binding { isOn } set: { _ in toggle() }) { Text(verbatim: spoken) } }
        } else {
            content.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: spoken))
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: isOn ? "checkmark.circle.fill" : canBeSkipped ? "circle" : "minus.circle")
                .foregroundStyle(isOn ? Color.accentColor : .inkSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(ingredient.name).font(.headline).foregroundStyle(isOn ? Color.ink : .inkSecondary)
                // By position: two packs can give the same line.
                ForEach(Array(lines.enumerated()), id: \.offset) {
                    Text($0.element).font(.subheadline).monospacedDigit().foregroundStyle(Color.inkSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var lines: [String] {
        if isSkipped { return [String(localized: "Skipped")] }
        if !stock.uses.isEmpty {
            return stock.uses.map(\.shown).map { use in
                use.left.isOut ? String(localized: "−\(use.amount.text) → out") : String(localized: "−\(use.amount.text) → \(use.left.text) left")
            }
        }
        if stock.isRough { return [String(localized: "Tracked roughly, so nothing is subtracted")] }
        if let available = stock.available { return [String(localized: "Can't tell how much of \(available.text) this is")] }
        if RecipeStock.isWater(ingredient.name) { return [] }
        if stock.state == .have {
            return [ingredient.quantity == nil
                ? String(localized: "To taste, so nothing is subtracted") : String(localized: "Too little to subtract")]
        }
        return [String(localized: "Not in the pantry")]
    }

    private var spoken: String {
        guard !stock.uses.isEmpty else { return ([ingredient.name] + lines).joined(separator: ", ") }
        let uses = stock.uses.map(\.shown).map { use in
            use.left.isOut
                ? String(localized: "takes \(use.amount.spoken), then it's out")
                : String(localized: "takes \(use.amount.spoken), leaves \(use.left.spoken)")
        }
        return ([ingredient.name] + uses).joined(separator: ", ")
    }
}
