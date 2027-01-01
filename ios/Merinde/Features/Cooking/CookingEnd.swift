import SwiftUI

/// All steps are done: what goes from the pantry, and "Cooked it"
/// ([The end](../../../../docs/design/cooking.md#the-end)).
struct CookingEnd: View {
    @Environment(CookingModel.self) private var kitchen
    @Environment(PlanModel.self) private var plan
    @Environment(PantryModel.self) private var pantry
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts

    @State private var changes = false

    let cooking: Cooking
    let warnings: CookingWarnings
    let onStop: () -> Void

    var body: some View {
        if let model = kitchen.cookedModel() { page(model) }
    }

    private func page(_ model: CookedModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Enjoy!").font(.largeTitle.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                    Text("\(cooking.title) · ready at \(ReadyByText.time(cooking.finishedAt ?? kitchen.now))")
                        .font(.subheadline)
                        .foregroundStyle(Color.inkSecondary)
                }
                // Now it is served.
                if warnings.isNew { warnings.cards } else { warnings.pills }
                OutdatedAllergiesCard()
                if let recipe = recipes.recipe(ofVariant: cooking.variant), let variant = recipe.variants.first(where: { $0.id == cooking.variant }) {
                    DishPhotoRow(recipe: recipe, variant: variant).modifier(CookingCard())
                }
                food(model)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                CloseCooking()
                Spacer()
                MoreCooking(onStop: onStop).disabled(model.isSaving)
            }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.paper)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons(model) }
        // Someone may have cooked or shopped meanwhile.
        .task { await pantry.load() }
        .sheet(isPresented: $changes) { CookedSheet(model, variant: cooking.variant, onSaved: finish) }
    }

    @ViewBuilder
    private func food(_ model: CookedModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From the pantry").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            switch pantry.state {
            case .loading: ProgressView().frame(maxWidth: .infinity, minHeight: 48)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).foregroundStyle(Color.ink)
                    Button("Try again") { Task { await pantry.load() } }.buttonStyle(.bordered)
                }
                .modifier(CookingCard())
            case .loaded:
                let taken = model.taken(in: pantry.items)
                if taken.isEmpty {
                    Text("Nothing in this recipe can be subtracted from your pantry.").foregroundStyle(Color.inkSecondary).modifier(CookingCard())
                } else {
                    VStack(spacing: 0) {
                        ForEach(taken) { food in
                            if food.id != taken[0].id { Divider().overlay(Color.hairline) }
                            FoodRow(food: food)
                        }
                    }
                    .padding(.horizontal, 16)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    private func buttons(_ model: CookedModel) -> some View {
        VStack(spacing: 8) {
            if model.didFail {
                Label("Couldn't save it. Try again.", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Color.beet)
            } else if !connectivity.isOnline {
                Label("Needs internet", systemImage: "wifi.slash").font(.footnote).foregroundStyle(Color.inkSecondary)
            }
            Button { save(model) } label: {
                Group { if model.isSaving { ProgressView() } else { Text("Cooked it") } }.font(.headline).frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(model.isSaving || model.isSaved || !connectivity.isOnline || pantry.state != .loaded)
            // Nothing was found that could change, and nothing was changed.
            if !model.taken(in: pantry.items).isEmpty || !model.skipped.isEmpty || model.servings != cooking.servings {
                Button { changes = true } label: { Text("Change amounts").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .font(.headline)
                    .disabled(model.isSaving)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.paper)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .announces(model.didFail ? String(localized: "Couldn't save it. Try again.") : nil)
    }

    private func save(_ model: CookedModel) {
        // The second tap on "Done" isn't one on this.
        guard kitchen.isSettled else { return }
        Task { if let saved = await model.save(cooking.variant, in: pantry, plan: plan) { finish(saved) } }
    }

    private func finish(_ saved: CookedModel.Outcome) {
        guard kitchen.end(cooking.id) else { return }
        saved.show(pantry, plan, toasts)
    }
}

/// "Chicken  1.6 kg → 0"
private struct FoodRow: View {
    let food: CookedModel.Food

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                name
                Spacer(minLength: 0)
                amounts
            }
            VStack(alignment: .leading, spacing: 2) {
                name
                amounts
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
        .frame(minHeight: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(food.name), \(food.left.isOut ? String(localized: "takes \(food.before.spoken), then it's out") : String(localized: "leaves \(food.left.spoken) of \(food.before.spoken)"))"))
    }

    private var name: some View { Text(verbatim: food.name).foregroundStyle(Color.ink) }
    private var amounts: some View {
        (Text(verbatim: "\(food.before.text) → ").foregroundStyle(Color.inkSecondary)
            + Text(verbatim: food.left.isOut ? "0" : food.left.text).bold().foregroundStyle(Color.ink))
            .font(.subheadline)
            .monospacedDigit()
    }
}
