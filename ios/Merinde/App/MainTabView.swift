import SwiftUI

struct MainTabView: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("selectedTab") private var selection = AppTab.launchDefault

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
        // On opening the app and coming back to it, so the reminders fit what others changed.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await pantry.load()
            await reminders.refresh()
        }
        .task(id: PantrySnapshot(isLoaded: pantry.state == .loaded, items: pantry.items)) {
            if pantry.state == .loaded { await reminders.pantryChanged(pantry.items) }
        }
        .onChange(of: reminders.opened, initial: true) { _, destination in
            switch destination {
            case .useSoon:
                selection = .pantry
                pantry.path = [.useSoon]
            case .plan: selection = .plan
            case nil: return
            }
            reminders.opened = nil
        }
        .onAppear {
            recipes.onFinishedAway = { job in
                toasts.show(message(for: job), actionTitle: String(localized: "Open")) {
                    selection = .recipes
                    recipes.path = [.job(job.id)]
                }
            }
            recipes.onChangeFinishedAway = { recipe, change in
                toasts.show(message(for: change, of: recipe), actionTitle: String(localized: "Open")) {
                    selection = .recipes
                    recipes.path = [.recipe(recipe.id)]
                }
            }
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

    private struct PantrySnapshot: Equatable {
        let isLoaded: Bool
        let items: [PantryItem]
    }
}
