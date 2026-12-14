import SwiftUI

/// What every tab root shares: its own navigation stack, a large title, the Paper background and
/// the household button at the top left. Feature views put their content inside.
struct TabRootScaffold<Content: View>: View {
    @Environment(AuthModel.self) private var auth
    @State private var showingHousehold = false

    private let title: LocalizedStringKey
    private let content: Content

    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.paper)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showingHousehold = true } label: {
                            Text(auth.user?.initials ?? "?")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.ink)
                                .frame(width: 30, height: 30)
                                .background(Color.card, in: Circle())
                        }
                        .accessibilityLabel("Household")
                    }
                }
        }
        .sheet(isPresented: $showingHousehold) {
            HouseholdSheet()
        }
    }
}
