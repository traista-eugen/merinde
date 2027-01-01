import Observation
import SwiftUI

/// What cooking a recipe takes out of the pantry, before and while it is saved.
@MainActor
@Observable
final class CookedModel {
    /// The recipe as written.
    let content: RecipeContent
    var servings: Int { didSet { if servings != oldValue { keep() } } }
    /// Positions of the ingredients the cook didn't take from the pantry.
    var skipped: Set<Int> = [] { didSet { if skipped != oldValue { keep() } } }
    private(set) var isSaving = false
    private(set) var didFail = false
    /// Done, for good: whoever still shows it can't subtract a second time.
    private(set) var isSaved = false

    /// Sent, and nobody knows whether it was saved: the answer got lost.
    fileprivate struct Sent: Codable, Equatable {
        struct Taken: Codable, Equatable {
            let item: PantryItem.ID
            let amount: PantryAmount
        }

        let batch: UUID
        let taken: [Taken]
        let servings: Int
        let skipped: Set<Int>
        /// The pantry it was worked out from. A newer one may have it subtracted already.
        let items: [PantryItem]

        var changes: [PantryChange] { taken.map { .cook($0.item, $0.amount) } }
    }

    private var sent: Sent?

    /// What has to be there after the app was closed: what was picked in "Change amounts", and what was sent, so that the
    /// same is sent again and nothing is taken twice.
    struct Kept: Codable, Equatable, Sendable {
        fileprivate let servings: Int
        fileprivate let skipped: Set<Int>
        fileprivate let sent: Sent?
        fileprivate let marking: PlannedMeal.ID?
    }

    /// Told about every change, and before anything is sent.
    @ObservationIgnored var onKeep: (Kept) -> Void = { _ in }

    private func keep() { onKeep(Kept(servings: servings, skipped: skipped, sent: sent, marking: marking)) }

    struct Outcome: Equatable {
        /// For Undo. Nil when nothing was subtracted.
        var batch: UUID?
        var count = 0
        /// Someone else had subtracted all of it before.
        var isUsed = false
        /// The planned meal that is marked as cooked now, or may be.
        var planned: PlannedMeal.ID?
        /// The food is subtracted, but the planned meal couldn't be marked.
        var isUnmarked = false
    }

    /// The meal to mark, when nobody knows whether that was saved.
    private var marking: PlannedMeal.ID?

    /// Whether saving marks a planned meal, also one that may be marked already, as the plan can show by now.
    func marksMeal(_ variant: RecipeVariant.ID, in plan: PlanModel) -> Bool {
        if marking != nil { return true }
        if let dish = plan.dish(for: target, variant) { return !dish.isCooked }
        // Only the server knows by now, so it is asked.
        if case .dish(let meal) = target { return plan.state != .loaded || meal.place.day < Day() }
        return false
    }

    private let target: CookedTarget

    init(_ content: RecipeContent, servings: Int, for target: CookedTarget, kept: Kept? = nil) {
        self.content = content
        self.target = target
        self.servings = kept?.servings ?? servings
        skipped = kept?.skipped ?? []
        (sent, marking) = (kept?.sent, kept?.marking)
    }

    /// The same one when it is tried again. Nil when there is none, or someone marked it already: then neither the servings
    /// nor Undo are about what they cooked.
    private func toMark(_ variant: RecipeVariant.ID, in plan: PlanModel) async throws -> PlannedMeal.ID? {
        if let marking { return marking }
        guard target != .nothing else { return nil }
        if plan.state != .loaded {
            await plan.load()
            guard plan.state == .loaded else { throw AIFailure.unavailable }
        }
        if let dish = plan.dish(for: target, variant) { return dish.isCooked ? nil : dish.id }
        // The plan is read from today on, so after midnight only the server knows last night's.
        if case .recipe(let day) = target, day >= Day() { return nil }
        return try await ask(variant, plan)
    }

    private func ask(_ variant: RecipeVariant.ID, _ plan: PlanModel) async throws -> PlannedMeal.ID? {
        guard let day = target.day, let dish = plan.dish(for: target, variant, in: try await plan.read(from: day)) else { return nil }
        return dish.isCooked ? nil : dish.id
    }

    var ingredients: [Ingredient] { content.scaled(to: servings).ingredients }

