import SwiftUI

/// Puts a saved recipe in the plan, for a dish that is there or for someone who gets their own: every variant, favourites
/// first. The rest of the meal stays.
struct PickRecipeSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    enum Target {
        /// In place of this one, as it was when the sheet opened, for the same people.
        case dish(PlannedMeal)
        case person(UUID)
    }

    let place: MealPlace
    let target: Target
    /// Not after Cancel.
    var onDone: (PlanModel.Saved) -> Void = { _ in }

    /// The dishes when the sheet opened: someone else's change stays.
    @State private var seen: [PlannedMeal.ID]?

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

    /// Nil for everyone, also when the dish isn't there any more.
    private var eaters: Set<UUID>? {
        switch target {
        case .dish(let dish): plan.table(at: place)?.eaters(of: dish.id)
        case .person(let person): [person]
        }
    }

    /// What everyone's portions come to. The server works it out again, with what only it knows.
    private var servings: Int { household.household?.servings(for: eaters) ?? max(eaters?.count ?? 1, 1) }

    private var options: [Option] { options(recipes.search(search)) }

    private func options(_ list: [Recipe]) -> [Option] {
        Option.all(of: list, eatenBy: eaters, in: household.household)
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
            .navigationTitle(Text(verbatim: place.title))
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
        .onAppear { if seen == nil { seen = plan.dishes(at: place).map(\.id) } }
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
                    RecipeStock(option.variant.current.content.scaled(to: servings).ingredients, in: $0)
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
            let saved = await plan.change(
                place, dishes: seen ?? [], seen: option.check.planQuestion, question: { now().check.planQuestion },
                isThere: { table in
                    switch target {
                    case .dish(let dish):
                        table.dishes.contains { $0.isShared == dish.isShared && $0.forPeople == dish.forPeople && $0.variantID == option.variant.id && $0.servings == nil }
                    case .person(let person): table.dish(of: person)?.variantID == option.variant.id
                    }
                }
            ) { table in
                switch target {
                case .dish(let dish): table.replacing(dish.id, with: option.variant.id)
                case .person(let person): table.giving(.recipe(option.variant.id), to: person)
                }
            }
            switch saved {
            case .failed: didFail = true
            case .asks: risky = now()
            case .all, .notAll:
                dismiss()
                onDone(saved)
            }
            isSaving = false
        }
    }
}
