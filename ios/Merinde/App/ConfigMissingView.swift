import SwiftUI

/// Shown instead of the app when the build has no Supabase URL and key (see ios/README.md).
struct ConfigMissingView: View {
    var body: some View {
        ContentUnavailableView(
            "Backend not configured",
            systemImage: "exclamationmark.triangle",
            description: Text("Copy ios/Config/Local.xcconfig.example to Local.xcconfig and fill in the Supabase URL and key.")
        )
        .background(Color.paper)
    }
}
