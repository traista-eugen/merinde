import Observation
import SwiftUI

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let actionTitle: String
    let action: @MainActor () -> Void

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// The one message shown above the tab bar, with one action ("Undo", "Open").
@MainActor
@Observable
final class ToastCenter {
    private(set) var toast: Toast?
    /// The height of a button that a tab pins above the tab bar, for the toast to go over.
    var lift: CGFloat = 0
    /// The height of the bar of what is cooking.
    var bar: CGFloat = 0

    func show(_ message: String, actionTitle: String, action: @escaping @MainActor () -> Void) {
        toast = Toast(message: message, actionTitle: actionTitle, action: action)
        AccessibilityNotification.Announcement(message).post()
    }

    func dismiss() { toast = nil }

    func dismiss(_ id: Toast.ID) {
        if toast?.id == id { toast = nil }
    }
}

private struct ToastOverlay: ViewModifier {
    @Environment(ToastCenter.self) private var center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = center.toast {
                    HStack(spacing: 12) {
                        Text(toast.message)
                            .foregroundStyle(Color.ink)
                        Button(toast.actionTitle) {
                            center.dismiss()
                            toast.action()
                        }
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                    }
                    .font(.callout)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 4)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 76 + center.lift + center.bar)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        // VoiceOver needs time to reach the button.
                        try? await Task.sleep(for: .seconds(voiceOver ? 15 : 4))
                        if !Task.isCancelled { center.dismiss(toast.id) }
                    }
                }
            }
            .animation(.snappy, value: center.toast)
    }
}

extension View {
    /// Shows the app's toasts over this view. Used once, on the tabs.
    func toastOverlay() -> some View { modifier(ToastOverlay()) }
}
