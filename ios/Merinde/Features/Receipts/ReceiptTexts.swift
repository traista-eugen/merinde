import SwiftUI

extension ReceiptInfo {
    /// "Lidl", or that the receipt named no shop.
    var shop: String { chain ?? String(localized: "Unknown shop") }
}

extension ReceiptDraft {
    var shop: String { chain ?? String(localized: "Unknown shop") }
    var totalText: String? { total.map { total in currency.map { Money.text(total, $0) } ?? Money.plain(total) } }

    /// What throwing it away does.
    var discardText: String {
        mayBeSaved
            ? String(localized: "It may be saved already. Then it goes for everyone in your household, with what is left of the food it put in the pantry. The prices it shared stay, without your name.")
            : String(localized: "Nothing of it is saved.")
    }
}

enum ReceiptText {
    /// "Calea Moșilor · Sun 2 Nov, 18:42"
    static func place(_ branch: String?, _ date: Day?, _ time: TimeOfDay?) -> String {
        let when = [date.map(day), time?.shown].compactMap(\.self).joined(separator: ", ")
        return [branch, when.isEmpty ? nil : when].compactMap(\.self).joined(separator: " · ")
    }

    /// "Sun 2 Nov", with the year when it isn't this one.
    static func day(_ day: Day) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return day.date.formatted(day.year == Day().year ? style : style.year())
    }

    /// "The receipt says peanuts and milk."
    static func says(_ allergens: [String]) -> String {
        String(localized: "The receipt says \(allergens.map(Allergen.shown).formatted(.list(type: .and))).")
    }

    /// "Ioana saved a receipt like this on 27 Oct."
    static func twin(_ twin: ReceiptDraft.Twin, in home: HouseholdInfo?) -> String {
        guard let info = twin.info else { return String(localized: "It looks like this receipt is saved already.") }
        let style = Date.FormatStyle.dateTime.day().month(.wide)
        let day = info.createdAt.formatted(Day(info.createdAt).year == Day().year ? style : style.year())
        if info.createdBy != nil, info.createdBy == home?.currentUserID { return String(localized: "It looks like the receipt you saved on \(day).") }
        if let home, let member = home.members.first(where: { $0.userID == info.createdBy }) {
            return String(localized: "It looks like the receipt \(home.shownName(of: member)) saved on \(day).")
        }
        return String(localized: "It looks like a receipt saved on \(day).")
    }

    static func difference(_ difference: Int, _ currency: String) -> String {
        let amount = Money.text(abs(difference), currency)
        return difference > 0 ? String(localized: "The total is \(amount) more than the lines") : String(localized: "The total is \(amount) less than the lines")
    }
}

/// What a line of a receipt cost, with the price before the discount struck through. A return has a minus.
struct ReceiptPrice: View {
    let kind: ReceiptLineKind
    let paid: Int
    let discount: Int

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if discount > 0 {
                Text(Money.plain(paid + discount)).font(.footnote).strikethrough().foregroundStyle(Color.inkSecondary)
            }
            Text(Money.plain(kind.signed(paid))).font(.subheadline.weight(discount > 0 ? .semibold : .regular)).foregroundStyle(Color.ink)
        }
        .monospacedDigit()
    }

    /// For VoiceOver.
    static func spoken(_ kind: ReceiptLineKind, paid: Int, discount: Int, currency: String?) -> String {
        func money(_ amount: Int) -> String { currency.map { Money.text(amount, $0) } ?? Money.plain(amount) }
        if kind == .return { return String(localized: "\(money(paid)) given back") }
        return discount > 0 ? String(localized: "\(money(paid)) instead of \(money(paid + discount))") : money(paid)
    }
}

/// "Lidl Plus −3,00"
struct DiscountTag: View {
    let label: String?
    let discount: Int

    static func text(_ label: String?, _ discount: Int) -> String {
        "\(label ?? String(localized: "Discount")) −\(Money.plain(discount))"
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "tag").imageScale(.small).accessibilityHidden(true)
            Text(Self.text(label, discount))
        }
        .font(.footnote.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(Color.herb)
    }
}

/// An allergen that the receipt names and the product doesn't. Never hidden, and never by colour alone.
struct ReceiptAllergenNote: View {
    let allergens: [String]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(ReceiptText.says(allergens))
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Color.beet)
    }
}

/// A row to look at something first, with what can be done about it.
struct ReceiptNotice<Actions: View>: View {
    let title: String
    var text: String?
    let systemImage: String
    let color: Color
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: systemImage).foregroundStyle(color).accessibilityHidden(true)
                Text(title).font(.headline).foregroundStyle(Color.ink)
            }
            if let text { Text(text).font(.subheadline).foregroundStyle(Color.inkSecondary) }
            FlowLayout { actions }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.card.overlay(color.opacity(0.2)))
    }
}
