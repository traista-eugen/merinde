import SwiftUI

struct MainTabView: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.liveUpdates) private var live
    @SceneStorage("selectedTab") private var selection = AppTab.launchDefault

    /// Nil until the plan, its recipes and the usual times are known, so no reminder goes because of a slow connection.
    private var toStart: [MealToStart]? {
        guard plan.state == .loaded, recipes.state == .loaded, let home = household.household else { return nil }
        return plan.toStart(recipes, in: home)
    }

    var body: some View {
        TabView(selection: $selection) {
            PlanView().tabItem { label(.plan) }.tag(AppTab.plan)
            RecipesView().tabItem { label(.recipes) }.tag(AppTab.recipes)
            ShoppingListView().tabItem { label(.list) }.tag(AppTab.list)
            PantryView().tabItem { label(.pantry) }.tag(AppTab.pantry)
            SpendingView().tabItem { label(.spending) }.tag(AppTab.spending)
        }
        .toastOverlay()
        .environment(\.selectedTab, $selection)
        .task(id: household.household?.currentUserID) {
            guard let user = household.household?.currentUserID else { return }
            await reminders.start(for: user)
        }
        .onChange(of: household.household?.id, initial: true) {
            if let home = household.household { shoppingList.start(for: home) }
        }
        .onChange(of: connectivity.isOnline) { _, isOnline in
            if isOnline { Task { await shoppingList.load() } }
        }
        // On opening the app and coming back to it, so the reminders fit what others changed.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            async let meals: Void = plan.load()
            async let list: Void = shoppingList.load()
            // Someone may have added an allergy meanwhile.
            async let members: Void = household.load()
            async let checks = recipes.load()
            await pantry.load()
            _ = await (meals, list, members, checks)
            await reminders.refresh()
        }
        // What others change shows at once, while the app is open.
        .task(id: LiveID(isActive: scenePhase == .active, isOnline: connectivity.isOnline, household: household.household?.id)) {
            guard scenePhase == .active, connectivity.isOnline, let live, household.household != nil else { return }
            await live.follow { tables in
                if !tables.isDisjoint(with: [.household, .mealTimes]) { await household.load() }
                if tables.contains(.recipes) { await recipes.load() }
                if tables.contains(.list) { await shoppingList.load() }
                if tables.contains(.pantry) { await pantry.load() }
                if tables.contains(.plan) { await plan.load() }
            }
        }
        .onChange(of: household.storedAllergies) { _, stored in
            recipes.allergiesChanged()
            if stored != nil { Task { await recipes.load() } }
        }
        .onChange(of: household.ignoredInvite, initial: true) { _, isIgnored in
            guard isIgnored else { return }
            toasts.show(String(localized: "You already belong to a household."), actionTitle: String(localized: "OK")) {}
            household.saidInviteIsIgnored()
        }
        .task(id: PantrySnapshot(isLoaded: pantry.state == .loaded, items: pantry.items)) {
            if pantry.state == .loaded { await reminders.pantryChanged(pantry.items) }
        }
        .task(id: PlannedDays(isLoaded: plan.state == .loaded, days: Set(plan.meals.map(\.place.day)))) {
            if plan.state == .loaded { await reminders.planChanged(Set(plan.meals.map(\.place.day))) }
        }
        .task(id: toStart) {
            if let toStart { await reminders.startsChanged(toStart) }
        }
        // Once the app shows: a stack doesn't push what is set while it still comes back from the background.
        .onChange(of: scenePhase == .active ? reminders.opened : nil, initial: true) { _, destination in
            switch destination {
            case .useSoon:
                selection = .pantry
                pantry.path = [.useSoon]
            case .plan(let foods):
                selection = .plan
                plan.path = []
                if !foods.isEmpty { plan.start(with: foods) }
            case .meal(let id):
                selection = .plan
                plan.opensMeal = id
            case nil: return
            }
            reminders.opened = nil
        }
        .onAppear {
            household.connect(recipes, plan)
            shoppingList.onTicksSaved = { await pantry.load() }
            plan.reloadRecipes = { await recipes.load() }
            plan.knowsRecipe = { recipes.recipe(ofVariant: $0) != nil }
            plan.onFinished = { outcome in
                if outcome.failure != nil {
                    let isPartial = !outcome.result.planned.isEmpty
                    if selection != .plan {
                        offerPlan(isPartial ? String(localized: "Not all meals are planned") : String(localized: "Couldn't plan your meals"))
                    }
                } else if let text = outcome.result.staysText {
                    toasts.show(text, actionTitle: String(localized: "OK")) {}
                } else if selection != .plan {
                    let isPartial = !outcome.result.failed.isEmpty || !outcome.result.tooMany.isEmpty
                    offerPlan(!outcome.result.blocked.isEmpty ? String(localized: "Not all meals are planned: allergy warning")
                        : isPartial ? String(localized: "Not all meals are planned") : String(localized: "Your plan is ready"))
                }
            }
            recipes.onFinishedAway = { job in
                toasts.show(message(for: job), actionTitle: String(localized: "Open")) {
                    selection = .recipes
                    recipes.path = [.job(job.id)]
                }
            }
            recipes.onFinishedHere = { AccessibilityNotification.Announcement(message(for: $0)).post() }
            recipes.onChangeFinishedAway = { recipe, change in
                toasts.show(message(for: change, of: recipe), actionTitle: String(localized: "Open")) {
                    selection = .recipes
                    recipes.path = [.recipe(recipe.id)]
                }
            }
        }
    }

    private func offerPlan(_ message: String) {
        toasts.show(message, actionTitle: String(localized: "Open")) {
            selection = .plan
            plan.path = []
        }
    }

    private func message(for job: RecipeJob) -> String {
        switch job.status {
        case .done(let result) where result.saved == nil: String(localized: "Not saved: allergy warning")
        case .done(let result): String(localized: "“\(result.title)” is ready")
        case .failed(let failure): failure.title
        case .writing: ""
        }
    }

    private func message(for change: RecipeChange, of recipe: Recipe) -> String {
        switch change.status {
        case .updated: String(localized: "“\(recipe.title)” is updated")
        case .added(let variant): String(localized: "“\(variant.name)” is ready")
        case .conflict: String(localized: "Not saved: allergy warning")
        case .failed, .running: String(localized: "Couldn't update “\(recipe.title)”")
        }
    }

    private func label(_ tab: AppTab) -> some View {
        Label(tab.title, systemImage: tab.systemImage)
    }

    /// Listens again at once when the phone is back online.
    private struct LiveID: Equatable {
        let isActive: Bool
        let isOnline: Bool
        let household: UUID?
    }

    private struct PlannedDays: Equatable {
        let isLoaded: Bool
        let days: Set<Day>
    }

    private struct PantrySnapshot: Equatable {
        let isLoaded: Bool
        let items: [PantryItem]
    }
}
