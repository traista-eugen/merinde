import SwiftUI

/// The household: its name and members, an invite code to share (owners), and sign out.
/// Opened from the household button on every tab ([#2](https://github.com/traista-eugen/merinde/issues/2)).
struct HouseholdSheet: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let message = household.errorMessage {
                    // Outside the owner-only invite section, so a failed refresh shows for every member.
                    Section {
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.beet)
                            .listRowBackground(Color.card)
                    }
                }
                if let info = household.household {
                    membersSection(info)
                    if info.isOwner {
                        inviteSection
                    }
                }
                accountSection
            }
            .refreshable { await household.load() }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle(household.household?.name ?? String(localized: "Household"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            auth.clearMessages()
            household.clearError()
        }
        // Others may have joined, or the code may have expired, since the household was last read.
        .task { await household.load() }
    }

    private func membersSection(_ info: HouseholdInfo) -> some View {
        Section("Members") {
            ForEach(info.members) { member in
                HStack(spacing: 12) {
                    Text(member.initials)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 30, height: 30)
                        .background(Color.paper, in: Circle())
                        .accessibilityHidden(true)
                    Text(name(of: member, in: info))
                        .foregroundStyle(Color.ink)
                    Spacer()
                    if member.role == .owner {
                        Text("Owner")
                            .font(.footnote)
                            .foregroundStyle(Color.inkSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(Color.card)
            }
        }
    }

    private func name(of member: HouseholdMember, in info: HouseholdInfo) -> String {
        let isYou = member.userID == info.currentUserID
        switch (member.displayName, isYou) {
        case (let name?, true) where !name.isEmpty: return String(localized: "\(name) (you)")
        case (let name?, false) where !name.isEmpty: return name
        case (_, true): return String(localized: "You")
        default: return String(localized: "Member")
        }
    }

    private var inviteSection: some View {
        Section {
            if let invite = household.invite {
                VStack(alignment: .leading, spacing: 4) {
                    Text(invite.code.formatted)
                        .font(.title2.monospaced().weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .textSelection(.enabled)
                    Text("Valid until \(invite.expiresAt.formatted(date: .abbreviated, time: .shortened)). Used \(invite.uses) of \(invite.maxUses) places.")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                }
                .listRowBackground(Color.card)
                ShareLink(item: shareMessage(for: invite)) {
                    Label("Share invite", systemImage: "square.and.arrow.up")
                }
                .listRowBackground(Color.card)
                Button("Make a new code") {
                    Task { await household.createInvite() }
                }
                .disabled(household.isWorking)
                .listRowBackground(Color.card)
            } else {
                Button("Invite someone") {
                    Task { await household.createInvite() }
                }
                .disabled(household.isWorking)
                .listRowBackground(Color.card)
            }
        } header: {
            Text("Invite")
        } footer: {
            Text("A code works for 48 hours and for up to 5 people. Each person joins with their own account.")
        }
    }

    private func shareMessage(for invite: InviteInfo) -> String {
        let link = InviteLink.url(for: invite.code).absoluteString
        return String(localized: "Join our household on Merinde. Open this link: \(link) or enter the code \(invite.code.formatted) in the app.")
    }

    private var accountSection: some View {
        Section {
            if let email = auth.user?.email {
                Text("Signed in as \(email)")
                    .foregroundStyle(Color.inkSecondary)
                    .listRowBackground(Color.card)
            }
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
}
