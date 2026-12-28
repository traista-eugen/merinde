import SwiftUI

/// Root of the Pantry tab: what's at home, soonest to go bad first
/// ([Pantry](../../../../docs/design/pantry-plan-list.md#pantry-tab-root)).
struct PantryView: View {
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts

    @State private var search = ""
    @State private var showingAdd = false
    @State private var path: [PantryItem.ID] = []

    var body: some View {
        TabRootScaffold(title: "Pantry", path: $path) {
            list
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add food", systemImage: "plus") { showingAdd = true }
                    }
                }
                .navigationDestination(for: PantryItem.ID.self) { PantryItemView(id: $0) }
        }
        .task { await pantry.load() }
        .sheet(isPresented: $showingAdd) { AddFoodSheet(onAdded: offerUndo) }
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
                    ForEach(items) { item in
                        NavigationLink(value: item.id) { PantryRow(item: item, section: section) }
                            .listRowBackground(Color.card)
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

    @ViewBuilder
    private func header(_ section: PantrySection, count: Int) -> some View {
        if section == .useSoon {
            Label { Text(verbatim: "\(section.title) · \(count)") } icon: { Image(systemName: "clock") }
                .foregroundStyle(Color.saffron)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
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
                Button("Add food") { showingAdd = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        case .loaded:
            if !search.isEmpty, pantry.sections(matching: search).isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    private func offerUndo(_ ids: [PantryItem.ID]) {
        toasts.show(String(localized: "Added \(ids.count) items"), actionTitle: String(localized: "Undo")) {
            Task { await pantry.undoAdd(ids) }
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
                if section != .staples {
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
