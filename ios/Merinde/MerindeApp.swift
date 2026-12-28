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
    @State private var connectivity = Connectivity()
    @State private var toasts = ToastCenter()
    private var live: (any LiveUpdates)?

    init() {
        #if DEBUG
        if let sample = SampleMode.current {
            let store = PhoneStore(name: "Sample")
            _auth = State(initialValue: AuthModel(service: PreviewAuthService(signedIn: sample != .signedOut)))
            _household = State(initialValue: HouseholdModel(service: PreviewHouseholdService(hasHousehold: sample != .noHousehold), store: store))
            // `-sampleOffline YES` opens what the last start kept on the phone.
            _connectivity = State(initialValue: Connectivity(fixed: !UserDefaults.standard.bool(forKey: "sampleOffline")))
            let samplesPantry = PreviewPantryService(empty: sample == .noHousehold)
            let samplesList = PreviewShoppingListService(empty: sample == .noHousehold, pantry: samplesPantry)
            let samples = PreviewRecipeService(empty: sample == .noHousehold)
            _recipes = State(initialValue: RecipesModel(service: samples))
            _plan = State(initialValue: PlanModel(service: PreviewPlanService(recipes: samples)))
            _pantry = State(initialValue: PantryModel(service: samplesPantry))
            _list = State(initialValue: ShoppingListModel(service: samplesList, store: store))
            live = PreviewLiveUpdates(list: samplesList)
            return
        }
        #endif
        if let config = AppConfig.current {
            let api = APIClient(server: config.server, session: Session(store: KeychainAccountStore()))
            // Until the next commits move the rest: these requests get no answer.
            let client = SupabaseBackend.makeClient(server: config.server)
            _auth = State(initialValue: AuthModel(service: APIAuthService(client: api)))
            _household = State(initialValue: HouseholdModel(service: SupabaseHouseholdService(client: client), store: PhoneStore()))
            _recipes = State(initialValue: RecipesModel(service: SupabaseRecipeService(client: client)))
            _pantry = State(initialValue: PantryModel(service: SupabasePantryService(client: client)))
            _plan = State(initialValue: PlanModel(service: SupabasePlanService(client: client)))
            _list = State(initialValue: ShoppingListModel(service: SupabaseShoppingListService(client: client), store: PhoneStore()))
            live = SupabaseLiveUpdates(client: client)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let auth, let household, let recipes, let pantry, let plan, let list {
                RootView()
                    .environment(auth)
                    .environment(household)
                    .environment(recipes)
                    .environment(pantry)
                    .environment(plan)
                    .environment(list)
                    .environment(appDelegate.reminders)
                    .environment(connectivity)
                    .environment(toasts)
                    .environment(\.liveUpdates, live)
                    .task { await auth.listen() }
                    // merinde://join?code=… from an invite link
                    .onOpenURL { household.receive(url: $0) }
            } else {
                ConfigMissingView()
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Here, because a tapped notification can start the app.
    let reminders = RemindersModel(scheduler: SystemNotifications())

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
