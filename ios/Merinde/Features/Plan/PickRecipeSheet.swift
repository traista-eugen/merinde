import SwiftUI

/// Puts a saved recipe in place of a planned meal: every variant, favourites first.
struct PickRecipeSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    /// As it was when the sheet opened.
    let slot: MealSlot

    @State private var search = ""
    @State private var isSaving = false
    @State private var didFail = false
    /// Picked, though it isn't surely safe for everyone who eats.
    @State private var risky: Option?

    struct Option: Identifiable {
        let recipe: Recipe
        let variant: RecipeVariant
        let check: AllergyCheck
        var id: RecipeVariant.ID { variant.id }

        /// Every variant, favourites first, checked for those who eat the meal.
        static func all(of recipes: [Recipe], eatenBy eaters: Set<UUID>?, in household: HouseholdInfo?) -> [Option] {
            let all = recipes.flatMap { recipe in
                recipe.variants.map { Option(recipe: recipe, variant: $0, check: AllergyCheck($0.current.checks, eaters: eaters, in: household)) }
            }
            return all.filter(\.variant.isFavourite) + all.filter { !$0.variant.isFavourite }
        }
    }

    private var eating: [AllergyCheck.Person] {
        let people = household.household?.people ?? []
        return plan.eaters(without: plan.current(slot).leftOut).map { eaters in people.filter { eaters.contains($0.id) } } ?? people
    }

    private var options: [Option] { options(recipes.search(search)) }

    private func options(_ list: [Recipe]) -> [Option] {
        Option.all(of: list, eatenBy: plan.eaters(without: plan.current(slot).leftOut), in: household.household)
    }

    var body: some View {
        let options = options
        let index = pantry.state == .loaded ? PantryIndex(pantry.items) : nil
        NavigationStack {
            List {
                if recipes.mayBeOutdated {
                    OutdatedAllergiesCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if didFail {
                    Label("Couldn't save the change", systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color.beet)
                        .listRowBackground(Color.card)
                }
                ForEach(options) { option in
                    Button { option.check.planQuestion == nil ? pick(option) : (risky = option) } label: { row(option, index) }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.card)
                }
            }
            .disabled(isSaving || !connectivity.isOnline)
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .overlay {
                if options.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("No recipes yet", systemImage: "book.closed")
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search recipes")
            .navigationTitle(Text(verbatim: slot.place.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Plan it anyway?", isPresented: .init(get: { risky != nil }, set: { if !$0 { risky = nil } }), presenting: risky) { option in
                Button("Cancel", role: .cancel) {}
                Button("Plan it anyway", role: .destructive) { pick(option) }
            } message: { option in
                Text(verbatim: option.check.planQuestion ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .task { await recipes.load() }
    }

    private func row(_ option: Option, _ index: PantryIndex?) -> some View {
        HStack(spacing: 12) {
            CoverTile(title: option.recipe.title, cover: option.recipe.cover)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: option.recipe.title).font(.headline).fontDesign(.serif).foregroundStyle(Color.ink)
                    if option.variant.isFavourite {
                        Image(systemName: "heart.fill").font(.footnote).foregroundStyle(Color.accentColor).accessibilityLabel("Favourite")
                    }
                }
                if option.recipe.variants.count > 1 {
                    Text(verbatim: option.variant.name).font(.footnote).foregroundStyle(Color.inkSecondary)
                }
                RecipePill(check: option.check, stock: index.map {
                    RecipeStock(option.variant.current.content.scaled(to: max(eating.count, 1)).ingredients, in: $0)
                })
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func pick(_ option: Option) {
        (isSaving, didFail) = (true, false)
        Task {
            let now = { options(recipes.recipe(option.recipe.id).map { [$0] } ?? []).first { $0.id == option.id } ?? option }
            switch await plan.set(seen: option.check.planQuestion, question: { now().check.planQuestion }, choice: {
                MealChoice(slot: plan.current(slot), variantID: option.variant.id, servings: max(eating.count, 1))
            }) {
            case .failed: didFail = true
            case .asks: risky = now()
            case .all, .notAll: dismiss()
            }
            isSaving = false
        }
    }
}
