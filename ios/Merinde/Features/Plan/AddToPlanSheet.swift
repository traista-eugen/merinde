import SwiftUI

/// From a recipe: which meal to plan it for, with the variant on screen. For everyone but those left out of the recipe by
/// hand; whom another meal leaves out, and for how many it is, has nothing to do with this one.
struct AddToPlanSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.selectedTab) private var selectedTab
    @Environment(\.dismiss) private var dismiss

    let recipe: Recipe
    /// As it was when the sheet opened.
    let variant: RecipeVariant
    /// Those who were left out by hand count again.
    let onUndo: (Set<UUID>) -> Void

    @State private var place = MealPlace(day: Day(), meal: .dinner)
    /// For this meal only. Nil until it is changed: as many as the recipe shows.
    @State private var servings: Int?
    @State private var isSaving = false
    @State private var didFail = false

    /// With the newest checks.
    private var current: RecipeVariant {
        recipes.recipe(recipe.id)?.variants.first { $0.id == variant.id } ?? variant
    }

    var body: some View {
        let replaced = plan.dishes(at: place)
        let check = recipes.check(current, of: recipe.id, in: household.household)
        NavigationStack {
            List {
                if recipes.mayBeOutdated {
                    OutdatedAllergiesCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                Section {
                    MealPlacePicker(place: $place)
                    ServingsStepper(
                        written: current.current.content.servings,
                        count: Binding { servings ?? recipes.servings(of: current) } set: { servings = $0 })
                } footer: {
                    PlanningNotes(replaced: replaced, check: check, didFail: didFail)
                }
                .listRowBackground(Color.card)
                let away = check.notEating(in: household.household)
                if !away.isEmpty {
                    NotEatingRow(names: away.map(\.name)) {
                        onUndo(recipes.leftOut(of: recipe.id))
                        recipes.countEveryone(in: recipe.id)
                    }
                        .buttonStyle(.borderless)
                        .listRowBackground(Color.card)
                }
            }
            .disabled(isSaving)
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Add to plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button { save(replacing: replaced) } label: {
                    Text(check.planQuestion == nil ? "Add to plan" : "Plan it anyway").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isSaving || !connectivity.isOnline)
                .padding(16)
            }
        }
        .presentationDetents([.medium, .large])
        .task { await plan.load() }
    }

    private func save(replacing replaced: [PlannedMeal]) {
        let place = place, servings = servings ?? recipes.servings(of: current)
        let seen = recipes.check(current, of: recipe.id, in: household.household).planQuestion
        (isSaving, didFail) = (true, false)
        Task {
            switch await plan.add(
                recipe.id, variant, servings: servings, at: place, replacing: replaced.map(\.id), seen: seen, recipes, household) {
            case .failed: didFail = true
            // The sheet shows it now, above the button.
            case .asks: break
            case .notAll: dismiss()
            case .all:
                dismiss()
                toasts.show(String(localized: "Planned: \(place.title)"), actionTitle: String(localized: "Open")) {
                    plan.path = []
                    selectedTab.wrappedValue = .plan
                }
            }
            isSaving = false
        }
    }
}

/// Which day and meal to plan a recipe for.
struct MealPlacePicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var place: MealPlace

    var body: some View {
        let today = Day()
        row("Day") {
            Picker("Day", selection: Binding { place.day } set: { place = MealPlace(day: $0, meal: place.meal) }) {
                // With the day it is on, which may be after them.
                ForEach(Set((0..<7).map(today.adding(days:)) + [place.day]).sorted(), id: \.self) { Text(verbatim: $0.short).tag($0) }
            }
        }
        row("Meal") {
            Picker("Meal", selection: Binding { place.meal } set: { place = MealPlace(day: place.day, meal: $0) }) {
                ForEach(Meal.planned, id: \.self) { Text($0.title).tag($0) }
            }
        }
    }

    private func row(_ name: LocalizedStringKey, @ViewBuilder picker: () -> some View) -> some View {
        // A menu doesn't grow with a value of several lines, so very large it gets the whole width and stays on one.
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        return layout {
            Text(name).foregroundStyle(Color.ink).accessibilityHidden(true)
            if !isLarge { Spacer(minLength: 12) }
            picker().labelsHidden().dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What to know before a recipe goes into the plan: what it replaces, and whose allergy it breaks.
struct PlanningNotes: View {
    @Environment(RecipesModel.self) private var recipes

    /// The whole meal.
    let replaced: [PlannedMeal]
    let check: AllergyCheck
    let didFail: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !replaced.isEmpty {
                let titles = replaced.compactMap { $0.variantID.flatMap(recipes.recipe(ofVariant:))?.title }.map { String(localized: "“\($0)”") }.uniqued()
                Label(titles.isEmpty
                    ? String(localized: "Replaces what is planned") : String(localized: "Replaces \(titles.formatted(.list(type: .and)))"),
                    systemImage: "arrow.triangle.2.circlepath")
            }
            ForEach(check.notices.filter(\.isConflict), id: \.self) {
                Label("It breaks an allergy. \($0.text)", systemImage: "exclamationmark.triangle").foregroundStyle(Color.beet)
            }
            if let unsure = check.unsure {
                Label(unsure, systemImage: "exclamationmark.triangle").foregroundStyle(Color.saffron)
            }
            if didFail {
                Label("Couldn't save the change", systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
            }
        }
        .font(.footnote)
    }
}

extension PlanModel {
    /// Plans a recipe from its own page. Who is left out of it by hand is asked after the household is read, as `question`
    /// is: when someone has left, everyone counts.
    func add(
        _ recipe: Recipe.ID, _ variant: RecipeVariant, servings: Int, at place: MealPlace, replacing: [PlannedMeal.ID], timing: MealTiming? = nil,
        seen: String?, _ recipes: RecipesModel, _ household: HouseholdModel
    ) async -> Saved {
        await set(at: place, seen: seen, question: {
            let current = recipes.recipe(recipe)?.variants.first { $0.id == variant.id } ?? variant
            return recipes.check(current, of: recipe, in: household.household).planQuestion
        }, choice: {
            MealChoice(
                slot: MealSlot(place, replaces: replacing, leftOut: recipes.leftOut(of: recipe)), variantID: variant.id, servings: servings,
                timing: timing)
        })
    }
}
