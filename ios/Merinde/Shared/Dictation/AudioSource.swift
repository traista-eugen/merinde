import AVFoundation

/// Where dictation gets its sound from: the microphone, or a recording when trying it out.
protocol AudioSource: AnyObject {
    func isAllowed() async -> Bool
    /// `onBuffer` is called on an audio thread, `onEnd` when the sound stops by itself, such as for a call.
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onEnd: @escaping @Sendable () -> Void) throws
    /// Safe to call more than once.
    func stop()
}

final class MicrophoneSource: AudioSource {
    private let engine = AVAudioEngine()
    private var isRunning = false
    private var watch: AudioInterruptions?

    func isAllowed() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onEnd: @escaping @Sendable () -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // No microphone; installing a tap with this format would crash.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationFailure.interrupted }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in onBuffer(buffer) }
        isRunning = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw DictationFailure.interrupted
        }
        watch = AudioInterruptions(engine: engine, isRunning: { [engine] in engine.isRunning }, onEnd: onEnd)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        watch = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Tells when iOS ends a recording: a call comes in, or another microphone is connected.
final class AudioInterruptions {
    private var observers: [NSObjectProtocol] = []
    private let center: NotificationCenter

    init(
        center: NotificationCenter = .default, engine: AnyObject?, isRunning: @escaping @Sendable () -> Bool,
        onEnd: @escaping @Sendable () -> Void
    ) {
        self.center = center
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue { onEnd() }
            },
            // The engine stops when the format changes. Some changes, such as right after the start, leave it running.
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                if !isRunning() { onEnd() }
            },
        ]
    }

    deinit { observers.forEach(center.removeObserver) }
}

enum AudioLevel {
    /// Loudness from 0 (quiet room) to 1 (loud speech).
    static func of(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let decibels = 10 * log10(Double(sum) / Double(buffer.frameLength) + 1e-9)
        return min(max((decibels + 50) / 40, 0), 1)
    }
}

/// Converts the microphone's format to the one the transcriber wants.
final class BufferConverter {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(to format: AVAudioFormat) {
        self.format = format
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            // Keeps timestamps right; the first samples lose a little quality.
            converter?.primeMethod = .none
        }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var isUsed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            inputStatus.pointee = isUsed ? .noDataNow : .haveData
            defer { isUsed = true }
            return isUsed ? nil : buffer
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}

#if DEBUG
/// Plays a recording into dictation at normal speed, to try it in the simulator without a microphone
/// (`-speech-file <path>`, see ios/README.md).
final class FileSource: AudioSource, @unchecked Sendable {
    private let url: URL
    private var task: Task<Void, Never>?

    init(url: URL) {
        self.url = url
    }

    func isAllowed() async -> Bool { true }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onEnd: @escaping @Sendable () -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        let frames: AVAudioFrameCount = 4096
        task = Task.detached {
            while !Task.isCancelled, file.framePosition < file.length,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) {
                guard (try? file.read(into: buffer)) != nil else { return }
                onBuffer(buffer)
                try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
            }
        }
    }

    func stop() { task?.cancel() }
}

/// Pretends to hear a short shopping list, for previews and sample mode.
final class PreviewSpeechListener: SpeechListener {
    private var isFinished = false

    func listen(language: String) -> AsyncThrowingStream<SpeechUpdate, Error> {
        isFinished = false
        let words = (language == "ro" ? "șase ouă, jumătate de pungă de orez, spanac" : "6 eggs, half a bag of rice, spinach")
            .split(separator: " ").map(String.init)
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                continuation.yield(.ready)
                var heard: [String] = []
                while !self.isFinished, !Task.isCancelled {
                    if heard.count < words.count {
                        heard.append(words[heard.count])
                        continuation.yield(.heard(heard.joined(separator: " ")))
                    }
                    for _ in 0..<3 {
                        continuation.yield(.level(.random(in: 0.2...0.9)))
                        try? await Task.sleep(for: .milliseconds(110))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func finish() { isFinished = true }
}
#endif
