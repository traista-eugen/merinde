import SwiftUI

@main
struct MerindeApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var auth: AuthModel?

    init() {
        #if DEBUG
        if let sample = SampleMode.current {
            _auth = State(initialValue: AuthModel(service: PreviewAuthService(signedIn: sample != .signedOut)))
            return
        }
        #endif
        if let config = AppConfig.current {
            _auth = State(initialValue: AuthModel(service: SupabaseAuthService(config: config)))
        }
    }

    var body: some Scene {
        WindowGroup {
            if let auth {
                RootView()
                    .environment(auth)
                    .task { await auth.listen() }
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
