#if DEBUG
import Foundation

/// A made-up goal for SwiftUI previews and sample mode (`SampleMode`): none, or the one of the launch argument `-sampleGoal 2000`.
/// With `-sampleGoal fail` it can't be read. Debug builds only.
actor PreviewCalorieGoalService: CalorieGoalService {
    private var saved: CalorieGoal?

    init() {
        let kcal = UserDefaults.standard.integer(forKey: "sampleGoal")
        if CalorieGoal.range.contains(kcal) { saved = CalorieGoal(kcal: kcal) }
    }

    func goal() async throws -> CalorieGoal? {
        if UserDefaults.standard.string(forKey: "sampleGoal") == "fail" { throw AIFailure.unavailable }
        return saved
    }

    func save(_ goal: CalorieGoal) async throws -> CalorieGoal {
        try await Task.sleep(for: .milliseconds(300))
        saved = goal
        return goal
    }

    func delete() async throws {
        try await Task.sleep(for: .milliseconds(300))
        saved = nil
    }
}
#endif
