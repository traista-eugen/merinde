import Foundation

/// Money is whole hundredths, bani or cents: 1029 is 10,29. Never a `Double`, and never two currencies added up.
enum Money {
    /// The most the server takes: a million.
    static let most = 100_000_000

    /// "10,29 RON", the way the phone's region writes it.
    static func text(_ hundredths: Int, _ currency: String, locale: Locale = .current) -> String {
        value(hundredths).formatted(.currency(code: currency).locale(locale))
    }

    /// "10,29", where the currency stands nearby.
    static func plain(_ hundredths: Int, locale: Locale = .current) -> String {
        value(hundredths).formatted(.number.precision(.fractionLength(2)).locale(locale))
    }

    /// To edit in a text field.
    static func editable(_ hundredths: Int, locale: Locale = .current) -> String {
        value(hundredths).formatted(.number.precision(.fractionLength(2)).grouping(.never).locale(locale))
    }

    /// Reads a typed amount with either decimal mark, whatever the phone's region uses: "8,29", "8.3", "1.234,56". Nil when
    /// it isn't clear: "1.234" may be one or a thousand, and nobody guesses with money.
    static func parse(_ text: String) -> Int? {
        var text = text.filter { !$0.isWhitespace }
        guard let match = text.wholeMatch(of: /([0-9]+|[0-9]{1,3}(?:[.,][0-9]{3})+)(?:[.,]([0-9]{1,2}))?/) else { return nil }
        let marks = String(match.1).filter { !$0.isNumber }
        // One kind of mark between thousands, and another one before the decimals.
        guard Set(marks).count <= 1, marks.count != 1 || match.2 != nil else { return nil }
        if match.2 != nil, let mark = marks.first, text.dropFirst(match.1.count).first == mark { return nil }
        text = String(match.1).filter(\.isNumber)
        let decimals = (match.2.map(String.init) ?? "").padding(toLength: 2, withPad: "0", startingAt: 0)
        guard let amount = Int(text + decimals), amount <= most else { return nil }
        return amount
    }

    private static func value(_ hundredths: Int) -> Decimal { Decimal(hundredths) / 100 }
}
