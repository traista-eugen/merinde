import Foundation
import SwiftUI

enum SignInMode: String, CaseIterable, Identifiable {
    case signIn, signUp
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .signIn: "Sign in"
        case .signUp: "Create account"
        }
    }
}

/// Client-side checks that only save a round trip; the backend decides what is valid.
enum SignInForm {
    static let minimumPasswordLength = 8

    static func isValidEmail(_ email: String) -> Bool {
        let value = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }

    /// Existing accounts may have shorter passwords, so the length rule only applies to sign-up.
    static func canSubmit(mode: SignInMode, email: String, password: String) -> Bool {
        guard isValidEmail(email), !password.isEmpty else { return false }
        return mode == .signIn || password.count >= minimumPasswordLength
    }
}
