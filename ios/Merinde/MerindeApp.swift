import SwiftUI

@main
struct MerindeApp: App {
    @State private var auth: AuthModel?

    init() {
        Appearance.apply()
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
