import SwiftUI

/// Placeholder root for the Recipes tab; the feature replaces the empty state.
struct RecipesView: View {
    var body: some View {
        TabRootScaffold(title: "Recipes") {
            ContentUnavailableView(
                "No recipes yet",
                systemImage: "book.closed",
                description: Text("Your recipes will show up here.")
            )
        }
    }
}

#if DEBUG
#Preview {
    RecipesView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
