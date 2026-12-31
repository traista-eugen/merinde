import SwiftUI

/// Root of the List tab: what the household has to buy, aisle by aisle, made to be ticked with one thumb
/// ([List](../../../../docs/design/pantry-plan-list.md#list-tab-root)).
struct ShoppingListView: View {
    @Environment(ShoppingListModel.self) private var list
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(ReceiptsModel.self) private var receipts
    @Environment(PricesModel.self) private var prices
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editing: ListItem?
    @State private var isComparing = false
    /// The product whose prices show.
    @State private var priced: PricedProduct?
    @State private var asksClear = false
    /// What was bought, for the sheet after shopping.
    @State private var bought: Bought?
    @State private var isFinishing = false
    /// The sheet after shopping goes first, then the one for the receipt can come.
    @State private var scansReceipt = false
    /// The first tick says where it goes.
    @AppStorage("list.explainedTicks") private var hasExplainedTicks = false
    /// Counts own ticks, for the haptic.
    @State private var ticks = 0

    private struct PricedProduct: Identifiable {
        let product: ReceiptProduct
        var id: UUID { product.id }
    }

    /// What the prices of the list depend on.
    private struct PriceKey: Equatable {
        let open: [ListItem]
        let isLoaded: Bool
        let isSent: Bool
        let isOffline: Bool
        let receipts: Int
    }

    private struct Bought: Identifiable {
        let id = UUID()
        let items: [ListItem]
    }

