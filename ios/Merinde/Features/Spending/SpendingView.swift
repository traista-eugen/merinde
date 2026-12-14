import SwiftUI

/// Placeholder root for the Spending tab; the feature replaces the empty state.
struct SpendingView: View {
    var body: some View {
        TabRootScaffold(title: "Spending") {
            ContentUnavailableView(
                "No spending yet",
                systemImage: "chart.bar",
                description: Text("Receipts and prices will show up here.")
            )
        }
    }
}

#if DEBUG
#Preview {
    SpendingView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
