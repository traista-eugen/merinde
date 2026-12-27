import SwiftUI

struct MainTabView: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(ToastCenter.self) private var toasts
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
        .onAppear {
            recipes.onFinishedAway = { job in
                toasts.show(message(for: job), actionTitle: String(localized: "Open")) {
                    selection = .recipes
                    recipes.path = [.job(job.id)]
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

    private func label(_ tab: AppTab) -> some View {
        Label(tab.title, systemImage: tab.systemImage)
    }
}
