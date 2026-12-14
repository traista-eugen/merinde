import SwiftUI

/// First-run step for a signed-in person with no household: create one, or join with a code or an invite link.
struct HouseholdSetupView: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household

    @State private var yourName = ""
    @State private var householdName = ""
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $yourName)
                        .textContentType(.name)
                        .listRowBackground(Color.card)
                } header: {
                    Text("About you")
                } footer: {
                    Text("Shown to the people in your household.")
                }

                Section {
                    TextField("Household name", text: $householdName)
                        .listRowBackground(Color.card)
                    Button("Create household") {
                        Task { await household.create(name: householdName, yourName: yourName) }
                    }
                    .disabled(household.isWorking || householdName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(Color.card)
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
                        .listRowBackground(Color.card)
                    Button("Join household") {
                        Task { await household.join(code: code, yourName: yourName) }
                    }
                    .disabled(household.isWorking || code.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(Color.card)
                } header: {
                    Text("Join your family")
                } footer: {
                    Text("Ask the household owner for a code or an invite link. A link opens this screen with the code filled in.")
                }

                if let message = household.errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.beet)
                            .listRowBackground(Color.card)
                    }
                }

                Section {
                    Button("Sign out", role: .destructive) {
                        Task { await auth.signOut() }
                    }
                    .disabled(auth.isWorking)
                    .listRowBackground(Color.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Your household")
            .navigationBarTitleDisplayMode(.large)
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            household.clearError()
            fillCodeFromLink()
        }
        .onChange(of: household.pendingInviteCode) { _, _ in fillCodeFromLink() }
    }

    private func fillCodeFromLink() {
        if let linked = household.pendingInviteCode {
            code = linked.formatted
        }
    }
}
