import Foundation
import SwiftUI

/// A table whose changes others in the household see at once.
enum LiveTable: String, CaseIterable, Sendable {
    case list = "shopping_list_item"
    case pantry = "pantry_item"
    case plan = "meal_plan_entry"
    case recipes = "recipe"
    /// Who is in it, and their names, diets and allergies.
    case household = "member"
    /// The usual meal times.
    case mealTimes = "household"
    case receipts = "receipt"

    /// The plan is read again after these: who takes how much of a dish hangs on the people and on its calories.
    static let ofPlan: Set<LiveTable> = [.plan, .household, .recipes]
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
    func events() -> AsyncStream<LiveEvent>
}

extension LiveUpdates {
    /// Calls `refresh` with what changed, until cancelled. Changes that come close together are one call.
    @MainActor
    func follow(gather: Duration = .milliseconds(250), refresh: @escaping @MainActor (Set<LiveTable>) async -> Void) async {
        var waiting: Set<LiveTable> = []
        var task: Task<Void, Never>?
        for await event in events() {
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
