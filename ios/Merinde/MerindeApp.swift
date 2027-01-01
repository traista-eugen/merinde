import SwiftUI
import UserNotifications

@main
struct MerindeApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var auth: AuthModel?
    @State private var household: HouseholdModel?
    @State private var recipes: RecipesModel?
    @State private var pantry: PantryModel?
    @State private var plan: PlanModel?
    @State private var list: ShoppingListModel?
    @State private var calories: CalorieGoalModel?
    @State private var kitchen: CookingModel?
    @State private var receipts: ReceiptsModel?
    @State private var photos: PhotosModel?
    @State private var connectivity = Connectivity()
    @State private var toasts = ToastCenter()
    private let cookingOutside = LiveCooking(SystemActivities())
    private var live: (any LiveUpdates)?

    init() {
        #if DEBUG
        if let sample = SampleMode.current {
            let store = PhoneStore(name: "Sample")
            _auth = State(initialValue: AuthModel(service: PreviewAuthService(signedIn: sample != .signedOut)))
            let samplesHousehold = PreviewHouseholdService(hasHousehold: sample != .noHousehold), samplesGoal = PreviewCalorieGoalService()
            _household = State(initialValue: HouseholdModel(service: samplesHousehold, store: store))
            _calories = State(initialValue: CalorieGoalModel(service: samplesGoal))
            // `-sampleOffline YES` opens what the last start kept on the phone.
            _connectivity = State(initialValue: Connectivity(fixed: !UserDefaults.standard.bool(forKey: "sampleOffline")))
            let samplesPantry = PreviewPantryService(empty: sample == .noHousehold)
            let samplesList = PreviewShoppingListService(empty: sample == .noHousehold, pantry: samplesPantry)
            let samples = PreviewRecipeService(empty: sample == .noHousehold)
            _recipes = State(initialValue: RecipesModel(service: samples))
            _plan = State(initialValue: PlanModel(service: PreviewPlanService(recipes: samples, household: samplesHousehold, goal: samplesGoal)))
            _pantry = State(initialValue: PantryModel(service: samplesPantry))
            _list = State(initialValue: ShoppingListModel(service: samplesList, store: store))
            let samplesKitchen = CookingModel(store: store)
            _kitchen = State(initialValue: samplesKitchen)
            answerButtons(samplesKitchen)
            _receipts = State(initialValue: ReceiptsModel(service: PreviewReceiptService(empty: sample == .noHousehold), store: store))
            _photos = State(initialValue: PhotosModel(service: PreviewPhotoService(recipes: samples), store: PreviewPhotoService.store()))
            live = PreviewLiveUpdates(list: samplesList)
            return
        }
        #endif
        if let config = AppConfig.current {
            let api = APIClient(server: config.server, session: Session(store: KeychainAccountStore()))
            _auth = State(initialValue: AuthModel(service: APIAuthService(client: api)))
            let household = HouseholdModel(service: APIHouseholdService(client: api), store: PhoneStore())
            // Someone took this person out of it, or they left on another phone.
            api.session.onNoHousehold = { Task { @MainActor in await household.checkHousehold() } }
            _household = State(initialValue: household)
            _recipes = State(initialValue: RecipesModel(service: APIRecipeService(client: api)))
            _pantry = State(initialValue: PantryModel(service: APIPantryService(client: api)))
            _plan = State(initialValue: PlanModel(service: APIPlanService(client: api)))
            _list = State(initialValue: ShoppingListModel(service: APIShoppingListService(client: api), store: PhoneStore()))
            _calories = State(initialValue: CalorieGoalModel(service: APICalorieGoalService(client: api)))
            let kitchen = CookingModel(store: PhoneStore())
            _kitchen = State(initialValue: kitchen)
            answerButtons(kitchen)
            _receipts = State(initialValue: ReceiptsModel(service: APIReceiptService(client: api), store: PhoneStore()))
            _photos = State(initialValue: PhotosModel(service: APIPhotoService(client: api), store: PhoneStore(name: "Photos")))
            live = EventStream(client: api)
        }
    }

    /// Those outside the app. iOS starts it unseen for one, without any of its screens.
    private func answerButtons(_ kitchen: CookingModel) {
        CookingButtons.press = { [cookingOutside, _appDelegate] button, cooking in
            await cookingOutside.press(button, cooking, kitchen, _appDelegate.wrappedValue.reminders)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let auth, let household, let recipes, let pantry, let plan, let list, let calories, let kitchen, let receipts, let photos {
                RootView()
                    .environment(auth)
                    .environment(household)
                    .environment(recipes)
                    .environment(pantry)
                    .environment(plan)
                    .environment(list)
                    .environment(calories)
                    .environment(kitchen)
                    .environment(cookingOutside)
                    .environment(receipts)
                    .environment(photos)
                    .environment(appDelegate.reminders)
                    .environment(connectivity)
                    .environment(toasts)
                    .environment(\.liveUpdates, live)
                    .task { await auth.listen() }
                    // merinde://join?code=… from an invite link
                    .onOpenURL { url in
                        if url == CookingActivity.link { appDelegate.reminders.opened = .cooking } else { household.receive(url: url) }
                    }
            } else {
                ConfigMissingView()
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Here, because a tapped notification can start the app.
    let reminders = RemindersModel(scheduler: SystemNotifications(), alarms: SystemAlarms())

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Not in `MerindeApp.init`: touching UIAppearance that early makes the app lose its accent
        // colour (tabs and buttons turn system blue).
        Appearance.apply()
        UNUserNotificationCenter.current().delegate = self
        SystemNotifications.registerActions()
        return true
    }
}
