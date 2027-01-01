import SwiftUI

/// The recipe that is being cooked, full screen, one step at a time
/// ([Cooking mode](../../../../docs/design/cooking.md#cooking-mode-full-screen)). Read from across the kitchen, with wet hands:
/// large text, one main button, nothing small to hit.
struct CookingView: View {
    @Environment(CookingModel.self) private var kitchen
    @Environment(RecipesModel.self) private var recipes
    @Environment(PlanModel.self) private var plan
    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.openURL) private var openURL

    @State private var asksToStop = false
    @State private var asksToRing = false
    /// Someone set the phone's clock.
    @State private var clockChanges = 0

    var body: some View {
        Group {
            if let cooking = kitchen.cooking { content(cooking) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper.ignoresSafeArea())
        .modifier(AsksForAnother(isHere: true))
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)) { _ in clockChanges += 1 }
    }

    private func content(_ cooking: Cooking) -> some View {
        // Out here, so not again at every tick.
        let warnings = CookingWarnings(cooking, recipes, plan, in: household.household)
        // Timers end on a whole second.
        return TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: cooking.timers.isEmpty ? 60 : 1)) { _ in
            // The clock itself: after a change of it the timeline's date is behind.
            let now = kitchen.now
            if cooking.isFinished {
                CookingEnd(cooking: cooking, warnings: warnings) { asksToStop = true }
            } else {
                CookingSteps(cooking: cooking, warnings: warnings, now: now, onStop: { asksToStop = true }, onStart: start)
            }
        }
        .id(clockChanges)
        .alert("Stop cooking?", isPresented: $asksToStop) {
            Button("Keep cooking", role: .cancel) {}
            Button("Stop cooking", role: .destructive) {
                kitchen.giveUp(pantry, plan, toasts)
            }
        } message: {
            Text(cooking.isFinished ? "Nothing is taken from the pantry." : "The timers stop too. Nothing is taken from the pantry.")
        }
        .background {
            // A view has one alert of its own.
            Color.clear.alert("This phone won't ring with Merinde closed", isPresented: $asksToRing) {
                Button("Allow") {
                    if reminders.permission == .denied {
                        openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
                    } else {
                        Task { await reminders.askIfNeeded() }
                    }
                }
                Button("Go on", role: .cancel) {}
            } message: {
                Text("Allow notifications to hear the timers with the phone locked too. This one is running already.")
            }
        }
        // Out here, where it stays when the last step is finished.
        .takesStepPhotos()
    }

    /// The time counts from the tap, whatever is answered.
    private func start(_ step: Int) {
        kitchen.startTimer(step)
        guard let cooking = kitchen.cooking, cooking.timer(of: step) != nil, !cooking.saidItIsSilent, reminders.permission != .allowed else { return }
        kitchen.saidItIsSilent()
        asksToRing = true
    }
}

// MARK: One step

private struct CookingSteps: View {
    @Environment(CookingModel.self) private var kitchen
    @Environment(RecipesModel.self) private var recipes
    @Environment(PhotosModel.self) private var photos
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var isStepFocused: Bool

    let cooking: Cooking
    let warnings: CookingWarnings
    let now: Date
    let onStop: () -> Void
    let onStart: (Int) -> Void

    private var shown: Int { min(kitchen.shown, cooking.count - 1) }
    private var isDone: Bool { cooking.done.contains(shown) }
    private var timer: Cooking.Timer? { cooking.timer(of: shown) }
    private var ofStep: CookingPhotos? { CookingPhotos(cooking, step: shown, recipes) }

    var body: some View {
        let ofStep = ofStep, pictures = ofStep?.items(photos) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if typeSize.isAccessibilitySize { place(alignment: .leading) }
                if warnings.isNew { warnings.cards } else { warnings.pills }
                OutdatedAllergiesCard()
                step(warnings.check)
                if let ofStep, !pictures.isEmpty { CookingPhotoRow(photos: ofStep, items: pictures) }
                if !isDone { clock(besidePhotos: !pictures.isEmpty) }
                amounts(warnings.check)
                if cooking.times == nil, let variant { StepTimesCard(variant: variant) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Also from below the text, where the screen is empty.
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded(swipe))
        .id(shown)
        .safeAreaInset(edge: .top, spacing: 0) { top }
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        .sensoryFeedback(.success, trigger: cooking.done.count)
        .onChange(of: shown) { isStepFocused = true }
        .accessibilityAction(.escape) { kitchen.putAside() }
    }

