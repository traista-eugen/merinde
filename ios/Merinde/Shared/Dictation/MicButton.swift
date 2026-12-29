import SwiftUI

/// Starts and stops dictation into a text field.
struct MicButton: View {
    let dictation: Dictation
    @Binding var text: String
    var size: CGFloat = 72
    /// Called right before listening starts, to put the keyboard away.
    var onStart: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Button {
            if dictation.isOn {
                dictation.finish()
            } else {
                onStart()
                dictation.start(after: text) { text = $0 }
            }
        } label: {
            Group {
                if dictation.state == .preparing || dictation.state == .finishing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: dictation.isOn ? "mic.fill" : "mic")
                        .font(.system(size: size * 0.4))
                }
            }
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.accentColor, in: Circle())
            .background { ring }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(dictation.state == .finishing)
        .accessibilityLabel(dictation.isOn ? Text("Stop listening") : Text("Dictate"))
        // Another app or a locked phone would leave the microphone on.
        .onChange(of: scenePhase) { if scenePhase == .background { dictation.finish() } }
        .onDisappear { dictation.cancel() }
    }

    @ViewBuilder
    private var ring: some View {
        if dictation.state == .listening {
            let reach = reduceMotion ? 0.5 : dictation.level
            Circle().fill(Color.accentColor.opacity(0.16)).padding(-size * (0.08 + 0.12 * reach))
            Circle().fill(Color.accentColor.opacity(0.07)).padding(-size * (0.16 + 0.2 * reach))
        }
    }
}

/// What dictation is doing, or why it can't.
struct DictationStatus: View {
    let dictation: Dictation
    /// Shown while nothing happens.
    var idle: LocalizedStringKey?

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 8) {
            if let failure = dictation.failure {
                Text(failure.message)
                    .foregroundStyle(Color.beet)
                if failure == .notAllowed {
                    Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                }
            } else {
                switch dictation.state {
                case .idle: if let idle { Text(idle) }
                case .preparing: Text("Getting ready to listen…")
                case .listening: Text("Listening… tap to stop")
                case .finishing: Text("Writing the last words…")
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color.inkSecondary)
        .multilineTextAlignment(.center)
        .announces(dictation.failure?.message)
    }
}
