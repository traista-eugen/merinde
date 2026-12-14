import SwiftUI

@main
struct MerindeApp: App {
    @State private var auth: AuthModel?
    @State private var household: HouseholdModel?

    init() {
        Appearance.apply()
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
