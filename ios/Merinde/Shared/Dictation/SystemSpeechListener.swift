import AVFoundation
import Speech

/// Speech to text that never leaves the phone: `DictationTranscriber` on iOS 26 (it knows Romanian),
/// `SFSpeechRecognizer` in on-device mode before that (mostly bigger languages).
@MainActor
final class SystemSpeechListener: SpeechListener {
    private let source: any AudioSource
    private var stopWaiter: CheckedContinuation<Void, Never>?
    private var isStopRequested = false

    init(source: any AudioSource = MicrophoneSource()) {
        self.source = source
    }

    func listen(language: String) -> AsyncThrowingStream<SpeechUpdate, Error> {
        isStopRequested = false
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard await source.isAllowed() else { throw DictationFailure.notAllowed }
                    let locale = Locale(identifier: language == "ro" ? "ro-RO" : "en-US")
                    if #available(iOS 26, *) {
                        try await transcribe(locale, continuation)
                    } else {
                        try await recognize(locale, continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { reason in
                guard case .cancelled = reason else { return }
                task.cancel()
                Task { @MainActor in self.finish() }
            }
        }
    }

    func finish() {
        isStopRequested = true
        stopWaiter?.resume()
        stopWaiter = nil
    }

    /// Like the person stopping: what was heard stays.
    private nonisolated func interrupted() { Task { @MainActor in self.finish() } }

    private func waitForStop() async {
        if isStopRequested { return }
        await withCheckedContinuation { stopWaiter = $0 }
    }

    // MARK: iOS 26

    @available(iOS 26, *)
    private func transcribe(
        _ wanted: Locale, _ updates: AsyncThrowingStream<SpeechUpdate, Error>.Continuation
    ) async throws {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw DictationFailure.unsupportedLanguage
        }
        let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        do {
            // Only the first time a language is used on this phone.
            if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await download.downloadAndInstall()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DictationFailure.languageNotDownloaded
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw DictationFailure.unsupportedLanguage
        }
        try Task.checkCancellation()

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let reading = Task {
            var settled = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal { settled += text }
                updates.yield(.heard(result.isFinal ? settled : settled + text))
            }
        }
        do {
            try await analyzer.start(inputSequence: input)
            let converter = BufferConverter(to: format)
            try source.start({ buffer in
                updates.yield(.level(AudioLevel.of(buffer)))
                if let converted = converter.convert(buffer) { feed.yield(AnalyzerInput(buffer: converted)) }
            }, onEnd: interrupted)
            updates.yield(.ready)
            await waitForStop()
            source.stop()
            feed.finish()
            if Task.isCancelled { throw CancellationError() }
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reading.value
        } catch {
            source.stop()
            feed.finish()
            reading.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    // MARK: iOS 17 to 18

    private func recognize(
        _ locale: Locale, _ updates: AsyncThrowingStream<SpeechUpdate, Error>.Continuation
    ) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw DictationFailure.unsupportedLanguage
        }
        guard await Self.recognitionIsAllowed() else { throw DictationFailure.notAllowed }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true

        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let transcript = TranscriptBox()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result { updates.yield(.heard(transcript.add(result.bestTranscription.formattedString))) }
            // An error here is mostly "no speech detected" after stopping; what was heard stays.
            if error != nil || result?.isFinal == true { end.finish() }
        }
        defer { source.stop() }
        try source.start({ buffer in
            updates.yield(.level(AudioLevel.of(buffer)))
            request.append(buffer)
        }, onEnd: interrupted)
        updates.yield(.ready)
        // Whichever comes first: the person stops, or the recognizer gives up by itself.
        let watcher = Task { @MainActor in
            for await _ in ended {}
            self.finish()
        }
        await waitForStop()
        source.stop()
        if Task.isCancelled {
            task.cancel()
            throw CancellationError()
        }
        request.endAudio()
        await watcher.value
    }

    private nonisolated static func recognitionIsAllowed() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }
}

/// The on-device recognizer starts its text over after a pause; this keeps what came before.
struct Transcript {
    private var settled = ""
    private var current = ""

    /// Takes the recognizer's newest text and returns everything heard.
    mutating func add(_ text: String) -> String {
        let before = current.split(separator: " "), now = text.split(separator: " ")
        if before.count >= 3, now.count * 2 <= before.count, now.first != before.first {
            settled = Dictation.join(settled, current)
        }
        current = text
        return Dictation.join(settled, current)
    }
}

private final class TranscriptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var transcript = Transcript()

    func add(_ text: String) -> String { lock.withLock { transcript.add(text) } }
}

enum SpeechListeners {
    @MainActor
    static func make() -> any SpeechListener {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "speech-file") {
            return SystemSpeechListener(source: FileSource(url: URL(fileURLWithPath: path)))
        }
        if SampleMode.current != nil { return PreviewSpeechListener() }
        #endif
        return SystemSpeechListener()
    }
}
