import SwiftUI

struct RootView: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(RemindersModel.self) private var reminders
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        switch auth.state {
        case .loading:
            progress
        case .signedOut:
            SignInView()
                .onAppear {
                    household.reset()
                    recipes.reset()
                    pantry.reset()
                    plan.reset()
                    // Ticks that weren't sent wait on the phone, unless the person chose to go.
                    if auth.choseSignOut { shoppingList.reset() } else { shoppingList.pause() }
                    toasts.dismiss()
                    Task { await reminders.reset() }
                }
        case .signedIn(let user):
            signedIn
                // Reads the household when someone signs in, and again if a different person does.
                .task(id: user.id) {
                    household.restore(for: user.id)
                    await household.load()
                }
        }
    }

    @ViewBuilder
    private var signedIn: some View {
        switch household.state {
        case .loading:
            progress
        case .none:
            HouseholdSetupView()
                // Left or removed: what belongs to the old household goes from the phone.
                .onAppear {
                    recipes.reset()
                    pantry.reset()
                    plan.reset()
                    shoppingList.reset()
                    Task { await reminders.reset() }
                }
        case .member:
            MainTabView()
        case .failed(let message):
            VStack(spacing: 16) {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.beet)
                    .multilineTextAlignment(.center)
                Button("Try again") { Task { await household.retry() } }
                    .buttonStyle(.borderedProminent)
                Button("Sign out", role: .destructive) { auth.signOut() }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
        }
    }

    private var progress: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
    }
}
