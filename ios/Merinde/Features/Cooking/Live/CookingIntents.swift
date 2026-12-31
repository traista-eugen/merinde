import AppIntents
import Foundation

/// The buttons on the Lock Screen, in the Dynamic Island and on the alarm. They run in the app, which iOS starts for it unseen when it
/// is closed. Each names the step it was shown with: by the time it is tapped, something else may be going on.
@MainActor
enum CookingButtons {
    enum Button: Equatable { case addMinute(Int), done(Int), catchUp }

    /// Set as the app starts. The extension never runs it.
    static var press: ((Button, UUID) async -> Void)?

    fileprivate static func press(_ button: Button, _ cooking: String) async {
        if let cooking = UUID(uuidString: cooking) { await press?(button, cooking) }
    }
}

struct AddMinuteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "One more minute"
    static let isDiscoverable = false

    @Parameter(title: "Recipe") var cooking: String
    @Parameter(title: "Step") var step: Int

    init() {}
    init(cooking: UUID, step: Int) { (self.cooking, self.step) = (cooking.uuidString, step) }

    func perform() async throws -> some IntentResult {
        await CookingButtons.press(.addMinute(step), cooking)
        return .result()
    }
}

struct StepDoneIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Done"
    static let isDiscoverable = false

    @Parameter(title: "Recipe") var cooking: String
    @Parameter(title: "Step") var step: Int

    init() {}
    init(cooking: UUID, step: Int) { (self.cooking, self.step) = (cooking.uuidString, step) }

    func perform() async throws -> some IntentResult {
        await CookingButtons.press(.done(step), cooking)
        return .result()
    }
}

/// "Stop" on the alarm. It only stops the ringing; what is on the Lock Screen catches up.
struct AlarmStoppedIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop"
    static let isDiscoverable = false

    @Parameter(title: "Recipe") var cooking: String

    init() {}
    init(cooking: UUID) { self.cooking = cooking.uuidString }

    func perform() async throws -> some IntentResult {
        await CookingButtons.press(.catchUp, cooking)
        return .result()
    }
}