    func stock(in items: [PantryItem]) -> RecipeStock {
        RecipeStock(ingredients, in: PantryIndex(sent?.items ?? items), leavingOut: skipped)
    }

    /// One per food, also when two ingredients take from it.
    static func changes(_ stock: RecipeStock) -> [PantryChange] { taken(stock).map { .cook($0.item, $0.amount) } }

    fileprivate static func taken(_ stock: RecipeStock) -> [Sent.Taken] {
        var order: [PantryItem.ID] = []
        var amounts: [PantryItem.ID: (Double, PantryUnit)] = [:]
        for use in stock.ingredients.flatMap(\.uses) {
            guard case .quantity(let value, let unit) = use.amount else { continue }
            if amounts[use.item] == nil { order.append(use.item) }
            amounts[use.item] = ((amounts[use.item]?.0 ?? 0) + value, unit)
        }
        return order.map { Sent.Taken(item: $0, amount: .quantity(amounts[$0]!.0, amounts[$0]!.1)) }
    }

    /// A food in the pantry before and after, once also when two ingredients take from it.
    struct Food: Equatable, Identifiable {
        let id: PantryItem.ID
        let name: String
        let before: PantryAmount
        var left: PantryAmount
    }

    func taken(in items: [PantryItem]) -> [Food] {
        stock(in: items).ingredients.flatMap(\.uses).reduce(into: []) { foods, use in
            if let index = foods.firstIndex(where: { $0.id == use.item }) {
                foods[index].left = use.left
            } else if let item = (sent?.items ?? items).first(where: { $0.id == use.item }) {
                foods.append(Food(id: item.id, name: item.name, before: item.amount, left: use.left))
            }
        }
    }

    /// Nil when nothing could be saved, or it was before. Without anything to subtract, it only marks the planned meal.
    func save(_ variant: RecipeVariant.ID, in pantry: PantryModel, plan: PlanModel) async -> Outcome? {
        guard !isSaving, !isSaved else { return nil }
        (isSaving, didFail) = (true, false)
        defer { isSaving = false }
        do {
            // First, so that nothing is subtracted as long as nobody can say.
            let meal = try await toMark(variant, in: plan)
            var outcome = try await subtract(from: pantry)
            // Also when someone used the food already: the meal was eaten.
            do {
                if let meal { outcome.planned = try await mark(meal, variant, in: plan) }
            } catch {
                guard outcome.batch != nil else {
                    sent = nil
                    throw error
                }
                (outcome.isUnmarked, outcome.planned) = (true, marking)
            }
            // Only now, when both are done: closed in between, the app has to send the same again.
            (sent, marking) = (nil, nil)
            isSaved = true
            return outcome
        } catch {
            didFail = true
            keep()
            return nil
        }
    }

    private func mark(_ meal: PlannedMeal.ID, _ variant: RecipeVariant.ID, in plan: PlanModel) async throws -> PlannedMeal.ID? {
        marking = meal
        keep()
        do {
            try await plan.setCooked(true, servings: servings, meal)
            return meal
        } catch {
            // Refused or never sent is certain.
            if error.isRefusal || AIFailure(error) == .offline { marking = nil }
            // Someone took it out of the plan.
            if error.isRefusal { await plan.load() }
            if error.isRefusal(.gone) {
                // Or saved it again just now. Else there is nothing to mark. This throws when nobody can say.
                guard let now = try await ask(variant, plan), now != meal else { return nil }
                return try await mark(now, variant, in: plan)
            }
            throw error
        }
    }

    private func subtract(from pantry: PantryModel) async throws -> Outcome {
        if let sent, sent.servings != servings || sent.skipped != skipped {
            // Something else now. Take the first back, and count again from what is there then.
            try await pantry.service.undo(batch: sent.batch)
            guard await pantry.load() else { throw AIFailure.unavailable }
            self.sent = nil
            keep()
        }
        let before = sent
        let now = before ?? Sent(
            batch: UUID(), taken: Self.taken(stock(in: pantry.items)), servings: servings, skipped: skipped, items: pantry.items)
        guard !now.taken.isEmpty else { return Outcome() }
        sent = now
        keep()
        do {
            let count = try await pantry.apply(now.changes, batch: now.batch)
            return Outcome(batch: count > 0 ? now.batch : nil, count: count, isUsed: count == 0)
        } catch {
            // Refused or never sent is certain.
            if error.isRefusal { sent = nil } else if AIFailure(error) == .offline { sent = before }
            throw error
        }
    }

