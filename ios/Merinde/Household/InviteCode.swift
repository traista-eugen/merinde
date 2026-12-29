import Foundation

/// An invite code: 8 characters from an alphabet without look-alikes (no I, O, 0 or 1), the same
/// rule as the database's `invite.code` check. Typed or pasted codes are tidied up first: case,
/// spaces and dashes are ignored, and a pasted invite link works too.
struct InviteCode: Equatable, Hashable, Sendable {
    static let alphabet = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let length = 8

    /// The 8 characters, upper case, no dash.
    let rawValue: String

    /// Returns nil unless `input` is, after tidying, a well-formed code.
    init?(_ input: String) {
        if let linked = InviteLink.code(from: input) {
            self = linked
            return
        }
        let tidy = String(input.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        guard tidy.count == Self.length, tidy.allSatisfy(Self.alphabet.contains) else { return nil }
        rawValue = tidy
    }

    /// "ABCD-EFGH", easier to read out loud and to type.
    var formatted: String {
        "\(rawValue.prefix(4))-\(rawValue.suffix(4))"
    }
}

/// The invite link: `merinde://join?code=ABCDEFGH`. It opens the app on the household step with the code
/// filled in. (A web link that also works for people without the app needs a domain; see docs/architecture.md.)
enum InviteLink {
    static let scheme = "merinde"
    static let host = "join"

    static func url(for code: InviteCode) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "code", value: code.rawValue)]
        return components.url!
    }

    static func code(from url: URL) -> InviteCode? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let value = items.first(where: { $0.name == "code" })?.value
        else { return nil }
        return InviteCode(value)
    }

    /// For text that might be a link, such as something pasted into the code field.
    static func code(from text: String) -> InviteCode? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("://"), let url = URL(string: trimmed) else { return nil }
        return code(from: url)
    }
}