    /// The version that is being cooked, to ask for its step times.
    private var variant: RecipeVariant? {
        guard recipes.current(of: cooking) != nil else { return nil }
        return recipes.recipe(ofVariant: cooking.variant)?.variants.first { $0.id == cooking.variant }
    }

    private func swipe(_ drag: DragGesture.Value) {
        guard abs(drag.translation.width) > 60, abs(drag.translation.width) > 2 * abs(drag.translation.height) else { return }
        go(drag.translation.width > 0 ? -1 : 1)
    }

    private func go(_ offset: Int) { if let step = kitchen.neighbour(offset) { kitchen.show(step) } }

    // MARK: Top

    private var top: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                CloseCooking()
                if !typeSize.isAccessibilitySize { place(alignment: .center).frame(maxWidth: .infinity) }
                if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let place = ofStep?.free(photos) { AddStepPhoto(place: place) { RoundIcon(name: "camera") }.buttonStyle(.plain) }
                MoreCooking(onStop: onStop).disabled(kitchen.isSaving)
            }
            StepBars(count: cooking.count) { $0 <= cooking.step || cooking.done.contains($0) }
            // Not in what scrolls: down at the amounts, nobody would see it. One at a time, the others wait as pills.
            let ended = cooking.ended(at: now)
            if let first = ended.first {
                EndedCard(cooking: cooking, step: first.step).dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
            let others = ended.dropFirst() + cooking.running(at: now).filter { $0.step != shown }
            if !others.isEmpty {
                FlowLayout { ForEach(others, id: \.step) { pill($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.paper)
    }

    /// A timer of another step, or one more that has ended.
    private func pill(_ timer: Cooking.Timer) -> some View {
        let name = CookingText.name(timer.step, of: cooking), left = timer.secondsLeft(at: now), hasEnded = timer.hasEnded(at: now)
        return Button { kitchen.show(timer.step) } label: {
            Label { Text(verbatim: hasEnded ? CookingText.ended(name) : "\(name) \(CookingText.left(left))") } icon: {
                Image(systemName: hasEnded ? "bell.fill" : "timer")
            }
            .font(.headline)
            .monospacedDigit()
            .foregroundStyle(hasEnded ? Color.white : .accentColor)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Color.accentColor.opacity(hasEnded ? 1 : 0.13), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasEnded ? CookingText.ended(name) : CookingText.spokenLeft(name, left))
        .accessibilityHint("Opens its step")
    }

    private func place(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text("Step \(shown + 1) of \(cooking.count)").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSecondary)
            if let ready = CookingText.ready(cooking, at: now) {
                Text(verbatim: ready)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(cooking.minutesLate(at: now) == nil ? Color.ink : .saffron)
                    .accessibilityLabel(CookingText.ready(cooking, at: now, Amount.spokenMinutes) ?? "")
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: The step

    private func step(_ check: AllergyCheck) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: CookingText.name(shown, of: cooking))
                .font(.largeTitle.bold())
                .fontDesign(.serif)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isStepFocused)
            if isDone { Label("Done", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Color.herb) }
            Text(verbatim: cooking.content.steps[shown]).font(timer == nil ? .title2 : .title3)
            AllergyNotes(notes: check.notes(step: shown))
        }
        .foregroundStyle(Color.ink)
        .accessibilityElement(children: .contain)
        .modifier(StepActions(back: kitchen.neighbour(-1), next: kitchen.neighbour(1), go: go))
    }

    @ViewBuilder
    private func clock(besidePhotos: Bool) -> some View {
        if let timer, !timer.hasEnded(at: now) {
            let name = CookingText.name(shown, of: cooking)
            Group {
                // Very large text has no ring anyway.
                if besidePhotos, !typeSize.isAccessibilitySize {
                    TimerCard(name: name, timer: timer, now: now) { timerButtons }
                } else {
                    VStack(spacing: 14) {
                        TimerRing(name: name, timer: timer, now: now)
                        FlowLayout(isCentered: true) { timerButtons }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .font(.headline)
        }
        if let next = cooking.meanwhile(shown), let times = cooking.times {
            let minutes = times.steps[next.step].minutes
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Meanwhile").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text(verbatim: CookingText.name(next.step, of: cooking)).font(.headline).foregroundStyle(Color.ink)
                    Text(verbatim: CookingText.meanwhile(minutes, startBy: next.startBy, now: now))
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel(CookingText.meanwhile(minutes, startBy: next.startBy, now: now, Amount.spokenMinutes))
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button(CookingText.step(next.step)) { kitchen.show(next.step) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .font(.headline)
            }
            .modifier(CookingCard())
        }
    }

    @ViewBuilder
    private var timerButtons: some View {
        Button("+1 min") { kitchen.addMinute(shown) }.accessibilityLabel("One more minute")
        Button("Stop") { kitchen.stopTimer(shown) }.accessibilityLabel("Stop the timer")
    }

    // MARK: Amounts

    @ViewBuilder
    private func amounts(_ check: AllergyCheck) -> some View {
        let amounts = cooking.amounts(of: shown)
        VStack(alignment: .leading, spacing: 10) {
            if !amounts.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(amounts, id: \.index) { amount in
                        if amount.index != amounts[0].index { Divider().overlay(Color.hairline) }
                        AmountRow(amount: amount, warnings: check.notes(ingredient: amount.index))
                    }
                }
                .padding(.horizontal, 16)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(verbatim: CookingText.servings(cooking)).font(.footnote).foregroundStyle(Color.inkSecondary)
            }
        }
    }

    // MARK: Bottom

    private var buttons: some View {
        VStack(spacing: 8) {
            if !isDone, cooking.times?.steps[shown].cookThrough == true {
                Label("Times are estimates. Check that it's cooked through.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isDone {
                main("Back to step \(cooking.step + 1)") { kitchen.backToOpen() }
            } else if timer != nil {
                main("It's done", action: finish)
            } else if cooking.canStartTimer(shown), let minutes = cooking.times?.steps[shown].minutes {
                main("Start \(Amount.minutes(minutes))", spoken: "Start the timer: \(Amount.spokenMinutes(minutes))") { onStart(shown) }
                Button(action: finish) { Text(finishing).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .font(.headline)
            } else {
                main(finishing, action: finish)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.paper)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var finishing: LocalizedStringKey { cooking.done.count == cooking.count - 1 ? "Done" : "Done, next step" }

    private func finish() { kitchen.finish(shown, seen: warnings.notices) }

    private func main(_ title: LocalizedStringKey, spoken: LocalizedStringKey? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 32) }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .accessibilityLabel(Text(spoken ?? title))
    }
}

/// VoiceOver has no swipe to look back with.
private struct StepActions: ViewModifier {
    let back: Int?
    let next: Int?
    let go: (Int) -> Void

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let back { Button("Look at step \(back + 1)") { go(-1) } }
            if let next { Button("Look at step \(next + 1)") { go(1) } }
        }
    }
}

