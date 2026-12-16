import SwiftUI

/// Placeholder for the Household sheet ([#2](https://github.com/traista-eugen/merinde/issues/2)):
/// for now it only shows who is signed in and offers sign out.
struct AccountSheet: View {
    @Environment(AuthModel.self) private var auth
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let email = auth.user?.email {
                    Section {
                        Text("Signed in as \(email)")
                            .foregroundStyle(Color.inkSecondary)
                            .listRowBackground(Color.card)
                    }
                }
                Section {
                    Button("Sign out", role: .destructive) {
                        Task {
                            await auth.signOut()
                            if auth.errorMessage == nil { dismiss() }
                        }
                    }
                    .disabled(auth.isWorking)
                    .listRowBackground(Color.card)
                } footer: {
                    if let message = auth.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.beet)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear { auth.clearMessages() }
    }
}
