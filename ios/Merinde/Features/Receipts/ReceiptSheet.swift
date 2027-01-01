import SwiftUI

/// Scanning a receipt and checking what was read ([Review receipt](../../../../docs/design/scanning-spending.md#review-receipt-sheet-large)).
/// Closing it loses nothing: a reading goes on, and photos and receipts that aren't saved wait in Spending.
struct ReceiptSheet: View {
    enum Page: Hashable {
        case header
        case line(ReceiptLine.ID)
        case match(ReceiptLine.ID)
        /// The saved receipt this one looks like.
        case saved(ReceiptInfo.ID)
    }

    @Environment(ReceiptsModel.self) private var receipts
    @Environment(Connectivity.self) private var connectivity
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
                    } else if case .receipt(let draft) = receipts.sheetContent {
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
        .announces(receipts.shown == nil ? nil : String(localized: "The receipt is ready to check"))
        // Here, because the date is corrected on a page over the receipt.
        .task(id: ticksToFind) {
            guard ticksToFind != nil, let id = receipts.shown else { return }
            // While somebody turns the date.
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { await receipts.findTicks(for: id) }
        }
    }

    /// The corrected date, until what was ticked around it is known.
    private var ticksToFind: Day? {
        guard connectivity.isOnline, case .receipt(let draft) = receipts.sheetContent, draft.needsTicks else { return nil }
        return draft.date
    }

    @ViewBuilder
    private var root: some View {
        switch receipts.sheetContent {
        case .receipt(let draft): ReviewReceiptView(draft: draft, path: $path) { dismiss() }
        case .nothing: Color.paper.ignoresSafeArea()
        case .scan where !receipts.knowsSharing: PriceSharingView { receipts.acceptSharing() }
        case .scan: ScanReceiptView()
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
                part("cart", "Everyone gets", "The product, the shop chain, the week, the pack size, what you paid, the price before a discount and whether it took a loyalty card. That's how Merinde finds the cheapest shop. Also what a line on a receipt means, and new foods that Merinde read.")
                part("lock", "Only your household sees", "The receipt itself, with the day, the address of the shop and the total. Shops Merinde doesn't know, names you type and what isn't food stay with you too.")
                part("photo", "The photos", "They are sent to be read by AI. Merinde doesn't keep them, but the AI company may for a limited time. Merinde never saves card numbers, loyalty numbers or names.")
                part("exclamationmark.circle", "Good to know", "While few people use Merinde, someone could still guess whose a price is. And prices stay when you delete a receipt, as they are kept without it.")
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
        case .thrownAway:
            toasts.show(String(localized: "The receipt is thrown away"), actionTitle: String(localized: "OK")) {}
        }
    }
}

extension View {
    /// Used once, on the tabs.
    func receiptsOnTabs(_ selection: Binding<AppTab>) -> some View { modifier(ReceiptsOnTabs(selection: selection)) }
}
