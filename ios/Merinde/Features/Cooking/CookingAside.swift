import AudioToolbox
import SwiftUI

/// Cooking over the tabs: full screen, or put aside behind a bar while the rest of the app is used
/// ([Put aside](../../../../docs/design/cooking.md#put-aside)). What has to go on either way is here: the timers are heard, the
/// allergy checks stay up to date, and another recipe asks first.
struct CookingOverTabs: ViewModifier {
    @Environment(CookingModel.self) private var kitchen
    @Environment(RecipesModel.self) private var recipes
    @Environment(RemindersModel.self) private var reminders
    @Environment(LiveCooking.self) private var live
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.scenePhase) private var scenePhase

    /// When it was last looked whether a timer has ended.
    @State private var looked = Date.distantPast
    /// Someone set the phone's clock.
    @State private var clockChanges = 0
    @State private var window = OverAll()

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding { kitchen.isShown } set: { _ in }) { CookingView() }
            .modifier(AsksForAnother(isHere: !kitchen.isShown))
            .task(id: Ringing(timers: kitchen.cooking?.timers ?? [], clockChanges: clockChanges)) { await tellAboutTimers() }
            .task(id: Outside(isKnown: kitchen.owner != nil, cooking: kitchen.cooking, isActive: scenePhase == .active, clockChanges: clockChanges)) {
                await keepLive()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)) { _ in clockChanges += 1 }
            .onChange(of: known, initial: true) { kitchen.recipesChanged(recipes) }
            .onChange(of: staysOn, initial: true) { UIApplication.shared.isIdleTimerDisabled = staysOn }
            .onChange(of: kitchen.isAside, initial: true) { _, isAside in if !isAside { toasts.bar = 0 } }
            .onChange(of: kitchen.unanswered(at: looked), initial: true) { _, timer in
                if let timer { window.show(EndedOverAll(timer: timer).environment(kitchen)) } else { window.hide() }
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                window.hide()
            }
    }

    private var known: Known? {
        kitchen.cooking.map { Known(cooking: $0.id, version: recipes.current(of: $0), checkedFor: recipes.checkedFor) }
    }

    private struct Known: Equatable {
        let cooking: Cooking.ID
        let version: RecipeVersion?
        let checkedFor: [UUID: [String]]?
    }

    private var staysOn: Bool {
        scenePhase == .active && kitchen.needsScreen(at: looked, ringsItself: !reminders.ringsTimers)
    }

    private struct Outside: Equatable {
        let isKnown: Bool
        let cooking: Cooking?
        let isActive: Bool
        let clockChanges: Int
    }

    /// The Lock Screen follows every change, and what only time changes as long as the app is open: when it is ready.
    private func keepLive() async {
        guard kitchen.owner != nil else { return }
        await live.show(kitchen)
        while scenePhase == .active, let cooking = kitchen.cooking, !Task.isCancelled {
            let now = kitchen.now
            let minute = 60 - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
            let next = cooking.running(at: now).first.map { $0.endsAt.timeIntervalSince(now) } ?? minute
            try? await Task.sleep(for: .seconds(max(0.1, min(minute, next))))
            if !Task.isCancelled { await live.show(kitchen) }
        }
    }

    private struct Ringing: Equatable {
        let timers: [Cooking.Timer]
        let clockChanges: Int
    }

    private func tellAboutTimers() async {
        var last = kitchen.now
        looked = last
        while let next = kitchen.cooking?.nextMilestones(after: last), let at = next.first?.at {
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSince(kitchen.now))))
            guard !Task.isCancelled, let cooking = kitchen.cooking else { return }
            last = at
            looked = max(at, kitchen.now)
            // The phone was asleep meanwhile, and the notification has rung.
            guard kitchen.now.timeIntervalSince(at) < 5 else { continue }
            let ended = Set(next.filter { $0.minutesLeft == 0 }.map(\.step))
            if !ended.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                // Nothing else rings for it.
                if cooking.reminders.contains(where: { ended.contains($0.step) && !reminders.rings($0.id) }) { AudioServicesPlayAlertSound(1005) }
            }
            AccessibilityNotification.Announcement(next.map { CookingText.milestone($0, of: cooking) }.joined(separator: ". ")).post()
        }
    }
}

/// "Start cooking" with something else on the stove, or the same since an earlier day. Asked by the cooking screen when that is open, else by the tabs.
struct AsksForAnother: ViewModifier {
    @Environment(CookingModel.self) private var kitchen
    @Environment(PlanModel.self) private var plan
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts

    let isHere: Bool

    func body(content: Content) -> some View {
        let title = kitchen.cooking?.title ?? "", since = kitchen.wantedAgain
        content.alert(
            since.map { CookingText.leftSince(title, $0) } ?? String(localized: "You're cooking \(title). Stop that?"),
            isPresented: Binding { isHere && kitchen.wanted != nil && !kitchen.isSaving } set: { if !$0 { kitchen.keepCooking() } }
        ) {
            if since != nil {
                Button("Go on with it") { kitchen.goOn() }
                Button("Start again", role: .destructive, action: startWanted)
                Button("Cancel", role: .cancel) { kitchen.keepCooking() }
            } else {
                Button("Keep cooking", role: .cancel) { kitchen.keepCooking() }
                Button("Stop it", role: .destructive, action: startWanted)
            }
        } message: {
            if since != nil { Text("Starting again doesn't take the old one from the pantry.") }
        }
    }

