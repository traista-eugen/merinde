import SwiftUI

/// Placeholder root for the Plan tab; the feature replaces the empty state.
struct PlanView: View {
    var body: some View {
        TabRootScaffold(title: "Plan") {
            ContentUnavailableView(
                "No plan yet",
                systemImage: "calendar",
                description: Text("Your meal plan will show up here.")
            )
        }
    }
}

#if DEBUG
#Preview {
    PlanView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
