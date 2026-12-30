import SwiftUI

/// The household: its name and members, an invite code to share (owners), and sign out.
/// Opened from the household button on every tab ([#2](https://github.com/traista-eugen/merinde/issues/2)).
struct HouseholdSheet: View {
    @Environment(AuthModel.self) private var auth
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(\.dismiss) private var dismiss

    @State private var isRenaming = false
    @State private var newName = ""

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
                    Section {
                        NavigationLink { MealTimesView() } label: {
                            LabeledContent("Usual meal times", value: info.mealTimesSummary)
                        }
                        .listRowBackground(Color.card)
                    }
                }
                youSection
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
        .alert("Your name", isPresented: $isRenaming) {
            TextField("Your name", text: $newName).textContentType(.name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await household.setName(newName) } }
        } message: {
            Text("Shown to the people in your household.")
        }
        .onAppear {
            auth.clearMessages()
            household.clearError()
        }
        // Others may have joined, or the code may have expired, since the household was last read.
        .task { await household.load() }
    }

    private func membersSection(_ info: HouseholdInfo) -> some View {
        Section {
            ForEach(info.members) { member in
                NavigationLink { MemberNeedsView(memberID: member.userID) } label: {
                    HStack(spacing: 12) {
                        InitialsCircle(initials: member.initials, background: .paper)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(of: member, in: info))
                                .foregroundStyle(Color.ink)
                            if let details = details(of: member) {
                                Text(details)
                                    .font(.footnote)
                                    .foregroundStyle(Color.inkSecondary)
                            }
                            if let allergies = member.needs.allergySummary {
                                Text(allergies)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.beet)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint("Shows how much they eat, diets and allergies")
                .listRowBackground(Color.card)
            }
        } header: {
            Text("Members")
        } footer: {
            Text("Recipes and plans respect everyone who's eating.")
        }
    }

    /// "Owner · Large portion, 1½ · Vegetarian"; without an allergy or a diet it says so, because that is worth checking too.
    private func details(of member: HouseholdMember) -> String? {
        let parts = [
            member.role == .owner ? String(localized: "Owner") : nil,
            PortionText.named(member.portion),
            member.needs.isEmpty ? String(localized: "No diets or allergies") : member.needs.dietSummary,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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

    private var youSection: some View {
        Section("You") {
            if let me = household.household?.me {
                let name = me.displayName ?? ""
                Button {
                    newName = name
                    isRenaming = true
                } label: {
                    LabeledContent("Your name", value: name.isEmpty ? String(localized: "Not set") : name)
                }
                .foregroundStyle(Color.ink)
                .disabled(household.isWorking)
                .listRowBackground(Color.card)
            }
            NavigationLink { CaloriesView() } label: {
                // Not the number: this sheet gets shown to others, with the invite code.
                LabeledContent("Daily calories", value: calories.isKnown ? calories.goal == nil ? String(localized: "Off") : String(localized: "On") : "")
            }
            .listRowBackground(Color.card)
            NavigationLink { ReminderSettingsView() } label: {
                LabeledContent("Expiry reminders", value: reminders.summary)
            }
            .listRowBackground(Color.card)
        }
    }

    private var accountSection: some View {
        Section {
            if let email = auth.user?.email {
                Text("Signed in as \(email)")
                    .foregroundStyle(Color.inkSecondary)
                    .listRowBackground(Color.card)
            }
            Button("Sign out", role: .destructive) {
                auth.signOut()
                dismiss()
            }
            .listRowBackground(Color.card)
        }
    }
}
