import SwiftUI

/// How long a version of a recipe takes ([step times](../../../../docs/cooking-times.md#1-step-times)). The totals are
/// the server's: it works them out from the steps.
struct RecipeTimes: Codable, Equatable, Sendable {
    struct Step: Codable, Equatable, Sendable {
        /// "Roast". Nil from what was saved without one.
        var name: String?
        let minutes: Int
        /// It runs on its own: in the oven, or while it rests.
        let handsOff: Bool
        /// The number of the step it is done alongside, from 1.
        let during: Int?
        /// The numbers of the ingredients it needs, from 1.
        var uses: [Int] = []
        /// Raw meat, fish or eggs are cooked in it, so the cook has to check.
        var cookThrough = false

        enum CodingKeys: String, CodingKey {
            case name, minutes, during, uses
            case handsOff = "hands_off"
            case cookThrough = "cook_through"
        }
    }

    let totalMinutes: Int
    let handsOnMinutes: Int
    /// One for each step of the content.
    let steps: [Step]

    enum CodingKeys: String, CodingKey {
        case steps
        case totalMinutes = "total_minutes"
        case handsOnMinutes = "hands_on_minutes"
    }

    /// A time for each step, and none longer than the server allows. Others can't be shown.
    fileprivate func fits(_ content: RecipeContent) -> Bool {
        let day = 24 * 60
        return steps.count == content.steps.count && steps.allSatisfy { (1...day).contains($0.minutes) }
            && [totalMinutes, handsOnMinutes].allSatisfy { (0...day * steps.count).contains($0) }
    }
}

extension RecipeTimes.Step {
    /// The times count also when what a step uses can't be read.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try values.decodeIfPresent(String.self, forKey: .name), minutes: try values.decode(Int.self, forKey: .minutes),
            handsOff: try values.decode(Bool.self, forKey: .handsOff), during: try values.decodeIfPresent(Int.self, forKey: .during),
            uses: (try? values.decode([Int].self, forKey: .uses)) ?? [], cookThrough: (try? values.decode(Bool.self, forKey: .cookThrough)) ?? false)
    }
}

extension KeyedDecodingContainer {
    /// Nil too when they can't be read or don't fit: then the recipe is like one without, and its allergy warnings
    /// still show.
    func times(forKey key: Key, of content: RecipeContent?) -> RecipeTimes? {
        guard let content, let times = try? decode(RecipeTimes.self, forKey: key), times.fits(content) else { return nil }
        return times
    }
}

/// "Add step times" on a version without any, from the tap until they are there.
struct StepTimesRequest: Equatable {
    let version: RecipeVersion.ID
    /// Stays the same for "Try again", so times whose answer got lost aren't paid for twice.
    let call: AICall
    /// Nil while it runs.
    var failure: AIFailure?
}

enum StepTimesText {
    /// "1 h 40 min in total · 25 min of work"
    static func total(_ times: RecipeTimes, _ duration: (Int) -> String = Amount.minutes) -> String {
        String(localized: "\(duration(times.totalMinutes)) in total · \(duration(times.handsOnMinutes)) of work")
    }

    /// "15 min · during step 2"
    static func step(_ step: RecipeTimes.Step, _ duration: (Int) -> String = Amount.minutes) -> String {
        [
            duration(step.minutes),
            step.handsOff ? String(localized: "runs on its own") : nil,
            step.during.map { String(localized: "during step \($0)") },
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// For another number of servings than the times are for. Nil when that is the same.
    static func servings(written: Int, shown: Int) -> String? {
        guard written != shown else { return nil }
        let times = String(localized: "The times are for \(written) servings.")
        return shown < written ? times : times + " " + String(localized: "\(shown) may take longer.")
    }
}

extension AIFailure {
    /// After "Add step times".
    var explanationOfTimes: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped. Try again: nothing is done twice.")
        case .unavailable: String(localized: "Merinde can't add times right now. Try again in a moment.")
        case .busy: Self.busyExplanation
        case .unusableAnswer: String(localized: "Merinde couldn't read the times it got back.")
        case .refused: String(localized: "Merinde can't add times to this recipe.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        case .changed: String(localized: "Someone changed this recipe meanwhile. Look at it, then try again.")
        }
    }
}

/// On a recipe that was saved before steps had times.
struct StepTimesCard: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity

    let variant: RecipeVariant

    var body: some View {
        let request = recipes.stepTimesRequest(of: variant)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("This recipe only has a total time. It may leave out marinating or resting.")
                    .foregroundStyle(Color.ink)
                if let failure = request?.failure {
                    Label(failure.explanationOfTimes, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
                }
            }
            .accessibilityElement(children: .combine)
            if let request, request.failure == nil {
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text("Adding times…").foregroundStyle(Color.inkSecondary)
                }
                .frame(minHeight: 34)
            } else if request?.failure != .refused, request?.failure != .signedOut {
                Button(request == nil ? "Add step times" : "Try again", action: add)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 17))
                    .fontWeight(.semibold)
                    .disabled(!connectivity.isOnline)
            }
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The card goes when the times are there, so what came of it is said from here.
    private func add() {
        Task {
            guard let done = await recipes.addStepTimes(to: variant) else { return }
            AccessibilityNotification.Announcement(done).post()
        }
    }
}
