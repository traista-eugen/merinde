import SwiftUI

extension PantryUnit {
    /// "RON/kg" is made of this.
    var perName: String { self == .pc ? String(localized: "piece") : rawValue }

    var comparedText: String {
        switch self {
        case .kg, .g: String(localized: "Compared per kilo, any pack size")
        case .l, .ml: String(localized: "Compared per litre, any pack size")
        case .pc: String(localized: "Compared per piece, any pack size")
        }
    }
}

enum PriceText {
    /// "34,75 RON/kg"
    static func perUnit(_ price: Int, _ currency: String, _ unit: PantryUnit) -> String { "\(Money.text(price, currency))/\(unit.perName)" }

    /// "+11%", "−11%"
    static func percent(_ percent: Int) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
    }

    static func size(_ percent: Int) -> String { (Double(abs(percent)) / 100).formatted(.percent.precision(.fractionLength(0))) }

    /// "8% more than last month by now". Nil when there is nothing to compare with.
    static func change(_ spending: Spending, _ period: SpendingPeriod) -> String? {
        guard let change = spending.change else { return nil }
        let size = size(change)
        return switch (period, change) {
        case (.week, 0): String(localized: "As much as last week by now")
        case (.month, 0): String(localized: "As much as last month by now")
        case (.week, 1...): String(localized: "\(size) more than last week by now")
        case (.month, 1...): String(localized: "\(size) more than last month by now")
        case (.week, _): String(localized: "\(size) less than last week by now")
        case (.month, _): String(localized: "\(size) less than last month by now")
        }
    }

    /// Under a bar: "27 Oct" or "Oct".
    static func label(_ period: Spending.Period, _ kind: SpendingPeriod) -> String {
        period.from.date.formatted(kind == .week ? .dateTime.day().month(.abbreviated) : .dateTime.month(.abbreviated))
    }

    /// For VoiceOver: "27 Oct – 2 Nov" or "October 2026".
    static func spokenLabel(_ period: Spending.Period, _ kind: SpendingPeriod) -> String {
        kind == .month
            ? period.from.date.formatted(.dateTime.month(.wide).year())
            : (period.from.date..<period.to.date).formatted(.interval.day().month(.abbreviated))
    }

    /// "400 g · 13,90 · week of 27 Oct"
    static func latest(_ latest: ProductPrices.Latest) -> String {
        let week = String(localized: "week of \(latest.week.date.formatted(.dateTime.day().month(.abbreviated)))")
        return [latest.pack?.text, latest.pack?.text == nil ? nil : Money.plain(latest.paid), week].compactMap(\.self).joined(separator: " · ")
    }

    /// "Without soap: no price at Lidl". Nil when nothing is left out, or it isn't on the list any more.
    static func leftOut(_ split: ListPrices.Split, _ cheapest: String?, _ items: [ListItem]) -> String? {
        let names = names(split.leftOut, items)
        guard !names.isEmpty else { return nil }
        let list = names.formatted(.list(type: .and))
        guard let cheapest else { return String(localized: "Without \(list)") }
        return String(localized: "Without \(list): no price at \(cheapest)")
    }

    static func names(_ ids: [ListItem.ID], _ items: [ListItem]) -> [String] {
        ids.compactMap { id in items.first { $0.id == id }?.name }
    }
}

/// Up in Beet or down in Herb, always with an arrow and the number.
struct PriceArrow: View {
    let percent: Int

    var color: Color { percent > 0 ? .beet : .herb }

    var body: some View {
        Image(systemName: percent > 0 ? "arrow.up" : "arrow.down").font(.footnote.bold()).foregroundStyle(color).accessibilityHidden(true)
    }
}

extension PriceChange {
    var spoken: String {
        percent > 0
            ? String(localized: "\(PriceText.size(percent)) more expensive at \(chain)")
            : String(localized: "\(PriceText.size(percent)) cheaper at \(chain)")
    }
}

/// A name and what it costs: side by side, or below each other with the largest text. A sum never breaks in two.
struct PriceRow<Name: View, Sum: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let sum: Sum

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                name
                sum
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 12) {
                name
                Spacer(minLength: 0)
                sum.fixedSize()
            }
        }
    }
}
