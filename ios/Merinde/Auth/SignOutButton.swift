import SwiftUI

/// "Sign out". Asks first when that would lose receipts that aren't saved yet.
struct SignOutButton: View {
    @Environment(AuthModel.self) private var auth
    @Environment(ReceiptsModel.self) private var receipts
    var onSignOut: () -> Void = {}
    @State private var isAsking = false

    private var unsent: Int { receipts.unsent(of: auth.user?.id) }

    var body: some View {
        Button("Sign out", role: .destructive) { if unsent > 0 { isAsking = true } else { signOut() } }
            .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Sign out", role: .destructive, action: signOut)
            } message: {
                Text("\(unsent) receipts aren't saved yet. Signing out deletes them.")
            }
    }

    private func signOut() {
        auth.signOut()
        onSignOut()
    }
}
