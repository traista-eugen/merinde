import SwiftUI

struct RootView: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(RemindersModel.self) private var reminders
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(CookingModel.self) private var kitchen
    @Environment(LiveCooking.self) private var live
    @Environment(ReceiptsModel.self) private var receipts
    @Environment(PhotosModel.self) private var photos
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        switch auth.state {
        case .loading:
            progress
        case .signedOut:
            SignInView()
                .onAppear {
                    phone.signedOut()
                    Task {
                        await reminders.reset()
                        await live.end()
                    }
                }
        case .signedIn(let user):
            signedIn
                // Reads the household when someone signs in, and again if a different person does.
                .task(id: user.id) {
                    household.restore(for: user.id)
                    async let goal: Void = calories.load()
                    await household.load()
                    await goal
                }
        }
    }

    private var phone: PhoneReset {
        PhoneReset(auth: auth, household: household, recipes: recipes, pantry: pantry, plan: plan, shoppingList: shoppingList,
            calories: calories, kitchen: kitchen, receipts: receipts, photos: photos, toasts: toasts)
    }

    @ViewBuilder
    private var signedIn: some View {
        switch household.state {
        case .loading:
            progress
        case .none:
            HouseholdSetupView()
                .onAppear {
                    phone.leftHousehold()
                    Task {
                        await reminders.reset()
                        await live.end()
                    }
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
                SignOutButton()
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
