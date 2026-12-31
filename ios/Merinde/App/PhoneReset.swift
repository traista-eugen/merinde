import Foundation

/// Clears what the app shows and keeps when a person or their household goes. The reminders clear themselves
/// separately, as that takes a moment.
@MainActor
struct PhoneReset {
    let auth: AuthModel
    let household: HouseholdModel
    let recipes: RecipesModel
    let pantry: PantryModel
    let plan: PlanModel
    let shoppingList: ShoppingListModel
    let calories: CalorieGoalModel
    let kitchen: CookingModel
    let receipts: ReceiptsModel
    let prices: PricesModel
    let toasts: ToastCenter

    func signedOut() {
        household.reset()
        recipes.reset()
        pantry.reset()
        plan.reset()
        calories.reset()
        kitchen.reset()
        prices.reset()
        // Ticks and receipts that weren't sent wait on the phone, unless the person chose to go.
        if auth.choseSignOut {
            shoppingList.reset()
            receipts.reset()
        } else {
            shoppingList.pause()
            receipts.pause()
        }
        toasts.dismiss()
    }

    /// Left or removed: what belongs to the old household goes from the phone. The calorie goal is the person's own, so it
    /// stays.
    func leftHousehold() {
        recipes.reset()
        pantry.reset()
        plan.reset()
        shoppingList.reset()
        kitchen.reset()
        receipts.reset()
        prices.reset()
        // Its Undo is for the old household.
        toasts.dismiss()
    }
}
