import SwiftUI

/// Placeholder root for the List tab; the feature replaces the empty state.
struct ShoppingListView: View {
    var body: some View {
        TabRootScaffold(title: "List") {
            ContentUnavailableView(
                "Your list is empty",
                systemImage: "checklist",
                description: Text("Things to buy will show up here.")
            )
        }
    }
}

#if DEBUG
#Preview {
    ShoppingListView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
