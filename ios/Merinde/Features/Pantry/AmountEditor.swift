import SwiftUI

/// The fields for how much there is: a number with a unit, or have / low / out. For a `Form`.
struct AmountSection: View {
    @Binding var amount: PantryAmount
    let isValid: Bool
    let allowsLevels: Bool

    @State private var quantity: String
    @State private var unit: PantryUnit
    @State private var level: StockLevel
    @State private var isRough: Bool

    init(amount: Binding<PantryAmount>, isValid: Bool, allowsLevels: Bool = true) {
        _amount = amount
        self.isValid = isValid
        self.allowsLevels = allowsLevels
        switch amount.wrappedValue {
        case .quantity(let value, let unit):
            _quantity = State(initialValue: Amount.editable(value))
            _unit = State(initialValue: unit)
            _level = State(initialValue: .have)
            _isRough = State(initialValue: false)
        case .level(let level):
            _quantity = State(initialValue: "")
            _unit = State(initialValue: .pc)
            _level = State(initialValue: level)
            _isRough = State(initialValue: true)
        }
    }

    var body: some View {
        Section {
            if allowsLevels {
                Toggle("No exact amount", isOn: $isRough)
                    .tint(Color.accentColor)
            }
            if isRough {
                LevelPicker(level: $level)
            } else {
                LabeledContent("Amount") {
                    TextField("Amount", text: $quantity, prompt: Text(verbatim: "1"))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                Picker("Unit", selection: $unit) {
                    ForEach(PantryUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
        } header: {
            Text("Amount")
        } footer: {
            if !isValid {
                Text("This amount doesn't look right.").foregroundStyle(Color.beet)
            }
        }
        .listRowBackground(Color.card)
        .onChange(of: [quantity, unit.rawValue, level.rawValue, "\(isRough)"]) {
            // Nothing readable in the field is no amount at all, not zero: -1 is never valid.
            amount = isRough ? .level(level) : .quantity(Amount.parse(quantity) ?? -1, unit)
        }
    }
}

struct LevelPicker: View {
    @Binding var level: StockLevel

    var body: some View {
        Picker("How much is left", selection: $level) {
            ForEach(StockLevel.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

/// Writes down how much of an item there is now.
struct AmountSheet: View {
    let name: String
    let onSave: (PantryAmount) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var amount: PantryAmount

    /// `startsExact` asks for a number, for food that is tracked roughly now.
    init(item: PantryItem, startsExact: Bool = false, onSave: @escaping (PantryAmount) -> Void) {
        name = item.name
        self.onSave = onSave
        _amount = State(initialValue: startsExact ? .quantity(1, .pc) : item.amount)
    }

    var body: some View {
        NavigationStack {
            Form { AmountSection(amount: $amount, isValid: amount.canBeSet) }
                .scrollContentBackground(.hidden)
                .background(Color.paper)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            onSave(amount)
                            dismiss()
                        }
                        .disabled(!amount.canBeSet)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}
