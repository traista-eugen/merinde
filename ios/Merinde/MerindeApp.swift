import SwiftUI

@main
struct MerindeApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var auth: AuthModel?
    @State private var household: HouseholdModel?

    init() {
        #if DEBUG
        if let sample = SampleMode.current {
            _auth = State(initialValue: AuthModel(service: PreviewAuthService(signedIn: sample != .signedOut)))
            _household = State(initialValue: HouseholdModel(service: PreviewHouseholdService(hasHousehold: sample != .noHousehold)))
            return
        }
        #endif
        if let config = AppConfig.current {
            // One client, so auth and household requests share the signed-in session.
            let client = SupabaseBackend.makeClient(config: config)
            _auth = State(initialValue: AuthModel(service: SupabaseAuthService(client: client)))
            _household = State(initialValue: HouseholdModel(service: SupabaseHouseholdService(client: client)))
        }
    }

    var body: some Scene {
        WindowGroup {
            if let auth, let household {
                RootView()
                    .environment(auth)
                    .environment(household)
                    .task { await auth.listen() }
                    // merinde://join?code=… from an invite link
                    .onOpenURL { household.receive(url: $0) }
            } else {
                ConfigMissingView()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Not in `MerindeApp.init`: touching UIAppearance that early makes the app lose its accent
        // colour (tabs and buttons turn system blue).
        Appearance.apply()
        return true
    }
}
