import SwiftUI

struct MainTabView: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(CookingModel.self) private var kitchen
    @Environment(ReceiptsModel.self) private var receipts
    @Environment(PhotosModel.self) private var photos
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.liveUpdates) private var live
    @SceneStorage("selectedTab") private var selection = AppTab.launchDefault

    /// Nil until the plan, its recipes, the usual times and what is on the stove are known, so no reminder goes because of a slow connection.
    private var toStart: [MealToStart]? {
        guard plan.state == .loaded, recipes.state == .loaded, kitchen.owner != nil, let home = household.household else { return nil }
        return plan.toStart(recipes, in: home, cooking: kitchen.cooking)
    }

    var body: some View {
        TabView(selection: $selection) {
            PlanView().cookingBar().tabItem { label(.plan) }.tag(AppTab.plan)
            RecipesView().cookingBar().tabItem { label(.recipes) }.tag(AppTab.recipes)
            ShoppingListView().cookingBar().tabItem { label(.list) }.tag(AppTab.list)
            PantryView().cookingBar().tabItem { label(.pantry) }.tag(AppTab.pantry)
            SpendingView().cookingBar().tabItem { label(.spending) }.tag(AppTab.spending)
        }
        .toastOverlay()
        .receiptsOnTabs($selection)
        .environment(\.selectedTab, $selection)
        .task(id: household.household?.currentUserID) {
            guard let user = household.household?.currentUserID else { return }
            await reminders.start(for: user)
        }
        .onChange(of: household.household.map { CookingModel.Owner(user: $0.currentUserID, household: $0.id) }, initial: true) { _, owner in
            if let owner { kitchen.resume(for: owner) }
        }
        .modifier(CookingOverTabs())
        .task(id: Timers(isKnown: kitchen.owner != nil, all: kitchen.cooking?.reminders ?? [])) {
            if kitchen.owner != nil { await reminders.timersChanged(kitchen.cooking?.reminders ?? []) }
        }
        .onChange(of: household.household == nil ? nil : kitchen.asked, initial: true) { Task { await cookFromReminder() } }
        .onChange(of: household.household?.id, initial: true) {
            if let home = household.household {
                shoppingList.start(for: home)
                photos.start(for: PhotosModel.Owner(user: home.currentUserID, household: home.id))
            }
        }
        .onChange(of: connectivity.isOnline) { _, isOnline in
            if isOnline {
                Task { await shoppingList.load() }
                Task { await photos.sendNow() }
            }
        }
        // On opening the app and coming back to it, so the reminders fit what others changed.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            Task { await photos.sendNow() }
            async let meals: Void = plan.load()
            async let list: Void = shoppingList.load()
            // Someone may have added an allergy meanwhile.
            async let members: Void = household.load()
            async let checks = recipes.load()
            async let goal: Void = calories.load()
            await pantry.load()
            _ = await (meals, list, members, checks, goal)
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
                if tables.contains(.receipts) { await receipts.load() }
                if !tables.isDisjoint(with: LiveTable.ofPlan) { await plan.load() }
                // Changed on another phone of theirs, that only says the plan.
                if tables.contains(.plan) { await calories.load() }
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
        // Photos that someone deleted go from this phone too.
        .task(id: recipes.state == .loaded ? recipes.photos : nil) {
            if recipes.state == .loaded { await photos.keepOnly(recipes.photos) }
        }
        .task(id: toStart) {
            if let toStart { await reminders.startsChanged(toStart) }
        }
        // Once the app shows: a stack doesn't push what is set while it still comes back from the background.
        .onChange(of: scenePhase == .active ? reminders.opened : nil, initial: true) { _, destination in
            // Where it leads is under the cooking screen.
            if destination != nil, destination != .cooking, kitchen.isShown { kitchen.putAside() }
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
            case .cook(let id):
                selection = .plan
                kitchen.ask(for: id)
            case .cooking: Task { await kitchen.comeBackOverSheets() }
            case nil: return
            }
            reminders.opened = nil
        }
        .onAppear {
            household.connect(recipes, plan)
            calories.onChanged = { await plan.load() }
            photos.onCover = { recipes.show(coverPhoto: $0, at: $1) }
            photos.onSteps = { photos, variant in if !recipes.show(photos, on: variant) { await recipes.load() } }
            photos.onCaption = { recipes.show(caption: $0, of: $1) }
            photos.onDeleted = { recipes.forget(photo: $0) }
            photos.onOutdated = { await recipes.load() }
            photos.onDropped = { place in
                let isVariant = if case .variant(_, let recipe) = place { recipes.recipe(recipe) != nil } else { false }
                let message = isVariant
                    ? String(localized: "That variant was deleted, so your photo wasn't added") : String(localized: "That recipe was deleted, so your photo wasn't added")
                toasts.show(message, actionTitle: String(localized: "OK")) {}
            }
            photos.isThere = { recipes.state != .loaded || recipes.has($0) }
            shoppingList.onTicksSaved = { await pantry.load() }
            plan.reloadRecipes = { await recipes.load() }
            plan.knowsRecipe = { recipes.recipe(ofVariant: $0) != nil }
            plan.onFinished = { outcome in
                guard let message = plan.message(for: outcome, isShown: selection == .plan) else { return }
                if message.opensPlan { offerPlan(message.text) } else { toasts.show(message.text, actionTitle: String(localized: "OK")) {} }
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

    /// The meal of a reminder's "Start cooking", once the plan and the recipes are here.
    private func cookFromReminder() async {
        guard kitchen.asked != nil, household.household != nil else { return }
        async let meals: Void = { if plan.state != .loaded { await plan.load() } }()
        async let all: Void = { if recipes.state != .loaded { await recipes.load() } }()
        _ = await (meals, all)
        guard let id = kitchen.takeAsked(), let home = household.household else { return }
        // Now, and not when the internet is back and they are doing something else.
        if case .failed(let message) = plan.state { return toasts.show(message, actionTitle: String(localized: "OK")) {} }
        if case .failed(let message) = recipes.state { return toasts.show(message, actionTitle: String(localized: "OK")) {} }
        // It isn't in the plan any more, which shows now.
        guard let dish = plan.meals.first(where: { $0.id == id }) else { return }
        // Cooked by someone since, or without its recipe: then the plan says so.
        guard !dish.isCooked, let id = dish.variantID, let recipe = recipes.recipe(ofVariant: id),
            let variant = recipe.variants.first(where: { $0.id == id })
        else { return plan.opensMeal = dish.id }
        // Under a sheet that is still open, nobody would see it.
        if !kitchen.isShown { await UIApplication.shared.closeSheets() }
        kitchen.begin(Cooking(recipe, variant, for: plan.opened(dish, variant), recipes, plan, in: home, now: kitchen.now))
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

    private struct Timers: Equatable {
        let isKnown: Bool
        let all: [CookingTimer]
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

extension UIApplication {
    /// Whatever is open over the tabs.
    func closeSheets() async {
        let windows = connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        for root in windows.compactMap(\.rootViewController) where root.presentedViewController != nil {
            await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
        }
    }
}
