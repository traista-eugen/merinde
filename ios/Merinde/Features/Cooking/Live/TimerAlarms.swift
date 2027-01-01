import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI

/// Alarms for the timers of cooking mode, from iOS 26: they ring in silent mode and with a Focus on, until someone stops them.
/// `SystemAlarms` is the real one; tests use a fake.
protocol TimerAlarms: Sendable {
    /// Nil when this iOS has none.
    func permission() async -> ReminderPermission?
    /// Shows the system's question, once ever.
    func askPermission() async
    /// These, and of the others only those that ring for one in `ended`. Gives back the ones it couldn't set.
    func replace(with timers: [CookingTimer], ended: [CookingTimer]) async -> [CookingTimer]
}

struct SystemAlarms: TimerAlarms {
    func permission() async -> ReminderPermission? {
        guard #available(iOS 26, *) else { return nil }
        return switch AlarmManager.shared.authorizationState {
        case .notDetermined: .notAsked
        case .authorized: .allowed
        default: .denied
        }
    }

    func askPermission() async {
        guard #available(iOS 26, *) else { return }
        _ = try? await AlarmManager.shared.requestAuthorization()
    }

    func replace(with timers: [CookingTimer], ended: [CookingTimer]) async -> [CookingTimer] {
        guard #available(iOS 26, *) else { return timers }
        let manager = AlarmManager.shared, old = (try? manager.alarms) ?? []
        let stay = Set((timers + ended).map(\.alarmID))
        for alarm in old where !stay.contains(alarm.id) { remove(alarm.id) }
        var failed: [CookingTimer] = []
        for timer in timers {
            let id = timer.alarmID, known = old.first { $0.id == id }
            // Set anew it could miss a timer that ends right now, or silence one that has just begun to ring.
            if let known, known.schedule == .fixed(timer.endsAt) { continue }
            if known != nil { remove(id) }
            do { _ = try await manager.schedule(id: id, configuration: Self.alarm(timer)) } catch { failed.append(timer) }
        }
        return failed
    }

    @available(iOS 26, *)
    private func remove(_ id: Alarm.ID) {
        // One that rings has to be stopped, one that waits cancelled.
        try? AlarmManager.shared.stop(id: id)
        try? AlarmManager.shared.cancel(id: id)
    }

    @available(iOS 26, *)
    private static func alarm(_ timer: CookingTimer) -> AlarmManager.AlarmConfiguration<NoMetadata> {
        let title = LocalizedStringResource(stringLiteral: timer.alarmText)
        let more = AlarmButton(text: "+1 min", textColor: .black, systemImageName: "plus")
        let alert = if #available(iOS 26.1, *) {
            AlarmPresentation.Alert(title: title, secondaryButton: more, secondaryButtonBehavior: .custom)
        } else {
            AlarmPresentation.Alert(
                title: title, stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"), secondaryButton: more,
                secondaryButtonBehavior: .custom)
        }
        // The dark accent: iOS shows alarms on black, and there `.accentColor` is blue.
        let accent = Color(red: 0.91, green: 0.40, blue: 0.25)
        // Never as a countdown: iOS would show a second Live Activity for it.
        return .alarm(
            schedule: .fixed(timer.endsAt), attributes: AlarmAttributes(presentation: AlarmPresentation(alert: alert), tintColor: accent),
            stopIntent: AlarmStoppedIntent(cooking: timer.cooking), secondaryIntent: AddMinuteIntent(cooking: timer.cooking, step: timer.step))
    }

    @available(iOS 26, *)
    private struct NoMetadata: AlarmMetadata {}
}

/// For previews.
struct NoAlarms: TimerAlarms {
    func permission() async -> ReminderPermission? { nil }
    func askPermission() async {}
    func replace(with timers: [CookingTimer], ended: [CookingTimer]) async -> [CookingTimer] { timers }
}
