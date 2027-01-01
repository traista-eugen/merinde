import SwiftUI

/// One food in the pantry: how much, until when ([Item](../../../../docs/design/pantry-plan-list.md#item-pushed)).
struct PantryItemView: View {
    let id: PantryItem.ID

    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isEditingAmount = false
    /// From before "Track roughly", for a change of mind.
    @State private var lastExact: PantryAmount?
    @State private var isAskingToDelete = false
    @State private var history: [PantryEvent] = []

    var body: some View {
        Group {
            if let item = pantry.item(id) {
                page(item)
            } else {
                ContentUnavailableView(
                    "This item is gone", systemImage: "refrigerator",
                    description: Text("Someone in your household may have deleted it."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper)
    }

    private func page(_ item: PantryItem) -> some View {
        List {
            if let message = pantry.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(Color.beet)
                    .listRowBackground(Color.card)
            }
            if let allergens = Allergen.contained(item.allergens) {
                Label(allergens, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Color.ink)
                    .listRowBackground(Color.card)
            }
            Section {
                amount(item)
                Toggle("Track roughly", isOn: Binding(
                    get: { item.amount.isLevel },
                    set: { isOn in
                        if isOn {
                            if !item.amount.isOut { lastExact = item.amount }
                            pantry.edit(id, PantryEdit(amount: .level(item.amount.isOut ? .out : .have)))
                        } else {
                            isEditingAmount = true
                        }
                    }))
                    .tint(Color.accentColor)
            } header: {
                if let category = item.category.flatMap(FoodCategory.title) {
                    Text(category).font(.subheadline).textCase(nil).foregroundStyle(Color.inkSecondary)
                }
            } footer: {
                Text("For salt, oil and spices: have, low or out instead of an amount. Cooking doesn't subtract from them.")
            }
            .listRowBackground(Color.card)
            Section {
                expiry(item)
            } footer: {
                if item.isEstimated { Text("Estimated from the kind of food. The date on the pack is more accurate.") }
            }
            .listRowBackground(Color.card)
            if let product = item.productID {
                Section {
                    NavigationLink(value: PantryRoute.prices(ReceiptProduct(id: product, name: item.name))) {
                        Label("Prices", systemImage: "tag").foregroundStyle(Color.ink)
                    }
                }
                .listRowBackground(Color.card)
            }
            if !history.isEmpty {
                Section("History") { ForEach(history) { historyRow($0) } }
                    .listRowBackground(Color.card)
            }
            Section {
                if !item.amount.isOut {
                    Button("Used up") { take(item, .used) }.foregroundStyle(Color.herb)
                    Button("Thrown away") { take(item, .thrownAway) }.foregroundStyle(Color.beet)
                }
                Button("Delete", role: .destructive) { isAskingToDelete = true }
                    .foregroundStyle(Color.beet)
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(item.name)
        // Without a connection the page is still useful without its history.
        .task(id: pantry.revision) { if let latest = try? await pantry.service.history(of: id) { history = latest } }
        .sheet(isPresented: $isEditingAmount) {
            AmountSheet(
                item: item,
                start: item.amount.isLevel ? .exactStart(last: lastExact, history: history, category: item.category) : nil
            ) { pantry.edit(id, PantryEdit(amount: $0)) }
        }
        .alert("Delete \(item.name)?", isPresented: $isAskingToDelete) {
            Button("Delete", role: .destructive) { Task { if await pantry.delete(id) { dismiss() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For food that was never there.")
        }
    }

    private func take(_ item: PantryItem, _ action: PantryAction) {
        Task { await pantry.take(item, action, toasts: toasts) }
    }

    /// "Thrown away −200 g", "Ana · 28 Dec".
    private func historyRow(_ event: PantryEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FlowLayout {
                Text(event.title).foregroundStyle(Color.ink)
                if let amount = event.amount { Text(amount).monospacedDigit().foregroundStyle(Color.inkSecondary) }
            }
            Text([name(of: event.userID), event.date.formatted(.dateTime.day().month().hour().minute())]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func name(of user: UUID?) -> String? {
        guard let user else { return nil }
        if user == household.household?.currentUserID { return String(localized: "You") }
        return household.household?.members.first { $0.userID == user }?.displayName
    }

    @ViewBuilder
    private func amount(_ item: PantryItem) -> some View {
        switch item.amount {
        case .quantity:
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text("Quantity").frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                Button { isEditingAmount = true } label: {
                    Text(item.amount.text).monospacedDigit().foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Amount: \(item.amount.spoken)")
                .accessibilityHint("Type an exact amount")
                Stepper {
                    Text("Quantity")
                } onIncrement: {
                    step(item, up: true)
                } onDecrement: {
                    step(item, up: false)
                }
                .labelsHidden()
                .accessibilityValue(item.amount.spoken)
            }
        case .level(let level):
            LevelPicker(level: Binding(get: { level }, set: { pantry.edit(id, PantryEdit(amount: .level($0))) }))
        }
    }

    private func step(_ item: PantryItem, up: Bool) {
        let next = item.amount.stepped(up: up)
        if next != item.amount { pantry.edit(id, PantryEdit(amount: next)) }
    }

    @ViewBuilder
    private func expiry(_ item: PantryItem) -> some View {
        if let day = item.expiresOn {
            // The pill goes above the date when both don't fit on a line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text("Expires on")
                    Spacer(minLength: 0)
                    ExpiryPill(day: day, isEstimated: item.isEstimated)
                    datePicker(day)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("Expires on")
                        ExpiryPill(day: day, isEstimated: item.isEstimated)
                    }
                    datePicker(day)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Expires on")
                    ExpiryPill(day: day, isEstimated: item.isEstimated)
                    datePicker(day)
                }
            }
            if !item.isEstimated {
                Button("Remove the date") { pantry.edit(id, PantryEdit(expiry: .unknown)) }
            }
        } else {
            Button("Add an expiry date") { pantry.edit(id, PantryEdit(expiry: .on(Day().adding(days: 7)))) }
        }
    }

    private func datePicker(_ day: Day) -> some View {
        DatePicker(
            "Expires on",
            selection: Binding(get: { day.date }, set: { if Day($0) != day { pantry.edit(id, PantryEdit(expiry: .on(Day($0)))) } }),
            displayedComponents: .date
        )
        .labelsHidden()
    }
}

/// Names for the catalogue's categories (`product.category`).
enum FoodCategory {
    static func title(_ slug: String) -> String? {
        switch slug {
        case "fish_fresh": String(localized: "Fresh fish")
        case "meat_fresh": String(localized: "Fresh meat")
        case "bread": String(localized: "Bread")
        case "leftovers": String(localized: "Leftovers")
        case "dairy_fresh": String(localized: "Dairy")
        case "cheese_soft", "cheese_hard": String(localized: "Cheese")
        case "vegetables_fresh", "vegetables_root": String(localized: "Vegetables")
        case "fruit_fresh": String(localized: "Fruit")
        case "eggs": String(localized: "Eggs")
        case "frozen": String(localized: "Frozen food")
        case "snacks": String(localized: "Snacks")
        case "dry_goods": String(localized: "Dry goods")
        case "drinks": String(localized: "Drinks")
        case "oils_condiments": String(localized: "Oils and condiments")
        case "coffee_tea": String(localized: "Coffee and tea")
        case "canned": String(localized: "Canned food")
        case "spices": String(localized: "Spices")
        default: nil
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack { PantryItemView(id: PreviewPantryService.samples[1].id) }
        .previewEnvironment()
}
#endif
