import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MerindeLive: WidgetBundle {
    var body: some Widget { CookingLive() }
}

/// What is cooking, outside the app ([Lock Screen](../../docs/design/cooking.md#lock-screen)). It only draws what the app has
/// written: iOS moves the times and bars by itself, and draws the rest anew when a timer ends.
struct CookingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CookingActivity.self) { context in
            LockScreen(show: Show(context))
        } dynamicIsland: { context in
            island(Show(context))
        }
    }

    private func island(_ show: Show) -> DynamicIsland {
        DynamicIsland {
            // The corner of the island would cut the tile's.
            DynamicIslandExpandedRegion(.leading) { Tile(show: show, size: 34).padding(.leading, 6) }
            DynamicIslandExpandedRegion(.center) {
                Text(verbatim: show.activity.title).font(.subheadline.bold()).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            DynamicIslandExpandedRegion(.bottom) { Expanded(show: show) }
        } compactLeading: {
            Tile(show: show, size: 24)
        } compactTrailing: {
            Compact(show: show)
        } minimal: {
            Minimal(show: show)
        }
        .widgetURL(CookingActivity.link)
        .keylineTint(show.onBlack)
    }
}

/// What there is to show now.
struct Show {
    let activity: CookingActivity
    let state: CookingActivity.ContentState
    /// The timer that is large, and whether it has ended.
    let first: CookingActivity.ContentState.Timer?
    let hasEnded: Bool
    let second: CookingActivity.ContentState.Timer?
    let secondHasEnded: Bool

    init(_ context: ActivityViewContext<CookingActivity>, now: Date = Date()) {
        (activity, state) = (context.attributes, context.state)
        let timers = context.state.timers, ended = timers.map { context.state.hasEnded($0, at: now, isStale: context.isStale) }
        (first, hasEnded) = (timers.first, ended.first ?? false)
        (second, secondHasEnded) = (timers.dropFirst().first, ended.dropFirst().first ?? false)
    }

    var cover: Color {
        switch activity.cover {
        case 2: .cover2
        case 3: .cover3
        case 4: .cover4
        case 5: .cover5
        case 6: .cover6
        default: .cover1
        }
    }

    /// The cover with white mixed in, to pass 7:1 on black.
    var onBlack: Color {
        switch activity.cover {
        case 2: Color(red: 0.50, green: 0.64, blue: 0.52)
        case 3: Color(red: 0.75, green: 0.58, blue: 0.28)
        case 4: Color(red: 0.80, green: 0.53, blue: 0.62)
        case 5: Color(red: 0.68, green: 0.58, blue: 0.71)
        case 6: Color(red: 0.69, green: 0.59, blue: 0.51)
        default: Color(red: 0.84, green: 0.50, blue: 0.43)
        }
    }
}

// MARK: Lock Screen

private struct LockScreen: View {
    @Environment(\.isLuminanceReduced) private var isDimmed
    @Environment(\.dynamicTypeSize) private var typeSize

    let show: Show

    private var isLarge: Bool { typeSize >= .accessibility1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isLarge {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: show.activity.title).font(.callout.bold()).fontDesign(.serif).lineLimit(1)
                    Spacer(minLength: 0)
                    if let ready = show.state.ready { Text(verbatim: ready).font(.footnote).layoutPriority(1).lineLimit(1) }
                }
            }
            if let timer = show.first {
                if show.hasEnded { ended(timer) } else { running(timer) }
                Buttons(show: show, isLarge: isLarge)
            } else {
                HStack(spacing: 12) {
                    Place(show: show)
                    Spacer(minLength: 0)
                    DoneButton(show: show, isWide: false)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // Above this iOS cuts off what doesn't fit in 160 points.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .frame(maxWidth: .infinity)
        // Not as the tint: iOS has one for both, and the card would stay black when the phone wakes up.
        .background(isDimmed ? .black : .clear)
        // Cover 1 is the light accent. `.accentColor` is blue here, and white on the dark accent is too faint.
        .activityBackgroundTint(show.hasEnded ? .cover1 : show.cover)
        .activitySystemActionForegroundColor(.white)
        .widgetURL(CookingActivity.link)
    }

    private func ended(_ timer: CookingActivity.ContentState.Timer) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.fill").font(.title3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: timer.ended).font(.title3.bold()).fontDesign(.serif).lineLimit(2).minimumScaleFactor(0.7)
                if let check = timer.check, !isLarge { Text(verbatim: check).font(.footnote) }
            }
            Spacer(minLength: 0)
            if let second = show.second, !isLarge { Second(timer: second, hasEnded: show.secondHasEnded) }
        }
    }

    private func running(_ timer: CookingActivity.ContentState.Timer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: -2) {
                    Text(verbatim: timer.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Left(timer: timer).font(.largeTitle.bold())
                }
                Spacer(minLength: 0)
                if let second = show.second, !isLarge { Second(timer: second, hasEnded: show.secondHasEnded) }
            }
            if !isLarge { Bar(timer: timer) }
        }
    }
}

