#if DEBUG
import Foundation

/// Runs the app on made-up data, without a backend, to try screens in the simulator (see ios/README.md):
/// `xcrun simctl launch booted app.merinde.ios -sample signed-in`. Debug builds only.
enum SampleMode: String {
    case signedOut = "signed-out"
    case noHousehold = "no-household"
    case signedIn = "signed-in"

    static var current: SampleMode? {
        UserDefaults.standard.string(forKey: "sample").flatMap(SampleMode.init)
    }
}
#endif
