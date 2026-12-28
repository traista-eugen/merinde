import Foundation
import Supabase
import SwiftUI

/// A table whose changes others in the household see at once.
enum LiveTable: String, CaseIterable, Sendable {
    case list = "shopping_list_item"
    case pantry = "pantry_item"
    case plan = "meal_plan_entry"
}

enum LiveEvent: Equatable, Sendable {
    /// Listening from now on, also after the connection was lost. Anything may have changed before.
    case connected
    case changed(LiveTable)
}

/// Tells when someone in the household changes something. Only that it changed: the app reads the rows
/// again, so a missed or repeated event does no harm.
protocol LiveUpdates: Sendable {
    /// Ends when the task that reads it is cancelled.
    func events(household: UUID) -> AsyncStream<LiveEvent>
}

/// Through Supabase Realtime, which sends each member only the rows Row Level Security lets them read.
struct SupabaseLiveUpdates: LiveUpdates {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func events(household: UUID) -> AsyncStream<LiveEvent> {
        AsyncStream { continuation in
            let task = Task {
                // A name of its own, so a channel that is still closing isn't used again.
                let channel = client.channel("household-\(household.uuidString.lowercased())-\(UUID().uuidString)")
                await withTaskGroup(of: Void.self) { group in
                    for table in LiveTable.allCases {
                        let changes = channel.postgresChange(
                            AnyAction.self, table: table.rawValue, filter: .eq("household_id", value: household))
                        group.addTask { for await _ in changes { continuation.yield(.changed(table)) } }
                    }
                    let statuses = channel.statusChange
                    group.addTask { for await status in statuses where status == .subscribed { continuation.yield(.connected) } }
                    group.addTask {
                        // The channel joins again by itself after a lost connection, but not when the first try fails.
                        while !Task.isCancelled {
                            do {
                                try await channel.subscribeWithError()
                                return
                            } catch {
                                try? await Task.sleep(for: .seconds(10))
                            }
                        }
                    }
                }
                await client.removeChannel(channel)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension LiveUpdates {
    /// Calls `refresh` with what changed, until cancelled. Changes that come close together are one call.
    @MainActor
    func follow(household: UUID, gather: Duration = .milliseconds(250), refresh: @escaping @MainActor (Set<LiveTable>) async -> Void) async {
        var waiting: Set<LiveTable> = []
        var task: Task<Void, Never>?
        for await event in events(household: household) {
            switch event {
            case .connected: waiting.formUnion(LiveTable.allCases)
            case .changed(let table): waiting.insert(table)
            }
            let previous = task
            task = Task { @MainActor in
                await previous?.value
                guard !waiting.isEmpty else { return }
                try? await Task.sleep(for: gather)
                let tables = waiting
                waiting = []
                if !tables.isEmpty { await refresh(tables) }
            }
        }
        await task?.value
    }
}

private struct LiveUpdatesKey: EnvironmentKey {
    static let defaultValue: (any LiveUpdates)? = nil
}

extension EnvironmentValues {
    var liveUpdates: (any LiveUpdates)? {
        get { self[LiveUpdatesKey.self] }
        set { self[LiveUpdatesKey.self] = newValue }
    }
}
