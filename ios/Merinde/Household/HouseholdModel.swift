import Foundation
import Observation

enum HouseholdState: Equatable {
    /// Waiting for the household to be read.
    case loading
    /// Signed in, but in no household yet: create or join one.
    case none
    case member(HouseholdInfo)
    /// The first load failed (offline, say); the person can retry.
    case failed(String)
}

/// Owns the household state and its actions: create, join and invite. Views read the properties and
/// call the methods.
@MainActor
@Observable
final class HouseholdModel {
    private(set) var state: HouseholdState = .loading
    /// The owner's newest invite code that still works.
    private(set) var invite: InviteInfo?
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    /// A code from an invite link, waiting to be put into the join form.
    private(set) var pendingInviteCode: InviteCode?

    private let service: any HouseholdService
    /// Counts sign-outs, so a `load()` that was waiting on the network when one happened drops its result
    /// instead of showing the previous person's household to the next one.
    private var resetCount = 0

    init(service: any HouseholdService) {
        self.service = service
    }

    var household: HouseholdInfo? {
        if case .member(let info) = state { return info }
        return nil
    }

    /// Reads the household and, for the owner, the invite code. Run it when the person signs in, whenever the
    /// Household sheet opens or is pulled down (members join and codes expire while the app is open), and to
    /// retry after a failure. A failed refresh keeps what is on screen.
    func load() async {
        let generation = resetCount
        do {
            let info = try await service.current()
            guard generation == resetCount else { return }
            guard let info else {
                state = .none
                invite = nil
                return
            }
            state = .member(info)
            pendingInviteCode = nil
            guard info.isOwner else {
                invite = nil
                return
            }
            // Assigned only once it is known, so a refresh never flashes "Invite someone". If reading the
            // code fails, the old one stays and no error is shown; the owner can make a new one.
            // A code made while this was waiting is newer than the answer, so it stays.
            let shown = invite
            do {
                let latest = try await service.activeInvite()
                if generation == resetCount, invite == shown { invite = latest }
            } catch {}
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return }
            let message = HouseholdFailure.message(for: error, action: .load)
            if household == nil {
                state = .failed(message)
            } else {
                errorMessage = message
            }
        }
    }

    func retry() async {
        state = .loading
        await load()
    }

    /// Back to the start when the person signs out. A code from an invite link is kept for the next sign-in.
    func reset() {
        resetCount += 1
        state = .loading
        invite = nil
        errorMessage = nil
    }

    /// `yourName` is optional: it is how the person shows in the member list.
    func create(name: String, yourName: String = "") async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "Give your household a name.")
            return
        }
        let generation = resetCount
        await perform(.create) {
            try await self.service.create(name: trimmed)
            await self.showNewHousehold(yourName: yourName, generation: generation)
        }
    }

    /// `text` is what the person typed or pasted: a code, with or without a dash, or an invite link.
    func join(code text: String, yourName: String = "") async {
        guard let code = InviteCode(text) else {
            errorMessage = HouseholdFailure.message(for: HouseholdError.invalidInvite, action: .join)
            return
        }
        let generation = resetCount
        await perform(.join) {
            try await self.service.join(code: code)
            await self.showNewHousehold(yourName: yourName, generation: generation)
        }
    }

    /// Owners only: makes a fresh code, and the old one stays valid until it runs out.
    func createInvite() async {
        guard household?.isOwner == true else { return }
        let generation = resetCount
        await perform(.invite) {
            let latest = try await self.service.newInvite()
            if generation == self.resetCount { self.invite = latest }
        }
    }

    /// Called when the app is opened from an invite link. People already in a household have nothing to join.
    func receive(url: URL) {
        guard let code = InviteLink.code(from: url), household == nil else { return }
        pendingInviteCode = code
    }

    func clearError() {
        errorMessage = nil
    }

    /// After creating or joining. If the person signed out meanwhile, there is nobody to show it to.
    private func showNewHousehold(yourName: String, generation: Int) async {
        guard generation == resetCount else { return }
        await saveDisplayName(yourName)
        guard generation == resetCount else { return }
        await load()
    }

    /// Best effort: a name that fails to save is not worth failing a household that was just made or joined.
    private func saveDisplayName(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? await service.setDisplayName(trimmed)
    }

    private func perform(_ action: HouseholdAction, _ work: () async throws -> Void) async {
        guard !isWorking else { return }
        let generation = resetCount
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await work()
        } catch {
            // Signed out while waiting: the next person must not see this one's error.
            guard !Self.isCancellation(error), generation == resetCount else { return }
            errorMessage = HouseholdFailure.message(for: error, action: action)
            if error as? HouseholdError == .alreadyInHousehold {
                // The screen was out of date; show the household they are already in.
                await load()
                if household != nil { errorMessage = nil }
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
