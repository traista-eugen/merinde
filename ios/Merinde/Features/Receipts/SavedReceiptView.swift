import SwiftUI

/// A saved receipt. It can only be read, or deleted.
struct SavedReceiptView: View {
    let id: ReceiptInfo.ID
    /// Not where it is only shown to compare.
    var canDelete = true
    /// A line opens what its product costs. Only in the Spending tab, which knows the way.
    var opensProducts = false

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    @State private var receipt: Receipt?
    @State private var failure: String?
    @State private var asksDelete = false
    @State private var isDeleting = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle(receipt?.info.shop ?? String(localized: "Receipt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canDelete, receipt != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Delete receipt", systemImage: "trash", role: .destructive) { asksDelete = true }.disabled(isDeleting)
                    }
                }
            }
            .confirmationDialog("Delete this receipt?", isPresented: $asksDelete, titleVisibility: .visible) {
                Button("Delete it, keep the food", role: .destructive) { delete(undoPantry: false) }
                Button("Delete it and its food", role: .destructive) { delete(undoPantry: true) }
            } message: {
                Text("It goes for everyone in your household. With its food, what is left of what it put in the pantry goes too, but not what you ticked on the list. The prices it shared stay, without your name.")
            }
            .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let receipt {
            list(receipt)
        } else if let failure {
            ContentUnavailableView {
                Label("Couldn't load", systemImage: "exclamationmark.circle")
            } description: {
                Text(failure)
            } actions: {
                Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
            }
        } else {
            ProgressView()
        }
    }

    private func list(_ receipt: Receipt) -> some View {
        let info = receipt.info
        return List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Money.text(info.total, info.currency)).font(.largeTitle.bold()).fontDesign(.serif).monospacedDigit()
                    Text(ReceiptText.place(info.branch, info.date, info.time)).font(.subheadline).foregroundStyle(Color.inkSecondary)
                    if info.saved > 0 {
                        Text("saved \(Money.plain(info.saved))").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Color.herb)
                    }
                    if let text = savedBy(info.createdBy) { Text(text).font(.footnote).foregroundStyle(Color.inkSecondary) }
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(Array(receipt.lines.enumerated()), id: \.offset) { row($0.element, info.currency) }
            } footer: {
                if receipt.difference != 0 { Text(ReceiptText.difference(receipt.difference, info.currency)) }
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .disabled(isDeleting)
    }

    @ViewBuilder
    private func row(_ line: SavedReceiptLine, _ currency: String) -> some View {
        if opensProducts, line.kind == .item, let product = line.productID {
            NavigationLink(value: SpendingRoute.product(ReceiptProduct(id: product, name: line.name))) { content(of: line, currency) }
        } else {
            content(of: line, currency)
        }
    }

    private func content(of line: SavedReceiptLine, _ currency: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if !line.rawText.isEmpty { Text(line.rawText).font(.caption.monospaced()).foregroundStyle(Color.inkSecondary) }
                Text([line.name, line.amountText].compactMap(\.self).joined(separator: " · ")).font(.headline)
                if let price = line.unitPriceText(currency) { Text(price).font(.footnote).monospacedDigit().foregroundStyle(Color.inkSecondary) }
                if line.discount > 0 { DiscountTag(label: line.discountLabel, discount: line.discount) }
                if let stock = line.stock {
                    Text(stock == .added ? "Went to the pantry" : "In the pantry since you ticked it").font(.footnote).foregroundStyle(Color.herb)
                }
            }
            Spacer(minLength: 0)
            ReceiptPrice(kind: line.kind, paid: line.paid, discount: line.discount)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ReceiptPrice.spoken(line.kind, paid: line.paid, discount: line.discount, currency: currency))
        }
        .accessibilityElement(children: .combine)
    }

    private func savedBy(_ id: UUID?) -> String? {
        guard let home = household.household, let member = home.members.first(where: { $0.userID == id }) else { return nil }
        if id == home.currentUserID { return String(localized: "Saved by you") }
        return String(localized: "Saved by \(home.shownName(of: member))")
    }

    private func load() async {
        failure = nil
        do {
            receipt = try await receipts.service.receipt(id)
        } catch where error.isRefusal(.gone) {
            failure = String(localized: "This receipt was deleted.")
            await receipts.load()
        } catch {
            if !Task.isCancelled {
                failure = AIFailure(error) == .offline
                    ? String(localized: "Needs internet. Check your connection and try again.") : String(localized: "Couldn't load the receipt. Try again.")
            }
        }
    }

    private func delete(undoPantry: Bool) {
        isDeleting = true
        Task {
            let isDone = await receipts.delete(id, undoPantry: undoPantry)
            isDeleting = false
            guard isDone else {
                return toasts.show(String(localized: "Couldn't delete the receipt"), actionTitle: String(localized: "Try again")) { delete(undoPantry: undoPantry) }
            }
            dismiss()
            toasts.show(String(localized: "Receipt deleted"), actionTitle: String(localized: "OK")) {}
            if undoPantry { await pantry.load() }
        }
    }
}

extension SavedReceiptLine {
    var amountText: String? { unit.flatMap { ReceiptLine.amount(quantity, $0, pack?.text, Amount.exact) } }

    /// "34,75 RON/kg"
    func unitPriceText(_ currency: String) -> String? {
        guard let unitPrice, let priceUnit else { return nil }
        return Money.text(unitPrice, currency) + "/" + (priceUnit == .pc ? String(localized: "piece") : priceUnit.rawValue)
    }
}

#if DEBUG
#Preview {
    NavigationStack { SavedReceiptView(id: UUID()) }
        .previewEnvironment()
}
#endif
