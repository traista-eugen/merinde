import SwiftUI

/// A time of day in steps of five minutes, which SwiftUI's own picker doesn't have.
struct TimePicker: UIViewRepresentable {
    @Binding var time: TimeOfDay
    let label: String
    var style = UIDatePickerStyle.compact

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = style
        picker.minuteInterval = 5
        // Without a zone, no time is missing on the day the clocks change.
        picker.timeZone = .gmt
        picker.accessibilityLabel = label
        picker.setContentHuggingPriority(.required, for: .vertical)
        picker.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.pick = { time = $0 }
        let date = Date(timeIntervalSinceReferenceDate: Double(time.minutes * 60))
        if Coordinator.time(of: picker) != time { picker.date = date }
    }

    /// The compact one has no size of its own until it has been laid out, and wouldn't show in a row.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView picker: UIDatePicker, context: Context) -> CGSize? {
        guard style == .compact else { return nil }
        picker.layoutIfNeeded()
        return picker.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    @MainActor
    final class Coordinator: NSObject {
        var pick: (TimeOfDay) -> Void = { _ in }

        static func time(of picker: UIDatePicker) -> TimeOfDay {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return TimeOfDay(picker.date, calendar: calendar)
        }

        @objc func changed(_ picker: UIDatePicker) { pick(Self.time(of: picker)) }
    }
}
