import SwiftUI

/// What every tab root shares: its own navigation stack, a large title, the Paper background and
/// the household button at the top left. Feature views put their content inside.
struct TabRootScaffold<Content: View>: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @State private var showingHousehold = false

    private let title: LocalizedStringKey
    private let content: Content

    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    /// From the name the household sees; the email stands in until the person has one.
    private var initials: String {
        if let me = household.household?.me, me.initials != "?" { return me.initials }
        return auth.user?.initials ?? "?"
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
                            Text(initials)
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
