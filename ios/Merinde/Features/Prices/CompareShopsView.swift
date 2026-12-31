import SwiftUI

/// On the list: the cheapest shop, and whether two are cheaper. Only what the backend is sure enough about.
struct CheapestShopCard: View {
    let prices: ListPrices
    let cheapest: ListPrices.Shop

    /// With the largest text the card keeps to what matters most, so that the list still shows under it.
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            if !textSize.isAccessibilitySize {
                Image(systemName: "storefront").font(.title3).foregroundStyle(Color.herb).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(cheapest.chain) ≈ \(Money.text(cheapest.total, prices.currency))").font(.headline).monospacedDigit().foregroundStyle(Color.ink)
                Text(textSize.isAccessibilitySize ? short : details).font(.footnote).foregroundStyle(Color.inkSecondary)
            }
            Spacer(minLength: 0)
            if !textSize.isAccessibilitySize {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cheapest: \(cheapest.chain), about \(Money.text(cheapest.total, prices.currency)). \(details)")
        .accessibilityAddTraits(.isButton)
    }

    private var known: String { String(localized: "\(cheapest.priced) of \(prices.items) priced") }
    private var short: String { String(localized: "Cheapest · \(known)") }

    private var details: String {
        guard let split = prices.split else { return short }
        let shops = split.parts.map(\.chain).formatted(.list(type: .and))
        return String(localized: "Cheapest · \(known) · \(shops) together save \(Money.text(split.saves, prices.currency))")
    }
}

/// What the list costs at each shop, and at two ([Compare shops](../../../../docs/design/pantry-plan-list.md#compare-shops-sheet-medium)).
struct CompareShopsSheet: View {
    @Environment(PricesModel.self) private var model
    @Environment(ShoppingListModel.self) private var list
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let prices = model.list, prices.cheapest != nil {
                    page(prices)
                } else {
                    ContentUnavailableView(
                        "Not enough prices any more", systemImage: "storefront",
                        description: Text("The list has changed. More prices come with every receipt that is scanned."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("Compare shops")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func page(_ prices: ListPrices) -> some View {
        List {
            Section {
            } header: {
                Text("Your \(prices.items) items, compared per kilo, litre or piece, so pack sizes don't matter.")
                    .font(.footnote)
                    .textCase(nil)
            }
            if let split = prices.split { splitCard(split, prices) }
            Section {
                ForEach(prices.shops) { row($0, prices) }
            } header: {
                Text("One shop")
            } footer: {
                Text("From receipts scanned by Merinde households in the last 60 days. The sums use prices with a loyalty card where people had one. What a shop has no price for counts as at the other shops.")
            }
            .listRowBackground(Color.card)
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
    }

    private func splitCard(_ split: ListPrices.Split, _ prices: ListPrices) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Split and save \(Money.text(split.saves, prices.currency))").font(.headline).foregroundStyle(Color.herb)
                Text(instead(split, prices)).font(.subheadline).monospacedDigit().foregroundStyle(Color.ink)
                if let without = PriceText.leftOut(split, prices.cheapest, list.items) {
                    Text(without).font(.footnote.weight(.semibold)).foregroundStyle(Color.saffron)
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(split.parts) { part in
                VStack(alignment: .leading, spacing: 2) {
                    PriceRow {
                        Text(part.chain).font(.subheadline.weight(.semibold))
                    } sum: {
                        Text(Money.text(part.total, prices.currency)).font(.subheadline).monospacedDigit()
                    }
                    .foregroundStyle(Color.ink)
                    Text(PriceText.names(part.items, list.items).formatted(.list(type: .and))).font(.footnote).foregroundStyle(Color.inkSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .listRowBackground(Color.card.overlay(Color.herb.opacity(0.12)))
    }

    private func instead(_ split: ListPrices.Split, _ prices: ListPrices) -> String {
        let total = Money.text(split.total, prices.currency), instead = Money.text(split.insteadOf, prices.currency)
        guard let cheapest = prices.cheapest else { return String(localized: "About \(total) instead of \(instead)") }
        return String(localized: "About \(total) instead of \(instead) at \(cheapest) alone")
    }

    private func row(_ shop: ListPrices.Shop, _ prices: ListPrices) -> some View {
        PriceRow {
            texts(shop, prices)
        } sum: {
            total(shop, prices)
        }
        .accessibilityElement(children: .combine)
    }

    private func texts(_ shop: ListPrices.Shop, _ prices: ListPrices) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FlowLayout(spacing: 8) {
                Text(shop.chain).font(shop.chain == prices.cheapest ? .headline : .body).foregroundStyle(Color.ink)
                if shop.chain == prices.cheapest { Pill(text: String(localized: "Cheapest"), color: .herb) }
            }
            Text("\(shop.priced) of \(prices.items) priced").font(.footnote).foregroundStyle(Color.inkSecondary)
        }
    }

    private func total(_ shop: ListPrices.Shop, _ prices: ListPrices) -> some View {
        Text(verbatim: "≈ \(Money.text(shop.total, prices.currency))").font(shop.chain == prices.cheapest ? .headline : .body).monospacedDigit()
            .foregroundStyle(Color.ink)
            .accessibilityLabel("about \(Money.text(shop.total, prices.currency))")
    }
}
