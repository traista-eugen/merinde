import SwiftUI

/// Root of the Pantry tab: what's at home, soonest to go bad first
/// ([Pantry](../../../../docs/design/pantry-plan-list.md#pantry-tab-root)).
struct PantryView: View {
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts
    @Environment(HouseholdModel.self) private var household

    @State private var search = ""
    @State private var showingAdd = false
    @State private var path: [PantryItem.ID] = []
    @State private var editingAmount: PantryItem?
    @State private var showsOut = false

    var body: some View {
        TabRootScaffold(title: "Pantry", path: $path) {
            list
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Update pantry", systemImage: "plus") { showingAdd = true }
                    }
                }
                .navigationDestination(for: PantryItem.ID.self) { PantryItemView(id: $0) }
        }
        .task { await pantry.load() }
        .sheet(isPresented: $showingAdd) { UpdatePantrySheet(onSaved: offerUndo) }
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
            ForEach(pantry.sections(matching: search), id: \.section) { section, items in
                Section {
                    if section != .out || isOutOpen {
                        ForEach(items) { row($0, in: section) }
                    }
                } header: {
                    header(section, count: items.count)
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
        NavigationLink(value: item.id) { PantryRow(item: item, section: section) }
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
        guard let household = household.household else { return }
        Task { await pantry.take(item, action, household: household.id, toasts: toasts) }
    }

    @ViewBuilder
    private func header(_ section: PantrySection, count: Int) -> some View {
        if section == .useSoon {
            Label { Text(verbatim: "\(section.title) · \(count)") } icon: { Image(systemName: "clock") }
                .foregroundStyle(Color.saffron)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
        } else if section == .out {
            Button { withAnimation { showsOut.toggle() } } label: {
                HStack {
                    Text(verbatim: "\(section.title) · \(count)")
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
        } else {
            Text(section.title)
        }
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
    }
}

extension PantryModel {
    /// Uses up or throws away all of an item, and offers Undo, or to try again when it couldn't be saved.
    func take(_ item: PantryItem, _ action: PantryAction, household: UUID, toasts: ToastCenter) async {
        if let batch = await take(item.id, action, household: household) {
            toasts.show("\(item.name) · \(action.title.localizedLowercase)", actionTitle: String(localized: "Undo")) {
                Task { await self.undo(batch) }
            }
        } else {
            toasts.show(String(localized: "Couldn't save the change"), actionTitle: String(localized: "Try again")) {
                Task { await self.take(item, action, household: household, toasts: toasts) }
            }
        }
    }
}

struct PantryRow: View {
    let item: PantryItem
    let section: PantrySection

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the pill goes under the name.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                if section != .staples, section != .out {
                    Text(item.amount.text)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel(item.amount.spoken)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if section == .staples, case .level(let level) = item.amount {
                Pill(text: level.title, color: level.color)
            } else if section != .out, let day = item.expiresOn {
                ExpiryPill(day: day, isEstimated: item.isEstimated)
            }
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview {
    PantryView()
        .previewEnvironment()
}
#endif
