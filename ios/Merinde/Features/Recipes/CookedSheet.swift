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

    /// Sent last, maybe with a lost answer. The same again is safe; something else first takes it back.
    @ObservationIgnored private var sent: (batch: UUID, changes: [PantryChange])?

    init(_ content: RecipeContent, servings: Int) {
        self.content = content
        self.servings = servings
    }

    var ingredients: [Ingredient] { content.scaled(to: servings).ingredients }

    func stock(in items: [PantryItem]) -> RecipeStock {
        RecipeStock(ingredients, in: PantryIndex(items), leavingOut: skipped)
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

    /// The batch for Undo and how many foods it changed, or nil when it couldn't be saved.
    func save(_ changes: [PantryChange], in pantry: PantryModel, household: UUID) async -> (batch: UUID, count: Int)? {
        guard !isSaving else { return nil }
        (isSaving, didFail) = (true, false)
        defer { isSaving = false }
        do {
            if let sent, sent.changes != changes {
                try await pantry.service.undo(batch: sent.batch)
                self.sent = nil
            }
            let batch = sent?.batch ?? UUID()
            sent = (batch, changes)
            return (batch, try await pantry.apply(changes, batch: batch, household: household))
        } catch {
            didFail = true
            return nil
        }
    }
}

/// Subtracts what was cooked from the pantry
/// ([Cooked it](../../../../docs/design/recipes.md#cooked-it-sheet-medium)).
struct CookedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts

    @State private var model: CookedModel

    private let variant: RecipeVariant.ID

    init(variant: RecipeVariant, servings: Int) {
        self.variant = variant.id
        _model = State(initialValue: CookedModel(variant.current.content, servings: servings))
    }

    var body: some View {
        let stock = model.stock(in: pantry.items)
        let changes = CookedModel.changes(stock)
        NavigationStack {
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
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("Cooked it")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.isSaving) } }
            .safeAreaInset(edge: .bottom) { action(changes) }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.isSaving)
        // Someone may have cooked since the recipe was opened.
        .task { await pantry.load() }
    }

    private func action(_ changes: [PantryChange]) -> some View {
        VStack(spacing: 8) {
            if model.didFail {
                Label("Couldn't save it. Try again.", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
            Button { save(changes) } label: {
                Group { if model.isSaving { ProgressView() } else { Text("Subtract from pantry") } }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(changes.isEmpty || model.isSaving || !connectivity.isOnline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.paper)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func save(_ changes: [PantryChange]) {
        guard let household = household.household else { return }
        Task {
            guard let saved = await model.save(changes, in: pantry, household: household.id) else { return }
            dismiss()
            guard saved.count > 0 else {
                return toasts.show(String(localized: "Someone used these already"), actionTitle: String(localized: "OK")) {}
            }
            let planned = await plan.cooked(variant)
            toasts.show(String(localized: "Subtracted \(saved.count) items"), actionTitle: String(localized: "Undo")) {
                Task {
                    await pantry.undoCooking(saved.batch, toasts: toasts)
                    if let planned { await plan.setCooked(false, planned) }
                }
            }
        }
    }
}

private extension PantryModel {
    func undoCooking(_ batch: UUID, toasts: ToastCenter) async {
        if await !undo(batch) {
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) {
                Task { await self.undoCooking(batch, toasts: toasts) }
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
                ForEach(lines, id: \.self) {
                    Text($0).font(.subheadline).monospacedDigit().foregroundStyle(Color.inkSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var lines: [String] {
        if isSkipped { return [String(localized: "Skipped")] }
        if !stock.uses.isEmpty {
            return stock.uses.map { use in
                use.left.isOut ? String(localized: "−\(use.amount.text) → out") : String(localized: "−\(use.amount.text) → \(use.left.text) left")
            }
        }
        if stock.isRough { return [String(localized: "Tracked roughly, so nothing is subtracted")] }
        if let available = stock.available { return [String(localized: "Can't tell how much of \(available.text) this is")] }
        return [String(localized: "Not in the pantry")]
    }

    private var spoken: String {
        guard !stock.uses.isEmpty else { return ([ingredient.name] + lines).joined(separator: ", ") }
        let uses = stock.uses.map { use in
            use.left.isOut
                ? String(localized: "takes \(use.amount.spoken), then it's out")
                : String(localized: "takes \(use.amount.spoken), leaves \(use.left.spoken)")
        }
        return ([ingredient.name] + uses).joined(separator: ", ")
    }
}
