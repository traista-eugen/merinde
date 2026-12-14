import SwiftUI

/// Placeholder root for the Pantry tab; the feature replaces the empty state.
struct PantryView: View {
    var body: some View {
        TabRootScaffold(title: "Pantry") {
            ContentUnavailableView(
                "Your pantry is empty",
                systemImage: "refrigerator",
                description: Text("Food you have at home will show up here.")
            )
        }
    }
}

#if DEBUG
#Preview {
    PantryView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