    private func startWanted() {
        kitchen.takeBack(pantry, plan, toasts)
        kitchen.stopForWanted()
    }
}

extension CookingModel {
    /// "Stop cooking". Nothing is taken from the pantry, so not while that is on its way.
    func giveUp(_ pantry: PantryModel, _ plan: PlanModel, _ toasts: ToastCenter) {
        guard !isSaving else { return }
        takeBack(pantry, plan, toasts)
        stop()
    }

    /// Cooking opens over the tabs, so under a sheet nobody would see it.
    func comeBackOverSheets() async {
        guard isAside else { return }
        await UIApplication.shared.closeSheets()
        comeBack()
    }

    /// What "Cooked it" may have saved without anyone knowing.
    func takeBack(_ pantry: PantryModel, _ plan: PlanModel, _ toasts: ToastCenter) {
        cookedModel()?.abandon()?.undo(isKnown: false, pantry, plan, toasts)
    }
}

// MARK: The bar

extension View {
    /// The bar of what is cooking, under a tab and whatever it opens. Beside the content, not over it: nothing is hidden behind it.
    func cookingBar() -> some View { modifier(AboveTabs()) }
}

private struct AboveTabs: ViewModifier {
    @Environment(CookingModel.self) private var kitchen
    @Environment(ToastCenter.self) private var toasts
    /// It would take the room of what they write, and be hit instead of a key. An ended timer shows all the same.
    @State private var isTyping = false

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if kitchen.isAside, !isTyping, let cooking = kitchen.cooking {
                CookingBar(cooking: cooking)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { toasts.bar = $0 }
            }
        }
        .background(Color.paper)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isTyping = true
            toasts.bar = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in isTyping = false }
    }
}

private struct CookingBar: View {
    @Environment(CookingModel.self) private var kitchen

    let cooking: Cooking

    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { _ in
            let now = kitchen.now, hasEnded = !cooking.isFinished && !cooking.ended(at: now).isEmpty, failed = kitchen.saveFailed
            let color = hasEnded ? Color.white : failed ? .beet : .accentColor
            Button { kitchen.comeBack() } label: {
                HStack(spacing: 12) {
                    Image(systemName: hasEnded ? "bell.fill" : failed ? "exclamationmark.circle.fill" : cooking.isFinished ? "checkmark.circle.fill" : "flame.fill").font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: cooking.title).font(.footnote).foregroundStyle(hasEnded ? .white : Color.inkSecondary).lineLimit(1)
                        Text(verbatim: CookingText.aside(cooking, at: now, saveFailed: failed))
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(hasEnded ? .white : Color.ink)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up").font(.footnote.weight(.semibold))
                }
                .foregroundStyle(color)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 52)
                .background(hasEnded ? Color.accentColor : .card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(verbatim: "\(cooking.title). \(CookingText.aside(cooking, at: now, saveFailed: failed, CookingText.spokenLeft))"))
            .accessibilityHint("Opens cooking")
            .accessibilityAction { kitchen.comeBack() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

// MARK: Over everything

/// A timer has ended with cooking put aside. Stays until someone answers, whatever is open.
private struct EndedOverAll: View {
    @Environment(CookingModel.self) private var kitchen

    let timer: Cooking.Timer
    /// It comes unasked, so a tap that was meant for what is under it mustn't count.
    @State private var isSettled = false

    var body: some View {
        if let cooking = kitchen.cooking {
            EndedCard(cooking: cooking, step: timer.step, onOpen: open) { kitchen.answerLater(timer) }
                .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .padding(12)
                .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height < -20 { kitchen.answerLater(timer) } })
                .accessibilityAction(.escape) { kitchen.answerLater(timer) }
                .allowsHitTesting(isSettled)
                .task {
                    try? await Task.sleep(for: .seconds(CookingModel.settling))
                    isSettled = true
                }
        }
    }

    private func open() {
        Task { await kitchen.comeBackOverSheets() }
    }
}

/// A window of its own at the top, only as high as what it shows: sheets are over the tabs, and it is over the sheets. The rest of
/// the screen works on.
@MainActor
private final class OverAll {
    private final class Window: UIWindow {
        // Or the keyboard would go when it is tapped.
        override var canBecomeKey: Bool { false }
    }

    private var window: UIWindow?

    func show(_ view: some View) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        window?.isHidden = true
        let next = Window(windowScene: scene), width = scene.coordinateSpace.bounds.width
        next.windowLevel = .alert
        next.backgroundColor = .clear
        let measured = view.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top } action: { [weak next] in
                next?.frame = CGRect(x: 0, y: 0, width: width, height: $0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        let host = UIHostingController(rootView: measured)
        host.view.backgroundColor = .clear
        next.rootViewController = host
        next.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        next.isHidden = false
        window = next
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}
