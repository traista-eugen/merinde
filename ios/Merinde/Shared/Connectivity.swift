import Foundation
import Network
import Observation

/// Whether the phone has a network path, so actions that need the backend can be disabled with
/// "Needs internet" ([AI action states](../../../docs/design/design-system.md#ai-action-states)).
@MainActor
@Observable
final class Connectivity {
    private(set) var isOnline: Bool

    @ObservationIgnored private var monitor: NWPathMonitor?

    /// Follows the real network. Starts as online, so nothing flashes "Needs internet" at launch.
    init() {
        isOnline = true
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.isOnline = online }
        }
        monitor.start(queue: DispatchQueue(label: "app.merinde.connectivity"))
        self.monitor = monitor
    }

    /// A fixed answer, for tests, previews and sample mode.
    init(fixed: Bool) {
        isOnline = fixed
    }

    deinit { monitor?.cancel() }
}
