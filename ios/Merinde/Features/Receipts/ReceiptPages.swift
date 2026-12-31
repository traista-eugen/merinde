import SwiftUI

/// A typed amount of money. What isn't one is said, and never used.
private struct MoneyField: View {
    let title: LocalizedStringKey
    @Binding var amount: Int?
    @State private var text: String

    init(_ title: LocalizedStringKey, amount: Binding<Int?>) {
        self.title = title
        _amount = amount
        _text = State(initialValue: amount.wrappedValue.map { Money.editable($0) } ?? "")
    }

    private var isWrong: Bool { Money.parse(text) == nil && !text.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField(title, text: $text, prompt: Text(verbatim: Money.plain(0)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
            }
            if isWrong { Text("This amount doesn't look right.").font(.footnote).foregroundStyle(Color.beet) }
        }
        .onChange(of: text) { amount = Money.parse(text) }
    }
}

/// Corrects the shop, the date and the total.
struct ReceiptHeaderPage: View {
    let draft: ReceiptDraft
    @Environment(ReceiptsModel.self) private var receipts

    private static let countries: [String] = [
        "RO", "AT", "BE", "BG", "CY", "CZ", "DE", "DK", "EE", "ES", "FI", "FR", "GR", "HR", "HU", "IE", "IT", "LT", "LU", "LV", "MD", "MT", "NL", "PL",
        "PT", "SE", "SI", "SK",
    ]
    private static let currencies = ["RON", "EUR", "BGN", "CZK", "DKK", "HUF", "MDL", "PLN", "SEK"]