    var body: some View {
        TabRootScaffold(title: "List") {
            content
                .toolbar { toolbar }
                .safeAreaInset(edge: .bottom) { if !list.ticked.isEmpty { doneButton } }
        }
        .sheet(item: $bought, onDismiss: {
            if scansReceipt { receipts.startScan() }
            scansReceipt = false
        }) { DoneShoppingSheet(items: $0.items) { scansReceipt = true } }
        .task { await list.load() }
        .task(id: PriceKey(
            open: list.open, isLoaded: list.state == .loaded, isSent: list.unsent.isEmpty, isOffline: isOffline, receipts: receipts.revision)
        ) {
            // The backend only counts what it knows is still to buy.
            guard list.state == .loaded, list.unsent.isEmpty || isOffline else { return }
            await prices.loadList(for: list.open, canAsk: !isOffline)
        }
        .sheet(isPresented: $isComparing) { CompareShopsSheet() }
        .sheet(item: $priced) { priced in
            NavigationStack {
                ProductPricesView(product: priced.product)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.priced = nil } } }
            }
        }
        .sheet(item: $editing) { item in
            ListAmountSheet(item: item) { quantity, unit in
                Task { await list.setAmount(item.id, quantity: quantity, unit: unit) }
            }
        }
        .confirmationDialog("Clear the ticked items?", isPresented: $asksClear, titleVisibility: .visible) {
            Button("Clear ticked", role: .destructive) {
                Task { await list.clearTicked() }
            }
        } message: {
            Text("They go from the list for everyone in your household. The food stays in the pantry.")
        }
        .sensoryFeedback(.impact, trigger: ticks)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !list.items.isEmpty {
                Menu("More", systemImage: "ellipsis") {
                    if !list.open.isEmpty { ShareLink("Share as text", item: list.text) }
                    if !list.ticked.isEmpty {
                        Button("Clear ticked", systemImage: "trash", role: .destructive) { asksClear = true }
                    }
                }
            }
        }
    }

    private var content: some View {
        List {
            Section {
                ListAddField { add($0) }
                ForEach(list.entries) { entry($0) }
                if let message = list.errorMessage {
                    Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.beet)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if isOffline { Section { banner } }
            if let known = prices.list, let cheapest = known.cheapestShop {
                Section {
                    Button { isComparing = true } label: { CheapestShopCard(prices: known, cheapest: cheapest) }.buttonStyle(.plain)
                }
                .listRowBackground(Color.card.overlay(Color.herb.opacity(0.12)))
            }
            ForEach(list.aisles, id: \.aisle) { aisle, items in
                Section(aisle.title) { ForEach(items) { row($0) } }
            }
            if !list.ticked.isEmpty {
                Section { ForEach(list.ticked) { row($0) } } header: { Text("In the cart · \(list.ticked.count)") }
            }
            placeholder
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await list.load() }
        // Also when someone else changes the list.
        .animation(reduceMotion ? nil : .snappy, value: list.items)
        .animation(reduceMotion ? nil : .snappy, value: list.entries)
    }

    private var doneButton: some View {
        VStack(spacing: 6) {
            Button {
                isFinishing = true
                Task {
                    if let items = await list.finishShopping(), !items.isEmpty { bought = Bought(items: items) }
                    isFinishing = false
                }
            } label: {
                Text("Done shopping").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isOffline || isFinishing)
            if isOffline { Text("Needs internet").font(.footnote).foregroundStyle(Color.inkSecondary) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.paper)
        // Pinned, so at the largest sizes it would hide what it is about.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { toasts.lift = $0 }
        .onDisappear { toasts.lift = 0 }
    }

    private var isOffline: Bool { !connectivity.isOnline || list.isWaiting }

    private var banner: some View {
        Label("Offline. Ticks are saved on this phone and sync when you're back online.", systemImage: "wifi.slash")
            .font(.subheadline)
            .foregroundStyle(Color.saffron)
            .listRowBackground(Color.saffron.opacity(0.14))
    }

    // Under the field, which stays usable.
    @ViewBuilder
    private var placeholder: some View {
        switch list.state {
        case .loading where list.items.isEmpty:
            ProgressView().frame(maxWidth: .infinity).padding(.top, 80).listRowBackground(Color.clear)
        case .failed(let message) where list.items.isEmpty:
            ContentUnavailableView {
                Label("Couldn't load", systemImage: "exclamationmark.circle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await list.load() } }.buttonStyle(.borderedProminent)
            }
            .listRowBackground(Color.clear)
        case .loaded where list.items.isEmpty && list.entries.isEmpty:
            ContentUnavailableView(
                "The list is empty", systemImage: "checklist", description: Text("Plan the next days to fill it, or add items above."))
                .listRowBackground(Color.clear)
        default: EmptyView()
        }
    }

    // MARK: Rows

    private func row(_ item: ListItem) -> some View {
        let adder = list.justAdded.contains(item.id) ? other(item.addedBy) : nil
        return Button { toggle(item) } label: { 
            ListRow(
                item: item, ticker: item.isTicked ? member(item.tickedBy) : nil, adder: adder,
                isUnsent: isOffline && list.unsent[item.id] != nil)
         }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.card.overlay(adder == nil ? Color.clear : Color.herb.opacity(0.14)))
            .swipeActions(edge: .trailing) { if !item.isTicked { actions(for: item) } }
            .contextMenu {
                if let product = item.productID {
                    Button("Prices", systemImage: "tag") { priced = PricedProduct(product: ReceiptProduct(id: product, name: item.name)) }
                }
                if !item.isTicked { actions(for: item) }
            }
    }

    /// Nil for someone who left the household.
    private func member(_ id: UUID?) -> ListRow.Person? {
        guard let home = household.household, let member = home.members.first(where: { $0.userID == id }) else { return nil }
        return ListRow.Person(name: home.shownName(of: member), initials: member.initials)
    }

    private func other(_ id: UUID?) -> ListRow.Person? {
        id == household.household?.currentUserID ? nil : member(id)
    }

    @ViewBuilder
    private func actions(for item: ListItem) -> some View {
        Button("Remove", systemImage: "trash", role: .destructive) {
            Task { await list.remove(item, toasts: toasts) }
        }
        .tint(Color.beet)
        Button("Amount", systemImage: "pencil") { editing = item }.tint(Color.inkSecondary)
    }

    private func toggle(_ item: ListItem) {
        ticks += 1
        list.setTicked(item.id, !item.isTicked)
        guard !item.isTicked, item.isFood, !hasExplainedTicks else { return }
        hasExplainedTicks = true
        toasts.show(String(localized: "Ticked items go to the pantry"), actionTitle: String(localized: "Undo")) {
            list.setTicked(item.id, false)
        }
    }

    // MARK: Adding

    private func add(_ text: String) {
        list.add(text, reader: pantry.service, toasts: toasts)
    }

    @ViewBuilder
    private func entry(_ entry: ListEntry) -> some View {
        switch entry.status {
        case .adding:
            HStack(spacing: 8) {
                ProgressView().accessibilityHidden(true)
                Text("Adding “\(entry.text)”…").lineLimit(2)
            }
            .font(.subheadline)
            .foregroundStyle(Color.inkSecondary)
            .padding(.horizontal, 16)
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't add “\(entry.text)”").font(.headline).foregroundStyle(Color.beet)
                Text(failure.listExplanation).font(.subheadline).foregroundStyle(Color.inkSecondary)
                FlowLayout {
                    Button("Add as written") {
                        list.addAsWritten(entry, toasts: toasts)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Try again") {
                        list.retry(entry, reader: pantry.service, toasts: toasts)
                    }
                    .buttonStyle(.bordered)
                    Button("Dismiss") { list.dismiss(entry) }.buttonStyle(.bordered)
                }
                .font(.subheadline.weight(.semibold))
                .buttonBorderShape(.capsule)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// After shopping: what went to the pantry.
struct DoneShoppingSheet: View {
    let items: [ListItem]
    /// The person wants to scan the receipt. The sheet closes by itself.
    let onScan: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var foods: [ListItem] { items.filter(\.isFood) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.herb)
                    .accessibilityHidden(true)
                Text(foods.isEmpty ? String(localized: "All done") : String(localized: "\(foods.count) items went to the pantry"))
                    .font(.title2.weight(.semibold))
                    .fontDesign(.serif)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                FlowLayout(isCentered: true) {
                    ForEach(foods) { Pill(text: $0.name, color: .herb) }
                }
                if !foods.isEmpty {
                    Text("Their expiry dates are estimates. You can change them in the pantry.")
                        .font(.subheadline)
                        .foregroundStyle(Color.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                Text("Scan the receipt to record what you paid.")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button {
                    onScan()
                    dismiss()
                } label: { Label("Scan receipt", systemImage: "doc.text.viewfinder").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { dismiss() } label: { Text("Not now").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .padding(16)
            .background(Color.paper)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
        .presentationDetents([.medium, .large])
    }
}

/// One thing to buy. The whole row ticks it.
private struct ListRow: View {
    struct Person {
        let name: String
        let initials: String
    }

    let item: ListItem
    var ticker: Person?
    /// Someone else who just added it.
    var adder: Person?
    /// Its last tick or untick is only on this phone.
    var isUnsent = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: item.isTicked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(item.isTicked ? Color.herb : Color.inkSecondary)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        name.lineLimit(1)
                        who.lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    amount
                }
                VStack(alignment: .leading, spacing: 2) {
                    name
                    amount
                    who
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isUnsent {
                Image(systemName: "arrow.triangle.2.circlepath").font(.subheadline).foregroundStyle(Color.saffron)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.name, Amount.spoken(item.quantity, item.unit?.rawValue)].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue([item.isTicked ? String(localized: "In the cart") : nil, ticker?.name, addedText, isUnsent ? String(localized: "Not sent yet") : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(item.isTicked ? [.isButton, .isSelected] : .isButton)
    }

    private var addedText: String? { adder.map { String(localized: "\($0.name) added") } }

    @ViewBuilder
    private var who: some View {
        if let ticker {
            HStack(spacing: 6) {
                InitialsCircle(initials: ticker.initials, size: 20, background: .paper)
                Text(ticker.name)
            }
            .font(.subheadline)
            .foregroundStyle(Color.inkSecondary)
        } else if let addedText {
            Text(addedText).font(.subheadline).foregroundStyle(Color.herb)
        }
    }

    private var name: some View {
        Text(item.name)
            .font(.headline)
            .strikethrough(item.isTicked)
            .foregroundStyle(item.isTicked ? Color.inkSecondary : Color.ink)
    }

    @ViewBuilder
    private var amount: some View {
        if let text = item.amountText {
            Text(text).font(.subheadline).monospacedDigit().foregroundStyle(Color.inkSecondary)
        }
    }
}

/// Where items are typed or dictated. Return adds them, and more can follow at once.
private struct ListAddField: View {
    let onAdd: (String) -> Void

    @Environment(Connectivity.self) private var connectivity
    @State private var text = ""
    @State private var dictation = Dictation()
    @FocusState private var isFocused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool { trimmed.unicodeScalars.count > QuickAddModel.maxLength }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField(
                    "Add items…", text: $text, prompt: connectivity.isOnline ? Text("Add items…") : Text("Needs internet"), axis: .vertical
                )
                .lineLimit(1...4)
                .accessibilityLabel("Add items…")
                .focused($isFocused)
                .disabled(dictation.isOn || !connectivity.isOnline)
                .submitLabel(.done)
                .padding(.vertical, 13)
                // Return adds. Some versions of iOS add a line in a field that grows instead.
                .onSubmit(submit)
                .onChange(of: text) { old, new in
                    guard new.contains("\n"), new.count == old.count + 1, !dictation.isOn else { return }
                    text = new.replacingOccurrences(of: "\n", with: "")
                    submit()
                }
                if !trimmed.isEmpty, !dictation.isOn {
                    Button("Add", systemImage: "arrow.up.circle.fill", action: submit)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 36))
                        .buttonStyle(.borderless)
                        .frame(width: 44, height: 48)
                        .disabled(isTooLong || !connectivity.isOnline)
                } else {
                    MicButton(dictation: dictation, text: $text, size: 40) { isFocused = false }
                        .padding(.vertical, 4)
                        .disabled(!connectivity.isOnline)
                }
            }
            .foregroundStyle(Color.ink)
            .padding(.leading, 18)
            .padding(.trailing, 4)
            .background(Color.card, in: shape)
            .overlay { if isFocused { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) } }
            if dictation.isOn || dictation.failure != nil {
                DictationStatus(dictation: dictation).frame(maxWidth: .infinity)
            }
            if isTooLong {
                Label("That's too long. Add it in two parts.", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.beet)
            }
        }
    }

    private func submit() {
        guard !trimmed.isEmpty, !isTooLong, connectivity.isOnline else { return }
        onAdd(trimmed)
        text = ""
        isFocused = true
    }
}

/// How much of an item to buy. An empty field means "some".
private struct ListAmountSheet: View {
    let item: ListItem
    let onSave: (Double?, PantryUnit?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var quantity: String
    @State private var unit: PantryUnit
    @FocusState private var isFocused: Bool

    init(item: ListItem, onSave: @escaping (Double?, PantryUnit?) -> Void) {
        self.item = item
        self.onSave = onSave
        _quantity = State(initialValue: item.quantity.map(Amount.editable) ?? "")
        _unit = State(initialValue: item.unit ?? .pc)
    }

    private var isEmpty: Bool { quantity.trimmingCharacters(in: .whitespaces).isEmpty }
    private var value: Double? { Amount.parse(quantity).flatMap { (0.001...999_999).contains($0) ? $0 : nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Amount") {
                        TextField("Amount", text: $quantity, prompt: Text("some"))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($isFocused)
                    }
                    Picker("Unit", selection: $unit) {
                        ForEach(PantryUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(isEmpty)
                } footer: {
                    if !isEmpty, value == nil {
                        Text("This amount doesn't look right.").foregroundStyle(Color.beet)
                    }
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(value, value == nil ? nil : unit)
                        dismiss()
                    }
                    .disabled(!isEmpty && value == nil)
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension AIFailure {
    var listExplanation: String {
        switch self {
        case .unusableAnswer: String(localized: "Merinde found nothing to buy in it.")
        default: pantryExplanation
        }
    }
}

#if DEBUG
#Preview {
    ShoppingListView()
        .previewEnvironment()
}
#endif