private struct Second: View {
    let timer: CookingActivity.ContentState.Timer
    let hasEnded: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(verbatim: timer.name).font(.footnote).lineLimit(1)
            if hasEnded { Image(systemName: "bell.fill").accessibilityLabel(Text(verbatim: timer.ended)) } else {
                Left(timer: timer, alignment: .trailing).font(.headline)
            }
        }
    }
}

/// "Step 3 of 5", "Mash"
private struct Place: View {
    let show: Show

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let name = show.state.name {
                Text(verbatim: show.state.place).font(.footnote)
                Text(verbatim: name).font(.title3.bold()).fontDesign(.serif).lineLimit(2).minimumScaleFactor(0.7)
            } else {
                Text(verbatim: show.state.place).font(.title3.bold()).fontDesign(.serif)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: What moves by itself

private struct Left: View {
    let timer: CookingActivity.ContentState.Timer
    var alignment = TextAlignment.leading
    /// Such a text takes all the room there is: only as wide as the longest time it shows.
    var isNarrow = false

    var body: some View {
        if isNarrow {
            Text(verbatim: timer.endsAt.timeIntervalSince(timer.startedAt) >= 3600 ? "0:00:00" : "00:00")
                .monospacedDigit()
                .hidden()
                .overlay(alignment: alignment == .leading ? .leading : .trailing) { time }
        } else {
            time
        }
    }

    private var time: some View {
        Text(timerInterval: timer.startedAt...timer.endsAt, countsDown: true)
            .monospacedDigit()
            .multilineTextAlignment(alignment)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

private struct Bar: View {
    let timer: CookingActivity.ContentState.Timer

    var body: some View {
        ProgressView(timerInterval: timer.startedAt...timer.endsAt, countsDown: true) {} currentValueLabel: {}
            .progressViewStyle(.linear)
            .tint(.white)
            .accessibilityHidden(true)
    }
}

// MARK: Buttons

/// On the timer that is shown first.
private struct Buttons: View {
    let show: Show
    let isLarge: Bool

    var body: some View {
        if let timer = show.first {
            HStack(spacing: 8) {
                if !isLarge { Spacer(minLength: 0) }
                Button(intent: AddMinuteIntent(cooking: show.activity.cooking, step: timer.step)) {
                    ButtonLabel(text: show.state.addMinute, isMain: false, isWide: isLarge, height: isLarge ? 44 : 34)
                }
                .accessibilityLabel(Text(verbatim: timer.addMinute))
                DoneButton(show: show, isWide: isLarge, height: isLarge ? 44 : 34)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Ends the timer that is shown first. Without one it finishes the step that is open, or opens the app for one that needs its timer.
private struct DoneButton: View {
    let show: Show
    let isWide: Bool
    var height: CGFloat = 34

    var body: some View {
        if let step = show.first?.step ?? show.state.step {
            Button(intent: StepDoneIntent(cooking: show.activity.cooking, step: step)) {
                ButtonLabel(text: show.state.done, isMain: true, isWide: isWide, height: height)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: show.first?.done ?? show.state.done))
        } else if let open = show.state.open {
            Link(destination: CookingActivity.link) { ButtonLabel(text: open, isMain: true, isWide: isWide, height: height) }
        }
    }
}

private struct ButtonLabel: View {
    @Environment(\.isLuminanceReduced) private var isDimmed

    let text: String
    let isMain: Bool
    let isWide: Bool
    var height: CGFloat = 34

    var body: some View {
        Text(verbatim: text)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(isMain && !isDimmed ? .black : .white)
            .padding(.horizontal, 16)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: height)
            .background(isDimmed ? .clear : isMain ? .white : .white.opacity(0.24), in: Capsule())
            .overlay { if isDimmed { Capsule().stroke(.white.opacity(0.5)) } }
            .contentShape(Capsule())
    }
}

// MARK: Dynamic Island

private struct Tile: View {
    let show: Show
    let size: CGFloat

    var body: some View {
        Text(verbatim: show.activity.initial)
            .font(.system(size: size * 0.6, weight: .bold, design: .serif))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(show.cover, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityLabel(Text(verbatim: show.activity.title))
    }
}

private struct Compact: View {
    let show: Show

    var body: some View {
        if let timer = show.first {
            if show.hasEnded {
                Image(systemName: "bell.fill").foregroundStyle(show.onBlack).accessibilityLabel(Text(verbatim: timer.ended))
            } else {
                Left(timer: timer, alignment: .trailing, isNarrow: true).font(.callout.bold()).foregroundStyle(show.onBlack)
            }
        } else {
            Text(verbatim: show.state.shortPlace).font(.footnote.bold()).accessibilityLabel(Text(verbatim: show.state.place))
        }
    }
}

private struct Minimal: View {
    let show: Show

    var body: some View {
        if let timer = show.first {
            if show.hasEnded {
                Image(systemName: "bell.fill").foregroundStyle(show.onBlack).accessibilityLabel(Text(verbatim: timer.ended))
            } else {
                ProgressView(timerInterval: timer.startedAt...timer.endsAt, countsDown: true) {} currentValueLabel: {}
                    .progressViewStyle(.circular)
                    .tint(show.onBlack)
                    .accessibilityLabel(Text(verbatim: timer.name))
            }
        } else {
            Tile(show: show, size: 24)
        }
    }
}

/// iOS cuts off what doesn't fit in 160 points, the camera's part included: four short lines.
private struct Expanded: View {
    let show: Show

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let timer = show.first {
                if show.hasEnded {
                    Label { Text(verbatim: timer.ended).fontDesign(.serif) } icon: { Image(systemName: "bell.fill") }
                        .font(.title3.bold())
                        .foregroundStyle(show.onBlack)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    HStack(spacing: 20) {
                        column(timer, hasEnded: false, color: show.onBlack)
                        if let second = show.second { column(second, hasEnded: show.secondHasEnded, color: .secondary) }
                    }
                }
                HStack(spacing: 8) {
                    if let text = (show.hasEnded ? timer.check : nil) ?? show.state.meanwhile { Text(verbatim: text) }
                    else if show.hasEnded, let second = show.second {
                        Text(verbatim: second.name)
                        if show.secondHasEnded { Image(systemName: "bell.fill").accessibilityLabel(Text(verbatim: second.ended)) } else {
                            Left(timer: second, isNarrow: true).bold().layoutPriority(1)
                        }
                    }
                    Spacer(minLength: 0)
                    ready
                }
                .font(.footnote)
                .lineLimit(1)
                HStack(spacing: 8) {
                    Button(intent: AddMinuteIntent(cooking: show.activity.cooking, step: timer.step)) {
                        ButtonLabel(text: show.state.addMinute, isMain: false, isWide: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: timer.addMinute))
                    DoneButton(show: show, isWide: true)
                }
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Place(show: show)
                    Spacer(minLength: 0)
                    ready.font(.footnote)
                }
                DoneButton(show: show, isWide: true)
            }
        }
        .padding(.horizontal, 6)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    @ViewBuilder private var ready: some View {
        if let ready = show.state.ready { Text(verbatim: ready).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1) }
    }

    private func column(_ timer: CookingActivity.ContentState.Timer, hasEnded: Bool, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: timer.name).font(.footnote.weight(.semibold)).foregroundStyle(color).lineLimit(1)
            if hasEnded { Image(systemName: "bell.fill").accessibilityLabel(Text(verbatim: timer.ended)) } else {
                Left(timer: timer, isNarrow: true).font(.title2.bold()).layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
