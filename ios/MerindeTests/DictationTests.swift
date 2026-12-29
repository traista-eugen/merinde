import AVFoundation
import XCTest
@testable import Merinde

@MainActor
private final class FakeListener: SpeechListener {
    var continuation: AsyncThrowingStream<SpeechUpdate, Error>.Continuation?
    private(set) var finishes = 0

    func listen(language: String) -> AsyncThrowingStream<SpeechUpdate, Error> {
        AsyncThrowingStream { continuation = $0 }
    }

    /// The last words arrive after the microphone stops.
    func finish() {
        finishes += 1
        continuation?.yield(.heard("6 eggs, spinach"))
        continuation?.finish()
    }
}

@MainActor
final class DictationTests: XCTestCase {
    private let listener = FakeListener()
    private lazy var dictation = Dictation(listener: listener)
    private var text = ""

    private func start(after typed: String = "") async {
        dictation.start(after: typed) { [unowned self] in text = $0 }
        while listener.continuation == nil { await Task.yield() }
        listener.continuation?.yield(.ready)
        while dictation.state != .listening { await Task.yield() }
    }

    func testFinishingKeepsTheLastWords() async {
        await start(after: "rice")
        listener.continuation?.yield(.heard("6 eggs"))
        while text.isEmpty { await Task.yield() }
        XCTAssertEqual(text, "rice, 6 eggs")
        dictation.finish()
        XCTAssertEqual(dictation.state, .finishing)
        await dictation.wait()
        XCTAssertEqual(text, "rice, 6 eggs, spinach")
        XCTAssertEqual(dictation.state, .idle)
        XCTAssertNil(dictation.failure)
    }

    func testAFailureIsShownAndTheTextStays() async {
        await start(after: "rice")
        listener.continuation?.yield(.heard("6 eggs"))
        listener.continuation?.finish(throwing: DictationFailure.unsupportedLanguage)
        await dictation.wait()
        XCTAssertEqual(dictation.failure, .unsupportedLanguage)
        XCTAssertEqual(text, "rice, 6 eggs")
        XCTAssertFalse(dictation.isOn)
    }

    func testCancellingStopsAtOnce() async {
        await start()
        dictation.cancel()
        XCTAssertEqual(dictation.state, .idle)
        XCTAssertEqual(listener.finishes, 0)
    }

    func testJoiningWithWhatWasTyped() {
        XCTAssertEqual(Dictation.join("", " milk "), "milk")
        XCTAssertEqual(Dictation.join("eggs, ", "milk"), "eggs, milk")
        XCTAssertEqual(Dictation.join("eggs", ""), "eggs")
    }

    func testTheOldRecognizerStartingOverKeepsWhatCameBefore() {
        var transcript = Transcript()
        XCTAssertEqual(transcript.add("Six"), "Six")
        XCTAssertEqual(transcript.add("6 eggs"), "6 eggs")
        XCTAssertEqual(transcript.add("6 eggs and rice"), "6 eggs and rice")
        XCTAssertEqual(transcript.add("spinach"), "6 eggs and rice, spinach")
        XCTAssertEqual(transcript.add("spinach too"), "6 eggs and rice, spinach too")
    }
}

final class AudioInterruptionsTests: XCTestCase {
    func testACallOrAnotherMicrophoneEndsTheRecording() {
        let center = NotificationCenter(), ended = Counter(), engine = NSObject()
        nonisolated(unsafe) var isRunning = true
        var watch: AudioInterruptions? = AudioInterruptions(center: center, engine: engine, isRunning: { isRunning }, onEnd: { _ = ended.next() })
        func interrupt(_ type: AVAudioSession.InterruptionType) {
            center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
        }
        interrupt(.ended)
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        XCTAssertEqual(ended.count, 0)
        interrupt(.began)
        XCTAssertEqual(ended.count, 1)
        isRunning = false
        center.post(name: .AVAudioEngineConfigurationChange, object: engine)
        XCTAssertEqual(ended.count, 2)
        watch = nil
        interrupt(.began)
        XCTAssertEqual(ended.count, 2)
        _ = watch
    }
}
