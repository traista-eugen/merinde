import Charts
import SwiftUI

/// What was spent in a week or month, the last six of them, and at which shops. One for each currency.
struct SpendingSummary: View {
    let spending: Spending
    let period: SpendingPeriod
    /// Says which currency it is when there is more than one.
    let isOneOfSeveral: Bool

    /// The bar that was tapped. Nil: this period.
    @State private var picked: String?

    private var shown: Spending.Period? { spending.periods.first { $0.from.iso == picked } ?? spending.now }
    private var isNow: Bool { shown == spending.now }

    var body: some View {
        if let shown {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Money.text(shown.total, spending.currency))
                            .font(.system(.largeTitle, design: .serif, weight: .bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                            .foregroundStyle(Color.ink)
                        Text(details(shown)).font(.footnote).foregroundStyle(Color.inkSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    chart.frame(height: 130)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
            .listRowBackground(Color.clear)
            .onChange(of: period) { picked = nil }
            if !shown.shops.isEmpty {
                Section {
                    ForEach(Array(shown.shops.enumerated()), id: \.offset) { row($0.element, of: shown.total) }
                } header: {
                    Text(isOneOfSeveral ? String(localized: "By shop · \(spending.currency)") : String(localized: "By shop"))
                }
                .listRowBackground(Color.card)
            }
        }
    }

    private func details(_ shown: Spending.Period) -> String {
        guard isNow else { return PriceText.spokenLabel(shown, period) }
        let name = period == .week ? String(localized: "This week") : String(localized: "This month")
        return [name, PriceText.change(spending, period)].compactMap(\.self).joined(separator: " · ")
    }

    private var chart: some View {
        Chart(spending.periods, id: \.from) { one in
            BarMark(x: .value("From", one.from.iso), y: .value("Total", Double(max(one.total, 0)) / 100), width: .ratio(0.6))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                .foregroundStyle(one == shown ? Color.accentColor : Color.barFill)
                .accessibilityLabel(PriceText.spokenLabel(one, period))
                .accessibilityValue(Money.text(one.total, spending.currency))
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks { value in
                if let iso = value.as(String.self), let one = spending.periods.first(where: { $0.from.iso == iso }) {
                    AxisValueLabel {
                        Text(PriceText.label(one, period))
                            .font(.caption2.weight(one == shown ? .semibold : .regular))
                            .foregroundStyle(one == shown ? Color.accentColor : Color.inkSecondary)
                    }
                }
            }
        }
        // The chart's own selection wants a finger that stays; a bar is tapped.
        .chartOverlay { chart in
            GeometryReader { area in
                Color.clear.contentShape(Rectangle()).onTapGesture { place in
                    guard let plot = chart.plotFrame else { return }
                    if let bar = chart.value(atX: place.x - area[plot].minX, as: String.self) { picked = bar }
                }
            }
            .accessibilityHidden(true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func row(_ shop: Spending.Shop, of total: Int) -> some View {
        let share = total > 0 ? min(1, max(0, Double(shop.total) / Double(total))) : 0
        return VStack(spacing: 6) {
            HStack {
                Text(shop.chain ?? String(localized: "Unknown shop"))
                Spacer(minLength: 8)
                Text(Money.text(shop.total, spending.currency)).monospacedDigit()
            }
            .foregroundStyle(Color.ink)
            Capsule().fill(Color.fill)
                .overlay(alignment: .leading) { GeometryReader { area in Capsule().fill(Color.accentColor).frame(width: area.size.width * share) } }
                .frame(height: 4)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(share.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// What costs something else than when the household last bought it. Taps open the product.
struct PriceChangesSection: View {
    let changes: PriceChanges

    var body: some View {
        Section {
            ForEach(changes.changes) { item in
                NavigationLink(value: SpendingRoute.product(item.product)) { PriceChangeRow(item: item, currency: changes.currency) }
            }
        } header: {
            Text("Price changes")
        } footer: {
            Text("Since you last bought them, before discounts.")
        }
        .listRowBackground(Color.card)
    }
}

/// "Sour cream 20% · Lidl · 37,45 → 41,45"
struct PriceChangeRow: View {
    let item: ProductPriceChange
    let currency: String

    private var change: PriceChange { item.change }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.product.name).foregroundStyle(Color.ink)
            FlowLayout(spacing: 8) {
                HStack(spacing: 4) {
                    PriceArrow(percent: change.percent)
                    Text(PriceText.percent(change.percent)).font(.subheadline.weight(.semibold)).foregroundStyle(change.percent > 0 ? Color.beet : Color.herb)
                }
                Text(verbatim: "\(Money.plain(change.was)) → \(PriceText.perUnit(change.now, currency, change.unit))")
                    .font(.subheadline)
                    .foregroundStyle(Color.ink)
                Text(change.chain).font(.subheadline).foregroundStyle(Color.inkSecondary)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(item.product.name), \(change.spoken), \(PriceText.perUnit(change.was, currency, change.unit)), now \(PriceText.perUnit(change.now, currency, change.unit))")
    }
}
