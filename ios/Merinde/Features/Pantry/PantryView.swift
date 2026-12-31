import SwiftUI

/// Root of the Pantry tab: what's at home, soonest to go bad first
/// ([Pantry](../../../../docs/design/pantry-plan-list.md#pantry-tab-root)).
struct PantryView: View {
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(RemindersModel.self) private var reminders
    @Environment(ReceiptsModel.self) private var receipts

    @State private var search = ""
    @State private var showingAdd = false
    /// Update pantry goes first, then the sheet for the receipt can come.
    @State private var scansReceipt = false
    @State private var editingAmount: PantryItem?
    @State private var showsOut = false

    var body: some View {
        @Bindable var pantry = pantry
        TabRootScaffold(title: "Pantry", path: $pantry.path) {
            list
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Update pantry", systemImage: "plus") { showingAdd = true }
                    }
                }
                .navigationDestination(for: PantryRoute.self) { route in
                    switch route {
                    case .item(let id): PantryItemView(id: id)
                    case .prices(let product): ProductPricesView(product: product)
                    case .useSoon: UseSoonView()
                    }
                }
        }
        .task { await pantry.load() }
        .task { await shoppingList.load() }
        .sheet(isPresented: $showingAdd, onDismiss: {
            if scansReceipt { receipts.startScan() }
            scansReceipt = false
        }) { UpdatePantrySheet(onSaved: offerUndo) { scansReceipt = true } }
        .sheet(item: $editingAmount) { item in
            AmountSheet(item: item) { pantry.edit(item.id, PantryEdit(amount: $0)) }
        }
    }

    private var list: some View {
        List {
            if let message = pantry.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(Color.beet)
                    .listRowBackground(Color.card)
            }
            let sections = pantry.sections(matching: search), missing = missing
            // In the header of the staples, when there are any.
            if !missing.isEmpty, !sections.contains(where: { $0.section == .staples }), search.isEmpty {
                addButton(missing).listRowBackground(Color.card)
            }
            ForEach(sections, id: \.section) { section, items in
                Section {
                    if section != .out || isOutOpen {
                        ForEach(items) { row($0, in: section) }
                    }
                } header: {
                    header(section, items)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { placeholder }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search the pantry")
        .refreshable { await pantry.load() }
    }

    /// A search shows what it found, wherever it is.
    private var isOutOpen: Bool { showsOut || !search.isEmpty }

    private func row(_ item: PantryItem, in section: PantrySection) -> some View {
        NavigationLink(value: PantryRoute.item(item.id)) {
            PantryRow(item: item, section: section) { pantry.edit(item.id, PantryEdit(amount: .level($0))) }
        }
            .listRowBackground(Color.card)
            .swipeActions(edge: .leading) {
                if !item.amount.isOut {
                    Button("Used up", systemImage: "checkmark") { take(item, .used) }.tint(Color.herb)
                }
            }
            .swipeActions(edge: .trailing) {
                if !item.amount.isOut {
                    Button("Thrown away", systemImage: "trash") { take(item, .thrownAway) }.tint(Color.beet)
                }
                Button("Amount", systemImage: "pencil") { editingAmount = item }.tint(Color.inkSecondary)
            }
    }

    private func take(_ item: PantryItem, _ action: PantryAction) {
        Task { await pantry.take(item, action, toasts: toasts) }
    }

    @ViewBuilder
    private func header(_ section: PantrySection, _ items: [PantryItem]) -> some View {
        if section == .useSoon {
            Label { Text(verbatim: "\(section.title) · \(items.count)") } icon: { Image(systemName: "clock") }
                .foregroundStyle(Color.saffron)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
        } else if section == .out {
            Button { withAnimation { showsOut.toggle() } } label: {
                HStack {
                    Text(verbatim: "\(section.title) · \(items.count)")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isOutOpen ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!search.isEmpty)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isOutOpen ? Text("Expanded") : Text("Collapsed"))
        } else if section == .staples {
            let missing = missing
            FlowLayout(isSpread: true) {
                Text(section.title).accessibilityAddTraits(.isHeader)
                if !missing.isEmpty { addButton(missing).font(.footnote.weight(.semibold)) }
            }
        } else {
            Text(section.title)
        }
    }

    /// Low and out, wherever they show, and not on the shopping list yet.
    private var missing: [PantryItem] {
        PantrySection.runningOut(pantry.items).filter { !shoppingList.contains($0.name, productID: $0.productID) }
    }

    private func addButton(_ missing: [PantryItem]) -> some View {
        Button("Add \(missing.count) to list") { addToList(missing) }
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.borderless)
            .disabled(shoppingList.isAdding)
    }

    private func addToList(_ items: [PantryItem]) {
        let foods = items.map { NeededFood(name: $0.name, productID: $0.productID) }
        Task { await shoppingList.add(foods, toasts: toasts) }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch pantry.state {
        case .loading:
            ProgressView()
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't load", systemImage: "exclamationmark.circle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await pantry.load() } }
                    .buttonStyle(.borderedProminent)
            }
        case .loaded where pantry.items.isEmpty:
            ContentUnavailableView {
                Label("Nothing here yet", systemImage: "refrigerator")
            } description: {
                Text("Type or say what you have at home.")
            } actions: {
                Button("Update pantry") { showingAdd = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        case .loaded:
            if !search.isEmpty, pantry.sections(matching: search).isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    private func offerUndo(_ batch: UUID, _ changes: [PantryChange]) {
        let message = changes.allSatisfy(\.isAdd)
            ? String(localized: "Added \(changes.count) items") : String(localized: "\(changes.count) changes")
        toasts.show(message, actionTitle: String(localized: "Undo")) { Task { await pantry.undo(batch) } }
        Task { await reminders.foodAdded(pantry.items) }
    }
}

extension PantryModel {
    /// Uses up or throws away all of an item, and offers Undo, or to try again when it couldn't be saved.
    /// Trying again sends the same batch: it may have been saved already, and Undo has to find it.
    func take(_ item: PantryItem, _ action: PantryAction, batch: UUID = UUID(), toasts: ToastCenter) async {
        switch await take(item.id, action, batch: batch) {
        case .done:
            toasts.show("\(item.name) · \(action.title.localizedLowercase)", actionTitle: String(localized: "Undo")) {
                Task { await self.undo(batch) }
            }
        case .failed:
            toasts.show(String(localized: "Couldn't save the change"), actionTitle: String(localized: "Try again")) {
                Task { await self.take(item, action, batch: batch, toasts: toasts) }
            }
        case .gone:
            toasts.show(String(localized: "This item is gone"), actionTitle: String(localized: "OK")) {}
        case .signedOut: break
        }
    }
}

struct PantryRow: View {
    let item: PantryItem
    let section: PantrySection
    let setLevel: (StockLevel) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the pill goes under the name; the wider level control does so earlier.
        // Outside the staples the control shares its row with a date, so it is always under the name.
        let isRough = item.amount.isLevel
        let isStacked = typeSize.isAccessibilitySize || (isRough && (section != .staples || typeSize >= .xxLarge))
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                if !isRough, section != .out {
                    Text(item.amount.text)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel(item.amount.spoken)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .level(let level) = item.amount {
                FlowLayout(isSpread: true) {
                    LevelControl(level: level, set: setLevel)
                    if section == .useSoon || section == .thisWeek, let day = item.expiresOn {
                        ExpiryPill(day: day, isEstimated: item.isEstimated)
                    }
                }
                .fixedSize(horizontal: !isStacked, vertical: false)
            } else if section != .out, let day = item.expiresOn {
                ExpiryPill(day: day, isEstimated: item.isEstimated)
            }
        }
        .frame(minHeight: 40)
        .modifier(RowAccessibility(item: isRough ? item : nil, showsDate: section != .staples, setLevel: setLevel))
    }
}

/// A link can't hold buttons for VoiceOver, so the levels of rough food are actions.
private struct RowAccessibility: ViewModifier {
    /// Set for food that is tracked roughly.
    let item: PantryItem?
    let showsDate: Bool
    let setLevel: (StockLevel) -> Void

    func body(content: Content) -> some View {
        if let item {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [
                    item.name, item.amount.spoken,
                    showsDate && !item.amount.isOut ? item.expiresOn.map { Expiry.spoken($0, isEstimated: item.isEstimated) } : nil,
                ].compactMap(\.self).joined(separator: ", ")))
                .accessibilityActions {
                    ForEach(StockLevel.allCases, id: \.self) { level in
                        if item.amount != .level(level) { Button(level.title) { setLevel(level) } }
                    }
                }
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

/// Have / Low / Out in one row, each in its own colour.
struct LevelControl: View {
    let level: StockLevel
    let set: (StockLevel) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(StockLevel.allCases, id: \.self) { option in
                let isOn = option == level
                Button { set(option) } label: {
                    Text(option.title)
                        .font(.footnote.weight(.semibold))
                        .fixedSize()
                        .foregroundStyle(isOn ? option.color : Color.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(isOn ? option.color.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        // Three words side by side don't fit any larger.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

#if DEBUG
#Preview {
    PantryView()
        .previewEnvironment()
}
#endif