    /// The person leaves. What may have been saved without them knowing has to be taken back.
    func abandon() -> Outcome? {
        guard !isSaving, sent != nil || marking != nil else { return nil }
        defer { (sent, marking) = (nil, nil) }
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
    @Environment(RecipesModel.self) private var recipes

    @State private var model: CookedModel

    private let variant: RecipeVariant.ID
    /// Set when the model isn't the sheet's own: then what was sent waits there, and that is where it goes on.
    private let onSaved: ((CookedModel.Outcome) -> Void)?
    /// Opened from the recipe's page, about what is on the stove.
    private let endsCooking: Bool

    init(variant: RecipeVariant, servings: Int, for target: CookedTarget) {
        self.variant = variant.id
        _model = State(initialValue: CookedModel(variant.current.content, servings: servings, for: target))
        (onSaved, endsCooking) = (nil, false)
    }

    /// From the end of cooking mode, or for what is on the stove: the same is never subtracted twice.
    init(_ model: CookedModel, variant: RecipeVariant.ID, endsCooking: Bool = false, onSaved: @escaping (CookedModel.Outcome) -> Void) {
        self.variant = variant
        _model = State(initialValue: model)
        (self.onSaved, self.endsCooking) = (onSaved, endsCooking)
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(onSaved == nil || endsCooking ? "Cancel" : "Done") { dismiss() }.disabled(model.isSaving) } }
            .safeAreaInset(edge: .bottom) { if pantry.state == .loaded { action(changes) } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.isSaving)
        // Someone may have cooked since the recipe was opened.
        .task { await pantry.load() }
        .onDisappear {
            if onSaved == nil, let sent = model.abandon() { sent.undo(isKnown: false, pantry, plan, toasts) }
        }
    }

    private func rows(_ stock: RecipeStock, _ changes: [PantryChange]) -> some View {
        List {
            Section {
                Stepper(value: $model.servings, in: 1...max(RecipeRequest.servingsRange.upperBound, model.content.servings)) {
                    Text("Serves \(model.servings)").monospacedDigit()
                }
            } footer: {
                if endsCooking { Text("You're cooking this now. Saving ends cooking and its timers.") }
            }
            .listRowBackground(Color.card)
            // The end of cooking mode has one of its own.
            if onSaved == nil || endsCooking, let recipe = recipes.recipe(ofVariant: variant), let shown = recipe.variants.first(where: { $0.id == variant }) {
                Section { DishPhotoRow(recipe: recipe, variant: shown) }.listRowBackground(Color.card)
            }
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
            .disabled((changes.isEmpty && !isPlanned) || model.isSaving || model.isSaved || !connectivity.isOnline)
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
            if let onSaved { onSaved(saved) } else { saved.show(pantry, plan, toasts) }
        }
    }
}

extension CookedModel.Outcome {
    /// Says what was done, with Undo.
    @MainActor
    func show(_ pantry: PantryModel, _ plan: PlanModel, _ toasts: ToastCenter) {
        if count > 0 {
            let subtracted = String(localized: "Subtracted \(count) items")
            let text = isUnmarked
                ? "\(subtracted). " + String(localized: "The planned meal couldn't be marked as cooked.") : subtracted
            toasts.show(text, actionTitle: String(localized: "Undo")) { undo(pantry, plan, toasts) }
        } else if planned != nil {
            toasts.show(String(localized: "Marked as cooked"), actionTitle: String(localized: "Undo")) { undo(pantry, plan, toasts) }
        } else if isUsed {
            toasts.show(String(localized: "Someone used these already"), actionTitle: String(localized: "OK")) {}
        }
    }

    /// Goes on when nothing of the screen is there any more.
    @MainActor
    func undo(isKnown: Bool = true, _ pantry: PantryModel, _ plan: PlanModel, _ toasts: ToastCenter) {
        Task {
            guard let left = await undone(in: pantry, plan, isKnown: isKnown) else { return }
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) {
                left.undo(isKnown: isKnown, pantry, plan, toasts)
            }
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
