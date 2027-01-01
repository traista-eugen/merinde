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
    let photos: PhotosModel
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
        // Ticks, receipts and photos that weren't sent wait on the phone, unless the person chose to go.
        if auth.choseSignOut {
            shoppingList.reset()
            receipts.reset()
            photos.reset()
        } else {
            shoppingList.pause()
            receipts.pause()
            photos.pause()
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
        photos.reset()
        prices.reset()
        // Its Undo is for the old household.
        toasts.dismiss()
    }
}
