import Charts
import SwiftUI

/// What a product costs at each shop ([Product](../../../../docs/design/scanning-spending.md#product-pushed)).
struct ProductPricesView: View {
    let product: ReceiptProduct

    @Environment(PricesModel.self) private var model
    @State private var prices: ProductPrices?
    @State private var failure: Failure?

    private enum Failure { case gone, offline, other }

    var body: some View {
        Group {
            if let prices {
                if prices.shops.isEmpty { nothing } else { page(prices) }
            } else if let failure {
                ContentUnavailableView {
                    Label(failure == .gone ? "This product isn't there any more" : "Couldn't load", systemImage: "exclamationmark.circle")
                } description: {
                    if failure == .offline { Text("Needs internet. Check your connection and try again.") }
                } actions: {
                    if failure != .gone { Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent) }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper)
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do {
            prices = try await model.service.prices(of: product.id, today: Day())
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.isRefusal(.gone) ? .gone : AIFailure(error) == .offline ? .offline : .other
        }
    }

    private var nothing: some View {
        ContentUnavailableView(
            "No prices yet", systemImage: "tag",
            description: Text("They come from receipts. Scan one after shopping, and Merinde compares the shops here."))
    }

    private func page(_ prices: ProductPrices) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(prices.product.name).font(.largeTitle.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                    if let unit = prices.unit { Text(unit.comparedText).font(.subheadline).foregroundStyle(Color.inkSecondary) }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }
            .listRowBackground(Color.clear)
            if let unit = prices.unit {
                Section { cards(prices, unit) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                // One week is a dot, and the list below says the same.
                if prices.lines.contains(where: { $0.points.count > 1 }) {
                    Section { PriceChart(prices: prices, unit: unit) }.listRowBackground(Color.card)
                }
                Section {
                    ForEach(prices.shops) { row($0, prices.currency, unit) }
                } header: {
                    Text("Latest prices · per \(unit.perName)")
                } footer: {
                    Text("From receipts scanned by Merinde households. A price with a loyalty card says so.")
                }
                .listRowBackground(Color.card)
            }
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
    }

    private func cards(_ prices: ProductPrices, _ unit: PantryUnit) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) { cardList(prices, unit) }
            VStack(spacing: 10) { cardList(prices, unit) }
        }
    }

    @ViewBuilder
    private func cardList(_ prices: ProductPrices, _ unit: PantryUnit) -> some View {
        if let shop = prices.cheapestShop, let now = shop.now {
            card(.herb, String(localized: "Cheapest now"), shop.chain) {
                Text(PriceText.perUnit(now, prices.currency, unit)).foregroundStyle(Color.herb)
            }
        }
        if let change = prices.sinceLast, change.percent != 0 {
            card(change.percent > 0 ? .beet : .herb, String(localized: "Since you last bought it"), change.chain) {
                HStack(spacing: 4) {
                    PriceArrow(percent: change.percent)
                    Text("\(Money.text(abs(change.now - change.was), prices.currency)) (\(PriceText.percent(change.percent)))")
                }
                .foregroundStyle(change.percent > 0 ? Color.beet : Color.herb)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(change.spoken)
            }
        }
    }

    private func card(_ color: Color, _ title: String, _ shop: String, @ViewBuilder price: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(Color.inkSecondary)
            Text(shop).font(.headline).foregroundStyle(Color.ink)
            price().font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func row(_ shop: ProductPrices.Shop, _ currency: String, _ unit: PantryUnit) -> some View {
        let isOld = shop.now == nil
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                texts(shop)
                Spacer(minLength: 0)
                price(shop, currency, unit)
            }
            VStack(alignment: .leading, spacing: 4) {
                texts(shop)
                price(shop, currency, unit)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opacity(isOld ? 0.75 : 1)
        .accessibilityElement(children: .combine)
    }

    private func texts(_ shop: ProductPrices.Shop) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(shop.chain).foregroundStyle(Color.ink)
            Text(PriceText.latest(shop.latest)).font(.footnote).foregroundStyle(Color.inkSecondary)
            if shop.now == nil { Text("Seen long ago, may have changed").font(.footnote).foregroundStyle(Color.saffron) }
            if shop.latest.usesLoyaltyCard { Text("With a loyalty card").font(.footnote).foregroundStyle(Color.herb) }
        }
    }

    private func price(_ shop: ProductPrices.Shop, _ currency: String, _ unit: PantryUnit) -> some View {
        Text(Money.text(shop.now ?? shop.latest.unitPrice, currency)).monospacedDigit().foregroundStyle(Color.ink)
            .accessibilityLabel(PriceText.perUnit(shop.now ?? shop.latest.unitPrice, currency, unit))
    }
}

/// The price per kg, litre or piece at each shop, week by week. Shape and dashes tell the shops apart too, not only colour.
private struct PriceChart: View {
    let prices: ProductPrices
    let unit: PantryUnit

    @State private var touched: Date?

    /// Checked for colour blindness, in this order, on the card in light and in dark.
    private static let colors: [Color] = [.accentColor, .chart2, .chart3, .chart4]
    private static let dashes: [[CGFloat]] = [[], [7, 4], [2, 4], [10, 4, 2, 4]]
    private static let symbols: [BasicChartSymbolShape] = [.circle, .square, .triangle, .diamond]

    private var lines: [ProductPrices.Shop] { prices.lines }

    /// The week nearest to the finger.
    private var week: Day? {
        guard let touched else { return nil }
        return lines.flatMap(\.points).map(\.week).min { abs($0.date.timeIntervalSince(touched)) < abs($1.date.timeIntervalSince(touched)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(caption).font(.footnote).monospacedDigit().foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            chart.frame(height: 170)
            FlowLayout(spacing: 14) {
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, shop in
                    HStack(spacing: 6) {
                        Self.symbols[index].fill(Self.colors[index]).frame(width: 10, height: 10)
                        Text(shop.chain).font(.footnote).foregroundStyle(Color.ink)
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
    }

    /// What the prices were in the week under the finger.
    private var caption: String {
        guard let week else { return String(localized: "Price per \(unit.perName), last 3 months") }
        let day = week.date.formatted(.dateTime.day().month(.abbreviated))
        let seen = lines.compactMap { shop in shop.points.first { $0.week == week }.map { "\(shop.chain) \(Money.plain($0.price))" } }
        return ([String(localized: "week of \(day)")] + seen).joined(separator: " · ")
    }

    private var chart: some View {
        Chart {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, shop in
                ForEach(shop.points, id: \.week) { point in
                    LineMark(x: .value("Week", point.week.date), y: .value("Price", Double(point.price) / 100), series: .value("Shop", shop.chain))
                        .foregroundStyle(Self.colors[index])
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: Self.dashes[index]))
                    PointMark(x: .value("Week", point.week.date), y: .value("Price", Double(point.price) / 100))
                        .foregroundStyle(Self.colors[index])
                        .symbol(Self.symbols[index])
                        .symbolSize(48)
                        .accessibilityLabel("\(shop.chain), \(point.week.date.formatted(.dateTime.day().month(.wide)))")
                        .accessibilityValue(PriceText.perUnit(point.price, prices.currency, unit))
                }
            }
            if let week { RuleMark(x: .value("Week", week.date)).foregroundStyle(Color.inkSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1)) }
        }
        // Prices differ by little: from zero the lines would lie on each other.
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXScale(range: .plotDimension(padding: 10))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Color.hairline)
                AxisValueLabel().foregroundStyle(Color.inkSecondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated)).foregroundStyle(Color.inkSecondary)
            }
        }
        .chartXSelection(value: $touched)
    }
}
