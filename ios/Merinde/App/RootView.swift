import SwiftUI

struct RootView: View {
    @Environment(AuthModel.self) private var auth

    var body: some View {
        switch auth.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.paper)
        case .signedOut:
            SignInView()
        case .signedIn:
            MainTabView()
        }
    }
}
