import SwiftUI

struct MainTabView: View {
    @SceneStorage("selectedTab") private var selection = AppTab.launchDefault

    var body: some View {
        TabView(selection: $selection) {
            PlanView().tabItem { label(.plan) }.tag(AppTab.plan)
            RecipesView().tabItem { label(.recipes) }.tag(AppTab.recipes)
            ShoppingListView().tabItem { label(.list) }.tag(AppTab.list)
            PantryView().tabItem { label(.pantry) }.tag(AppTab.pantry)
            SpendingView().tabItem { label(.spending) }.tag(AppTab.spending)
        }
    }

    private func label(_ tab: AppTab) -> some View {
        Label(tab.title, systemImage: tab.systemImage)
    }
}
