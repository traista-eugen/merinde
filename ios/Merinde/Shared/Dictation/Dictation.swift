import Foundation
import Observation

enum SpeechUpdate: Equatable, Sendable {
    /// Listening has started, so the person can speak.
    case ready
    /// Everything heard so far. Later updates may correct it.
    case heard(String)
    /// How loud it is now, 0 to 1.
    case level(Double)
}

enum DictationFailure: Error, Equatable {
    /// The person didn't allow the microphone or speech recognition.
    case notAllowed
    /// The phone can't turn this language into text by itself.
    case unsupportedLanguage
    /// The phone has to download the language first, and couldn't.
    case languageNotDownloaded
    case interrupted
}

/// Turns speech into text on the phone. `SystemSpeechListener` is the real one.
@MainActor
protocol SpeechListener: AnyObject {
    /// Ends by itself after `finish()`; cancelling the reader stops it at once.
    func listen(language: String) -> AsyncThrowingStream<SpeechUpdate, Error>
    /// Stops the microphone; what was already said still arrives.
    func finish()
}

/// Dictates into a text field: what is heard goes after what was already typed.
@MainActor
@Observable
final class Dictation {
    enum State: Equatable { case idle, preparing, listening, finishing }

    private(set) var state = State.idle
    /// How loud it is now, 0 to 1.
    private(set) var level = 0.0
    private(set) var failure: DictationFailure?

    @ObservationIgnored private let listener: any SpeechListener
    @ObservationIgnored private var task: Task<Void, Never>?

    init(listener: any SpeechListener) {
        self.listener = listener
    }

    convenience init() { self.init(listener: SpeechListeners.make()) }

    var isOn: Bool { state != .idle }

    func start(after typed: String, language: String = AppLocale.language, onText: @escaping (String) -> Void) {
        guard state == .idle else { return }
        state = .preparing
        failure = nil
        task = Task {
            do {
                for try await update in listener.listen(language: language) {
                    if Task.isCancelled { return }
                    switch update {
                    case .ready: if state == .preparing { state = .listening }
                    case .heard(let text): onText(Self.join(typed, text))
                    case .level(let value): level = value
                    }
                }
            } catch is CancellationError {
            } catch {
                if Task.isCancelled { return }
                failure = error as? DictationFailure ?? .interrupted
            }
            if !Task.isCancelled { end() }
        }
    }

    /// Stops listening and keeps the last words.
    func finish() {
        switch state {
        case .listening:
            state = .finishing
            level = 0
            listener.finish()
        case .preparing: cancel()
        case .idle, .finishing: break
        }
    }

    /// Stops at once, for when the field goes away.
    func cancel() {
        task?.cancel()
        end()
    }

    private func end() {
        task = nil
        state = .idle
        level = 0
    }

    /// For tests: waits until listening has ended.
    func wait() async { await task?.value }

    nonisolated static func join(_ typed: String, _ heard: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return heard }
        if heard.isEmpty { return typed }
        return typed.last!.isPunctuation ? "\(typed) \(heard)" : "\(typed), \(heard)"
    }
}

extension DictationFailure {
    var message: String {
        switch self {
        case .notAllowed:
            String(localized: "Merinde can't use the microphone. You can allow it in Settings.")
        case .unsupportedLanguage:
            String(localized: "This iPhone can't turn your language into text by itself. Use the microphone on the keyboard instead.")
        case .languageNotDownloaded:
            String(localized: "Your iPhone has to download your language first. Connect to the internet and try again.")
        case .interrupted:
            String(localized: "Couldn't listen. Try again, or type instead.")
        }
    }
}