    var body: some View {
        Form {
            Section("Shop") {
                TextField("Shop", text: text(\.chain), prompt: Text("Shop, such as Lidl"))
                    .accessibilityLabel("Shop")
                TextField("Street or branch", text: text(\.branch))
                    .accessibilityLabel("Street or branch")
            }
            .listRowBackground(Color.card)
            Section("When") {
                if draft.date == nil {
                    Button("Pick the date") { change { $0.date = Day() } }
                } else {
                    DatePicker(
                        "Date", selection: Binding(get: { (draft.date ?? Day()).date }, set: { day in change { $0.date = Day(day) } }),
                        in: ...Day().adding(days: 1).date, displayedComponents: .date)
                }
                Toggle("Time", isOn: Binding(get: { draft.time != nil }, set: { isOn in change { $0.time = isOn ? TimeOfDay(minutes: 720) : nil } }))
                    .tint(Color.accentColor)
                if draft.time != nil {
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                }
            }
            .listRowBackground(Color.card)
            Section("Total") {
                MoneyField("Total", amount: Binding(get: { draft.total }, set: { total in change { $0.total = total } }))
                Picker("Currency", selection: Binding(get: { draft.currency }, set: { currency in change { $0.currency = currency } })) {
                    if draft.currency == nil { Text("Pick one").tag(String?.none) }
                    ForEach(options(Self.currencies, draft.currency), id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                }
                Picker("Country", selection: Binding(get: { draft.country }, set: { country in change { $0.country = country } })) {
                    if draft.country == nil { Text("Pick one").tag(String?.none) }
                    ForEach(options(Self.countries, draft.country), id: \.self) { code in
                        Text(verbatim: Locale.current.localizedString(forRegionCode: code) ?? code).tag(String?.some(code))
                    }
                }
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .navigationTitle("Shop, date and total")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// What was read stays a choice.
    private func options(_ known: [String], _ read: String?) -> [String] { known + (read.map { known.contains($0) ? [] : [$0] } ?? []) }

    private func change(_ change: (inout ReceiptDraft) -> Void) { receipts.change(draft.id, change) }

    private func text(_ key: WritableKeyPath<ReceiptDraft, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { text in
            change { $0[keyPath: key] = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text }
        })
    }

    /// The picker has the phone's time zone, and the receipt has none.
    private var time: Binding<Date> {
        Binding(get: { (draft.time ?? TimeOfDay(minutes: 720)).on(Day()) }, set: { date in change { $0.time = TimeOfDay(date) } })
    }
}

/// Corrects one line: what it is, how much, what it cost and whether it goes to the pantry.
struct ReceiptLinePage: View {
    let draft: ReceiptDraft
    let id: ReceiptLine.ID
    @Binding var path: [ReceiptSheet.Page]

    @Environment(ReceiptsModel.self) private var receipts

    var body: some View {
        if let line = draft.lines.first(where: { $0.id == id }) {
            Form {
                if !line.rawText.isEmpty {
                    Section("On the receipt") { Text(line.rawText).font(.callout.monospaced()).textSelection(.enabled) }
                        .listRowBackground(Color.card)
                }
                if line.kind == .item {
                    product(line)
                    amount(line)
                }
                price(line)
                if line.kind == .item { pantry(line) }
                Section {
                    Button("Leave this line out", role: .destructive) {
                        path.removeAll()
                        receipts.change(draft.id) { $0.lines.removeAll { $0.id == id } }
                    }
                    .foregroundStyle(Color.beet)
                } footer: {
                    Text("For a line that is there twice, or isn't on the receipt.")
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .navigationTitle(line.name.isEmpty ? String(localized: "New line") : line.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func change(_ change: (inout ReceiptLine) -> Void) { receipts.change(draft.id) { $0.change(id, change) } }

    private func binding<Value>(_ line: ReceiptLine, _ key: WritableKeyPath<ReceiptLine, Value>) -> Binding<Value> {
        Binding(get: { line[keyPath: key] }, set: { value in change { $0[keyPath: key] = value } })
    }

    private func product(_ line: ReceiptLine) -> some View {
        Section("Product") {
            NavigationLink(value: ReceiptSheet.Page.match(id)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.name.isEmpty ? String(localized: "Choose what it is") : line.name).font(.headline)
                    if !line.hiddenAllergens.isEmpty { ReceiptAllergenNote(allergens: line.hiddenAllergens) }
                }
            }
        }
        .listRowBackground(Color.card)
    }

    private func amount(_ line: ReceiptLine) -> some View {
        Section {
            NumberField("Quantity", value: line.quantity) { value in change { $0.quantity = value } }
            Picker("Unit", selection: binding(line, \.unit)) { ForEach(PantryUnit.allCases, id: \.self) { Text($0.title).tag($0) } }
            if line.unit == .pc { PackEditor(line: line) { pack in change { $0.pack = pack } } }
        } header: {
            Text("Amount")
        } footer: {
            if line.unit == .pc { Text("With the size of one pack, Merinde can compare the price per kilo or litre. Leave it out if you don't know it.") }
        }
        .listRowBackground(Color.card)
    }

    private func price(_ line: ReceiptLine) -> some View {
        Section {
            // Nothing readable stays what it was.
            MoneyField("Paid", amount: Binding(get: { line.paid }, set: { paid in if let paid { change { $0.paid = paid } } }))
            if line.kind == .item {
                MoneyField("Discount", amount: Binding(get: { line.discount == 0 ? nil : line.discount }, set: { discount in change { $0.discount = discount ?? 0 } }))
                Toggle("With a loyalty card", isOn: binding(line, \.usesLoyaltyCard)).tint(Color.accentColor)
            }
        } header: {
            Text("Price of the line")
        } footer: {
            if line.kind == .item { Text("What you paid, after the discount.") }
            if line.kind == .return { Text("Given back to you, so it is taken off the total.") }
        }
        .listRowBackground(Color.card)
    }

    @ViewBuilder
    private func pantry(_ line: ReceiptLine) -> some View {
        if let ticked = line.tickedID {
            Section {
                let name = draft.ticked.first { $0.id == ticked }?.text
                Text(name.map { String(localized: "Already added from the list: \($0)") } ?? String(localized: "Already added from the list"))
                    .foregroundStyle(Color.herb)
                Button("It isn't that one") { change { $0.link(to: nil) } }
            } header: {
                Text("Pantry")
            }
            .listRowBackground(Color.card)
        } else {
            Section("Pantry") {
                Toggle("Add to pantry", isOn: binding(line, \.goesToPantry)).tint(Color.accentColor)
            }
            .listRowBackground(Color.card)
            if line.isFood, !draft.unmatchedTicks.isEmpty {
                Section {
                    ForEach(draft.unmatchedTicks) { food in
                        Button { change { $0.link(to: food.id) } } label: { Label(food.text, systemImage: "checkmark.circle") }
                    }
                } header: {
                    Text("This is that one")
                } footer: {
                    Text("You ticked these on the list around that day. Tap the one that is this line, so it isn't in the pantry twice.")
                }
                .listRowBackground(Color.card)
            }
        }
    }
}

private struct NumberField: View {
    let title: LocalizedStringKey
    let onChange: (Double) -> Void
    @State private var text: String

    init(_ title: LocalizedStringKey, value: Double?, onChange: @escaping (Double) -> Void) {
        (self.title, self.onChange) = (title, onChange)
        _text = State(initialValue: value.map(Amount.editable) ?? "")
    }

    private var value: Double? { Amount.parse(text).flatMap { (0.001...100_000).contains($0) ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField(title, text: $text, prompt: Text(verbatim: "1"))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
            if value == nil, !text.isEmpty { Text("This amount doesn't look right.").font(.footnote).foregroundStyle(Color.beet) }
        }
        .onChange(of: text) { if let value { onChange(value) } }
    }
}

/// What one pack holds: a size seen before, or another one.
private struct PackEditor: View {
    let line: ReceiptLine
    let onPick: (Pack?) -> Void
    @State private var text: String
    @State private var unit: PantryUnit

    init(line: ReceiptLine, onPick: @escaping (Pack?) -> Void) {
        (self.line, self.onPick) = (line, onPick)
        let own = line.pack.flatMap { $0 == .piece ? nil : $0 }
        _text = State(initialValue: own.map { Amount.editable($0.amount) } ?? "")
        _unit = State(initialValue: own?.unit ?? .g)
    }

    private var typed: Pack? { Amount.parse(text).map { Pack(amount: $0, unit: unit) }.flatMap { $0.isValid ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("One pack holds")
            FlowLayout {
                ForEach(line.packs.filter { $0 != .piece }, id: \.self) { pack in choice(pack.text ?? "", pack) }
                choice(String(localized: "By the piece"), .piece)
            }
        }
        LabeledContent("Other size") {
            TextField("Other size", text: $text, prompt: Text(verbatim: "400"))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
        }
        Picker("Unit of the pack", selection: $unit) { ForEach(PantryUnit.allCases, id: \.self) { Text($0.title).tag($0) } }
            .onChange(of: [text, unit.rawValue]) {
                // An emptied field takes the size away. One that isn't a number changes nothing.
                if let typed { onPick(typed) } else if text.isEmpty, line.pack != .piece { onPick(nil) }
            }
    }

    private func choice(_ title: String, _ pack: Pack) -> some View {
        let isOn = line.pack == pack
        return Button(title) {
            onPick(isOn ? nil : pack)
            text = isOn || pack == .piece ? "" : Amount.editable(pack.amount)
            if pack != .piece { unit = pack.unit }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(isOn ? Color.accentColor : Color.inkSecondary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Says what a line is: a product from the catalogue, or a new one
/// ([Fix match](../../../../docs/design/scanning-spending.md#fix-match-sheet-medium--large)).
struct FixMatchPage: View {
    let draft: ReceiptDraft
    let id: ReceiptLine.ID

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var found: [FoundProduct] = []
    /// What `found` answers. Nil before the first answer.
    @State private var answered: String?
    @State private var hasFailed = false
    @State private var retries = 0

    private var line: ReceiptLine? { draft.lines.first { $0.id == id } }
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isNameValid: Bool { (1...ReceiptLine.maxNameLength).contains(trimmed.unicodeScalars.count) }
    /// The server looks from two letters on.
    private var canSearch: Bool { trimmed.count >= 2 && isNameValid }
    /// A second one with the same name would only be in the way.
    private var isThereAlready: Bool { found.contains { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame } }

    var body: some View {
        List {
            if let line {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        if !line.rawText.isEmpty { Text(line.rawText).font(.subheadline.weight(.semibold).monospaced()) }
                        Text([Money.plain(line.paid), draft.chain].compactMap(\.self).joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(Color.inkSecondary)
                        // All that it names: the choice below depends on it.
                        if !line.allergens.isEmpty { ReceiptAllergenNote(allergens: line.allergens) }
                    }
                }
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(found) { product in row(product) }
                if !connectivity.isOnline {
                    Text("Searching needs internet. You can still give it a new name.").font(.subheadline).foregroundStyle(Color.inkSecondary)
                } else if hasFailed {
                    Button("Couldn't search. Try again") { retries += 1 }.foregroundStyle(Color.beet)
                } else if canSearch, answered != trimmed {
                    ProgressView().frame(maxWidth: .infinity)
                } else if canSearch, found.isEmpty {
                    Text("Nothing found").foregroundStyle(Color.inkSecondary)
                }
                if isNameValid, !isThereAlready {
                    Button {
                        change { $0.choose(new: trimmed) }
                        dismiss()
                    } label: {
                        Label("New product “\(trimmed)”", systemImage: "plus")
                    }
                }
            } footer: {
                if let chain = draft.chain, line?.rawText.isEmpty == false {
                    Text("You'll see this name from now on. Others at \(chain) do once most say so.")
                }
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search products")
        .navigationTitle("Fix match")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if query.isEmpty { query = line?.name ?? "" } }
        .task(id: "\(trimmed)|\(retries)|\(connectivity.isOnline)") { await search() }
    }

    private func change(_ change: (inout ReceiptLine) -> Void) { receipts.change(draft.id) { $0.change(id, change) } }

    private func row(_ product: FoundProduct) -> some View {
        let hidden = line?.allergens.filter { !product.allergens.contains($0) } ?? []
        return Button {
            change { $0.choose(product) }
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.name).foregroundStyle(Color.ink)
                    if !hidden.isEmpty { ReceiptAllergenNote(allergens: hidden) }
                }
                Spacer(minLength: 8)
                if line?.product?.id == product.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(line?.product?.id == product.id ? .isSelected : [])
    }

    private func search() async {
        hasFailed = false
        guard canSearch else { return (found, answered) = ([], nil) }
        guard connectivity.isOnline else { return }
        let query = trimmed
        // While somebody types.
        if answered != nil { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled else { return }
        do {
            let products = try await receipts.service.products(matching: query, on: draft.date)
            if !Task.isCancelled { (found, answered) = (products, query) }
        } catch {
            if !Task.isCancelled { (hasFailed, found) = (true, []) }
        }
    }
}
