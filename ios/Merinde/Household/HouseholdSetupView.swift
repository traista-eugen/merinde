import SwiftUI

/// First-run step for a signed-in person with no household: create one, or join with a code or an invite link.
struct HouseholdSetupView: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @Environment(CalorieGoalModel.self) private var calories

    @State private var yourName = ""
    @State private var householdName = ""
    @State private var code = ""
    /// Nobody could tell whether they have a calorie goal, so it was said just in case.
    @State private var isGoalUnknown = false
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $yourName)
                        .textContentType(.name)
                        .focused($isTyping)
                        .listRowBackground(Color.card)
                } header: {
                    Text("About you")
                } footer: {
                    Text("Shown to the people in your household.")
                }

                Section {
                    TextField("Household name", text: $householdName)
                        .focused($isTyping)
                        .listRowBackground(Color.card)
                    Button("Create household") {
                        // The keyboard would cover what comes next.
                        isTyping = false
                        Task { await household.create(name: householdName, yourName: yourName) }
                    }
                    .disabled(household.isWorking || householdName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(Color.card)
                    failure(of: .create)
                } header: {
                    Text("Start a household")
                } footer: {
                    Text("You become its owner and can invite the others.")
                }

                Section {
                    TextField("Invite code", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .focused($isTyping)
                        .listRowBackground(Color.card)
                    if let goalNote {
                        Label { Text(goalNote) } icon: { Image(systemName: "lock") }
                            .font(.subheadline)
                            .foregroundStyle(Color.ink)
                            .listRowBackground(Color.card)
                        NavigationLink("Daily calories") { CaloriesView() }.listRowBackground(Color.card)
                    }
                    Button("Join household") {
                        isTyping = false
                        Task { await join() }
                    }
                    .disabled(household.isWorking || code.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(Color.card)
                    failure(of: .join)
                } header: {
                    Text("Join your family")
                } footer: {
                    Text("Ask the household owner for a code or an invite link. A link opens this screen with the code filled in.")
                }

                Section {
                    Button("Sign out", role: .destructive) { auth.signOut() }
                    .listRowBackground(Color.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Your household")
            .navigationBarTitleDisplayMode(.large)
            .scrollDismissesKeyboard(.interactively)
            .announces(household.errorMessage)
        }
        .onAppear {
            household.clearError()
            fillCodeFromLink()
        }
        .task { await calories.load() }
        .onChange(of: household.pendingInviteCode) { _, _ in fillCodeFromLink() }
    }

    /// Before joining: the people there will see how much they take.
    private var goalNote: LocalizedStringKey? {
        if calories.goal != nil {
            return "Your calorie goal stays on. The people there will see how many servings you take, and over several meals they can work the goal out fairly closely. You can turn it off first."
        }
        return isGoalUnknown && !calories.isKnown
            ? "If you have a calorie goal, it stays on. The people there will see how many servings you take, and over several meals they can work the goal out fairly closely." : nil
    }

    private func join() async {
        // What wasn't said yet is said first. The next tap joins.
        if goalNote == nil, !calories.isKnown {
            await calories.load()
            isGoalUnknown = !calories.isKnown
            guard goalNote == nil else { return }
        }
        await household.join(code: code, yourName: yourName)
    }

    /// Under the button that was tapped.
    @ViewBuilder
    private func failure(of action: HouseholdAction) -> some View {
        if let failure = household.failure, failure.action == action {
            Label(failure.message, systemImage: "exclamationmark.circle")
                .foregroundStyle(Color.beet)
                .listRowBackground(Color.card)
        }
    }

    private func fillCodeFromLink() {
        if let linked = household.pendingInviteCode {
            code = linked.formatted
        }
    }
}