/// Cooking goes on behind it.
struct CloseCooking: View {
    @Environment(CookingModel.self) private var kitchen

    var body: some View {
        Button { kitchen.putAside() } label: { RoundIcon(name: "xmark") }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityHint("Cooking and the timers go on")
    }
}

/// Stopping is a choice of its own.
struct MoreCooking: View {
    let onStop: () -> Void

    var body: some View {
        Menu {
            Button("Stop cooking", systemImage: "stop.circle", role: .destructive, action: onStop)
        } label: {
            RoundIcon(name: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }
}

private struct RoundIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.headline)
            .foregroundStyle(Color.ink)
            .frame(width: 44, height: 44)
            .background(Color.card, in: Circle())
            .contentShape(Circle())
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

struct CookingCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// One bar for each step. From 9 on, one for all: they would be too short to count.
private struct StepBars: View {
    let count: Int
    let isFull: (Int) -> Bool

    var body: some View {
        Group {
            if count < 9 {
                HStack(spacing: 6) {
                    ForEach(0..<count, id: \.self) { Capsule().fill(isFull($0) ? Color.accentColor : .fill) }
                }
            } else {
                GeometryReader { space in
                    Capsule().fill(Color.fill)
                    Capsule().fill(Color.accentColor).frame(width: space.size.width * Double((0..<count).filter(isFull).count) / Double(count))
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// How much is left, as a ring or in a line when the text is very large.
private struct TimerRing: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let name: String
    let timer: Cooking.Timer
    let now: Date

    var body: some View {
        let seconds = timer.secondsLeft(at: now), until = CookingText.time(timer.endsAt, from: now)
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: CookingText.left(seconds)).font(.largeTitle.bold())
                    Text("until \(until)").foregroundStyle(Color.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ZStack {
                    Circle().stroke(Color.fill, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: reduceMotion ? timer.share(at: byMinute(seconds)) : timer.share(at: now))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(verbatim: CookingText.left(seconds)).font(.system(size: 44, weight: .bold)).minimumScaleFactor(0.5).lineLimit(1)
                        Text("until \(until)").font(.subheadline).foregroundStyle(Color.inkSecondary)
                    }
                    .padding(20)
                }
                .padding(6)
                .frame(width: 196, height: 196)
            }
        }
        .monospacedDigit()
        .foregroundStyle(Color.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(CookingText.spokenLeft(name, seconds)), until \(until)"))
    }

    /// The ring takes one step a minute then.
    private func byMinute(_ seconds: Int) -> Date { timer.endsAt.addingTimeInterval(-Double((seconds + 59) / 60 * 60)) }
}

/// A timer has ended, whatever step is open.
struct EndedCard: View {
    @Environment(CookingModel.self) private var kitchen

    let cooking: Cooking
    let step: Int
    /// Outside the cooking screen: a tap on what it says goes there, and × leaves it for later.
    var onOpen: (() -> Void)?
    var onLater: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                if let onOpen {
                    Button(action: onOpen) { text }.buttonStyle(.plain).accessibilityHint("Opens cooking")
                } else {
                    text
                }
                if let onLater {
                    Button(action: onLater) { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Later")
                }
            }
            // Side by side as long as they fit, so that the step below keeps its room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(spacing: 8) { buttons }
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var text: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.fill").font(.title2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if onOpen != nil { Text(verbatim: cooking.title).font(.footnote.weight(.semibold)) }
                Text(verbatim: CookingText.ended(CookingText.name(step, of: cooking))).font(.title2.bold()).fontDesign(.serif)
                if cooking.times?.steps[step].cookThrough == true { Text(verbatim: CookingText.check).font(.headline) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var buttons: some View {
        Button { kitchen.addMinute(step) } label: { label("+1 min").background(.white.opacity(0.24), in: Capsule()) }
            .accessibilityLabel("One more minute")
        Button { kitchen.finish(step) } label: { label("It's done").foregroundStyle(Color.onWhite).background(.white, in: Capsule()) }
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.headline).lineLimit(1).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44).contentShape(Capsule())
    }
}

private extension Color {
    /// The accent of the light look, which reads on white in the dark too.
    static let onWhite = Color(red: 0.64, green: 0.18, blue: 0.08)
}

/// "of 3 tbsp  Olive oil", wrapped when the text is very large.
private struct AmountRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var amountWidth: CGFloat = 96

