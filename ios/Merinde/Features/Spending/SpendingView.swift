import SwiftUI

/// Root of the Spending tab: what was spent and where, what got dearer or cheaper, and the receipts
/// ([Spending](../../../../docs/design/scanning-spending.md#spending-tab-root)).
struct SpendingView: View {
    @Environment(ReceiptsModel.self) private var receipts
    @Environment(PricesModel.self) private var prices
    @Environment(\.scenePhase) private var scenePhase
    @Environment(HouseholdModel.self) private var household
    @Environment(ToastCenter.self) private var toasts

    @State private var throwingAway: ReceiptDraft?
    @SceneStorage("spending.period") private var period = SpendingPeriod.month

    private struct LoadKey: Equatable {
        let revision: Int
        let isActive: Bool
    }

    var body: some View {
        @Bindable var receipts = receipts
        TabRootScaffold(title: "Spending", path: $receipts.path) {
            list
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Scan receipt", systemImage: "plus") { receipts.startScan() }
                    }
                }
                .navigationDestination(for: SpendingRoute.self) { route in
                    switch route {
                    case .receipt(let id): SavedReceiptView(id: id, opensProducts: true)
                    case .product(let product): ProductPricesView(product: product)
                    }
                }
        }
        // Also when a receipt came or went, and on coming back to the app: it may be another week.
        .task(id: LoadKey(revision: receipts.revision, isActive: scenePhase == .active)) {
            if scenePhase == .active { await prices.load() }
        }
        .confirmationDialog(
            "Throw this receipt away?", isPresented: Binding(get: { throwingAway != nil }, set: { if !$0 { throwingAway = nil } }),
            titleVisibility: .visible, presenting: throwingAway
        ) { draft in
            Button("Throw away", role: .destructive) { throwAway(draft.id) }
        } message: { draft in
            Text(draft.discardText)
        }
    }

    private var list: some View {
        List {
            if let message = receipts.errorMessage {
                Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.beet).listRowBackground(Color.card)
            }
            if let scan = receipts.scan, scan.phase != .choosing || !scan.photos.isEmpty { reading(scan) }
            if !receipts.drafts.isEmpty {
                Section("Not saved yet") { ForEach(receipts.drafts) { waiting($0) } }.listRowBackground(Color.card)
            }
            // Without receipts the page says how to start. Before the first answer the receipts are enough.
            if !receipts.receipts.isEmpty {
                spent
                Section("Receipts") {
                    ForEach(receipts.receipts) { saved($0) }
                    if receipts.hasMore {
                        ProgressView().frame(maxWidth: .infinity).task(id: receipts.receipts.last?.id) { await receipts.loadMore() }
                    }
                }
                .listRowBackground(Color.card)
            }
            placeholder
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .refreshable {
            async let all: Void = receipts.load()
            await prices.load()
            await all
        }
    }

    @ViewBuilder
    private var spent: some View {
        switch prices.state {
        case .loading: ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
        case .failed:
            HStack {
                Text("Couldn't load the spending").foregroundStyle(Color.inkSecondary)
                Spacer(minLength: 8)
                Button("Try again") { Task { await prices.load() } }.buttonStyle(.bordered)
            }
            .listRowBackground(Color.card)
        case .loaded:
            let spending = prices.spending[period] ?? []
            if prices.isOld {
                Label("Couldn't refresh the spending. These are the last known sums.", systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(Color.saffron)
                    .listRowBackground(Color.card)
            }
            if !spending.isEmpty {
                Section {
                    Picker("Period", selection: $period) {
                        Text("Week").tag(SpendingPeriod.week)
                        Text("Month").tag(SpendingPeriod.month)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                }
                .listRowBackground(Color.clear)
                // One after the other: lei and euros are never added up.
                ForEach(spending) { SpendingSummary(spending: $0, period: period, isOneOfSeveral: spending.count > 1) }
            }
            if let changes = prices.changes, !changes.changes.isEmpty { PriceChangesSection(changes: changes) }
        }
    }

    private func reading(_ scan: ReceiptScan) -> some View {
        Button { receipts.startScan() } label: {
            HStack(spacing: 10) {
                if scan.phase == .reading { ProgressView().accessibilityHidden(true) }
                switch scan.phase {
                case .reading: Text("Reading the receipt…").foregroundStyle(Color.ink)
                case .choosing: Text("Photos of a receipt, not read yet").foregroundStyle(Color.ink)
                case .failed, .notReceipt: Text("Couldn't read the receipt").foregroundStyle(Color.beet)
                }
            }
        }
        .swipeActions {
            if scan.phase != .reading { Button("Throw away", systemImage: "trash") { receipts.throwPhotosAway() }.tint(Color.beet) }
        }
        .listRowBackground(Color.card)
    }

    private func waiting(_ draft: ReceiptDraft) -> some View {
        Button { receipts.open(draft.id) } label: {
            ReceiptRow(shop: draft.shop, details: draft.date.map(ReceiptText.day), total: draft.totalText) {
                // Not a `Label`: in a list its text starts where the text of other rows does.
                HStack(spacing: 6) {
                    Image(systemName: draft.status == .checking ? "exclamationmark.circle" : "icloud.and.arrow.up").accessibilityHidden(true)
                    Text(draft.status == .checking ? String(localized: "To check") : String(localized: "Waiting to be sent"))
                }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.saffron)
            }
        }
        .buttonStyle(.plain)
        .swipeActions { Button("Throw away", systemImage: "trash") { throwingAway = draft }.tint(Color.beet) }
    }

    private func saved(_ info: ReceiptInfo) -> some View {
        NavigationLink(value: SpendingRoute.receipt(info.id)) {
            ReceiptRow(
                shop: info.shop, details: [ReceiptText.day(info.date), person(info.createdBy)].compactMap(\.self).joined(separator: " · "),
                total: Money.text(info.total, info.currency)) {}
        }
    }

    private func person(_ id: UUID?) -> String? {
        guard let home = household.household, let member = home.members.first(where: { $0.userID == id }) else { return nil }
        return home.shownName(of: member)
    }

    private func throwAway(_ id: ReceiptDraft.ID) {
        Task {
            guard await !receipts.discard(id) else { return }
            toasts.show(String(localized: "It may be saved already. Throwing it away needs internet."), actionTitle: String(localized: "OK")) {}
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if receipts.receipts.isEmpty, receipts.drafts.isEmpty {
            Group {
                switch receipts.state {
                case .loading: ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't load", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") { Task { await receipts.load() } }.buttonStyle(.borderedProminent)
                    }
                case .loaded:
                    ContentUnavailableView {
                        Label("No receipts yet", systemImage: "chart.bar")
                    } description: {
                        Text("Scan one after shopping to see where the money goes.")
                    } actions: {
                        Button("Scan receipt") { receipts.startScan() }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
    }
}

/// A receipt in a list: the shop, when, and how much.
private struct ReceiptRow<Status: View>: View {
    let shop: String
    let details: String?
    let total: String?
    @ViewBuilder var status: Status

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                texts
                Spacer(minLength: 0)
                amount
            }
            VStack(alignment: .leading, spacing: 4) {
                texts
                amount
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(shop).font(.headline).foregroundStyle(Color.ink)
            if let details { Text(details).font(.subheadline).foregroundStyle(Color.inkSecondary) }
            status
        }
    }

    @ViewBuilder
    private var amount: some View {
        if let total { Text(total).font(.body).monospacedDigit().foregroundStyle(Color.ink) }
    }
}

#if DEBUG
#Preview {
    SpendingView()
        .previewEnvironment()
}
#endif
