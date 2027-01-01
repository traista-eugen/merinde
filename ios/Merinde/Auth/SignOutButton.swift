import SwiftUI

/// "Sign out". Asks first when that would lose photos that aren't sent or receipts that aren't saved yet.
struct SignOutButton: View {
    @Environment(AuthModel.self) private var auth
    @Environment(PhotosModel.self) private var photos
    @Environment(ReceiptsModel.self) private var receipts
    var onSignOut: () -> Void = {}
    @State private var isAsking = false

    private var warning: String? {
        Self.warning(photos: photos.unsent(of: auth.user?.id), receipts: receipts.unsent(of: auth.user?.id))
    }

    var body: some View {
        Button("Sign out", role: .destructive) { if warning != nil { isAsking = true } else { signOut() } }
            .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Sign out", role: .destructive, action: signOut)
            } message: {
                Text(warning ?? "")
            }
    }

    /// What would be lost; nil when nothing would.
    static func warning(photos: Int, receipts: Int) -> String? {
        switch (photos, receipts) {
        case (0, 0): nil
        case (_, 0): String(localized: "\(photos) photos aren't sent yet. Signing out deletes them.")
        case (0, _): String(localized: "\(receipts) receipts aren't saved yet. Signing out deletes them.")
        default:
            String(localized: "\(String(localized: "\(photos) photos")) and \(String(localized: "\(receipts) receipts")) aren't saved yet. Signing out deletes them.")
        }
    }

    private func signOut() {
        auth.signOut()
        onSignOut()
    }
}