    let amount: Cooking.StepAmount
    /// "Mihai: allergic to nuts"
    let warnings: [String]

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            let quantity = CookingText.amount(amount)
            if quantity != nil || !typeSize.isAccessibilitySize {
                Text(verbatim: quantity ?? "")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .frame(width: typeSize.isAccessibilitySize ? nil : amountWidth, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: amount.ingredient.name)
                if quantity == nil { Text("to taste").font(.footnote).foregroundStyle(Color.inkSecondary) }
                AllergyNotes(notes: warnings)
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var spoken: String {
        let quantity = CookingText.amount(amount, Amount.spoken)
        let name = quantity.map { "\($0) \(amount.ingredient.name)" } ?? "\(amount.ingredient.name), \(String(localized: "to taste"))"
        return ([name] + warnings).joined(separator: ", ")
    }
}

// MARK: Allergies

/// In full until a step is finished with them on the screen, then short on every step. Something new shows in full again.
struct CookingWarnings {
    let check: AllergyCheck
    let apart: [KeepApart]
    private let seen: Set<String>

    @MainActor
    init(_ cooking: Cooking, _ recipes: RecipesModel, _ plan: PlanModel, in household: HouseholdInfo?) {
        check = cooking.check(recipes, plan, in: household)
        apart = cooking.keepApart(recipes, plan, in: household)
        seen = cooking.safety.seen
    }

    private var short: [AllergyCheck.Notice] { (check.notices + apart.map(\.notice)).uniqued() }
    var notices: [String] { short.map(\.text) }
    var isNew: Bool { !seen.isSuperset(of: notices) }

    @MainActor @ViewBuilder
    var cards: some View {
        if !check.conflicts.isEmpty { AllergyCard(check: check, isSaved: true) }
        if let unsure = check.unsure { UncheckedAllergyCard(text: unsure) }
        KeepApartCards(all: apart)
    }

    @MainActor @ViewBuilder
    var pills: some View { if !short.isEmpty { AllergyPills(notices: short) } }
}
