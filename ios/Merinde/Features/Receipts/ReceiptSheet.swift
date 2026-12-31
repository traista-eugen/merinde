import SwiftUI

/// Scanning a receipt and checking what was read ([Review receipt](../../../../docs/design/scanning-spending.md#review-receipt-sheet-large)).
/// Closing it loses nothing: a reading goes on, and what isn't saved waits in Spending.
struct ReceiptSheet: View {
    enum Page: Hashable {
        case header
        case line(ReceiptLine.ID)
        case match(ReceiptLine.ID)
        /// The saved receipt this one looks like.
        case saved(ReceiptInfo.ID)
    }

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page] = []

    var body: some View {
        NavigationStack(path: $path) {
            root
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: Page.self) { page in
                    if case .saved(let id) = page {
                        SavedReceiptView(id: id, canDelete: false)
                    } else if let draft = receipts.shown.flatMap(receipts.draft) {
                        switch page {
                        case .header: ReceiptHeaderPage(draft: draft)
                        case .line(let id): ReceiptLinePage(draft: draft, id: id, path: $path)
                        case .match(let id): FixMatchPage(draft: draft, id: id)
                        case .saved: EmptyView()
                        }
                    }
                }
        }
        .presentationDetents([.large])
        .onChange(of: receipts.shown) { path = [] }
    }

    @ViewBuilder
    private var root: some View {
        if let draft = receipts.shown.flatMap(receipts.draft) {
            ReviewReceiptView(draft: draft, path: $path) { dismiss() }
        } else if !receipts.knowsSharing {
            PriceSharingView { receipts.acceptSharing() }
        } else {
            ScanReceiptView()
        }
    }
}

/// How prices are shared ([0014](../../../../docs/decisions/0014-what-receipts-share.md)). Shown once before the first
/// scan, and from the Household sheet.
struct PriceSharingView: View {
    /// Nil where it is only to read.
    var onContinue: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Your prices help everyone, without your name")
                    .font(.title2.bold())
                    .fontDesign(.serif)
                    .accessibilityAddTraits(.isHeader)
                part("cart", "Everyone gets", "The product, the shop chain, the price, the pack size and the week. That's how Merinde finds the cheapest shop. Also what a line on a receipt means, and new foods that Merinde read.")
                part("lock", "Only your household sees", "The receipt itself, with the day, the address of the shop and the total. Shops Merinde doesn't know, names you type and what isn't food stay with you too.")
                part("photo", "The photos", "They are sent to be read by AI, and aren't kept. Card numbers, loyalty numbers and names are never saved.")
                part("exclamationmark.circle", "Good to know", "While few people use Merinde, someone could still guess whose a price is. And prices stay when you delete a receipt, because nothing says whose they are.")
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            if let onContinue {
                Button(action: onContinue) { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(16)
                    .background(Color.paper)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .navigationTitle("How prices are shared")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func part(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(Color.ink)
                Text(text).font(.subheadline).foregroundStyle(Color.inkSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the tabs do for receipts: the sheet, sending what waits, and saying what became of it.
private struct ReceiptsOnTabs: ViewModifier {
    @Binding var selection: AppTab

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        @Bindable var receipts = receipts
        content
            .sheet(isPresented: $receipts.isSheetShown, onDismiss: receipts.sheetClosed) { ReceiptSheet() }
            .onChange(of: household.household?.id, initial: true) {
                if let home = household.household { receipts.start(for: home) }
            }
            .onChange(of: connectivity.isOnline) { _, isOnline in
                if isOnline { Task { await receipts.load() } }
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await receipts.load() }
            }
            .onAppear {
                receipts.onSaved = { receipt in
                    let info = receipt.info, total = Money.text(info.total, info.currency)
                    let message = info.chain.map { String(localized: "Saved · \(total) at \($0)") } ?? String(localized: "Saved · \(total)")
                    toasts.show(message, actionTitle: String(localized: "Open")) {
                        selection = .spending
                        receipts.path = [.receipt(info.id)]
                    }
                    await pantry.load()
                }
                receipts.onNews = tell
            }
    }

    private func tell(_ news: ReceiptsModel.News) {
        func offer(_ message: String, _ open: @escaping @MainActor () -> Void) {
            toasts.show(message, actionTitle: String(localized: "Open"), action: open)
        }
        switch news {
        case .read(let id): offer(String(localized: "The receipt is ready to check")) { receipts.open(id) }
        case .notRead: offer(String(localized: "Couldn't read the receipt")) { receipts.startScan() }
        case .needsLook(let id): offer(String(localized: "A receipt isn't saved yet")) { receipts.open(id) }
        case .deleted:
            toasts.show(String(localized: "That receipt was deleted, so it wasn't saved again"), actionTitle: String(localized: "OK")) {}
        }
    }
}

extension View {
    /// Used once, on the tabs.
    func receiptsOnTabs(_ selection: Binding<AppTab>) -> some View { modifier(ReceiptsOnTabs(selection: selection)) }
}
