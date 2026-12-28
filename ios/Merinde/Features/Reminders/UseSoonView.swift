import SwiftUI

/// Opened by a reminder: what goes bad next, to cook with
/// ([Use soon](../../../../docs/design/pantry-plan-list.md#use-soon-pushed-from-a-reminder)).
struct UseSoonView: View {
    @Environment(PantryModel.self) private var pantry
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(PlanModel.self) private var plan
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.selectedTab) private var selectedTab
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var unchecked: Set<PantryItem.ID> = []
    @State private var request: PrefilledRequest?

    private struct PrefilledRequest: Identifiable {
        let id = UUID()
        let request: RecipeRequest
    }

    /// Soonest first, then what has already expired.
    static func items(in pantry: [PantryItem], today: Day = Day()) -> [PantryItem] {
        let soon = pantry.filter { item in
            !item.amount.isOut && item.expiresOn.map { $0.days(since: today) <= ReminderPlan.lookAhead } ?? false
        }.sorted { ($0.expiresOn!, $0.name) < ($1.expiresOn!, $1.name) }
        return soon.filter { $0.expiresOn! >= today } + soon.filter { $0.expiresOn! < today }
    }

    var body: some View {
        let today = Day()
        let items = Self.items(in: pantry.items, today: today)
        let picked = items.filter { $0.expiresOn! >= today && !unchecked.contains($0.id) }
        List {
            if !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        row(item, isExpired: item.expiresOn! < today).listRowBackground(Color.card)
                    }
                } header: {
                    Text("Pick what to cook with. Expired food can be marked as thrown away.")
                        .font(.subheadline)
                        .foregroundStyle(Color.inkSecondary)
                        .textCase(nil)
                }
                Section {
                    VStack(spacing: 10) {
                        Button { planMeal(with: picked) } label: {
                            Text("Plan a meal with these \(picked.count)").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Button { write(with: picked) } label: { Text("Write a recipe with these").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                    .disabled(picked.isEmpty)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .overlay {
            if items.isEmpty {
                switch pantry.state {
                case .loading: ProgressView()
                case .failed(let message): ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.circle", description: Text(message))
                case .loaded:
                    ContentUnavailableView("Nothing to use soon", systemImage: "checkmark.circle", description: Text("Someone may have used it already."))
                }
            }
        }
        .navigationTitle("Use soon")
        .refreshable { await pantry.load() }
        // Someone may have cooked since the reminder was planned.
        .task { await pantry.load() }
        .sheet(item: $request) { prefilled in
            NewRecipeSheet(request: prefilled.request) {
                recipes.path = [.job(recipes.write($0))]
                selectedTab.wrappedValue = .recipes
            }
        }
    }

    @ViewBuilder
    private func row(_ item: PantryItem, isExpired: Bool) -> some View {
        if isExpired {
            food(item, symbol: "circle", color: .inkTertiary, detail: String(localized: "Expired")) {
                Button("Thrown away") { throwAway(item) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Color.beet)
            }
        } else {
            let isOn = !unchecked.contains(item.id)
            Button { unchecked.formSymmetricDifference([item.id]) } label: {
                food(item, symbol: isOn ? "checkmark.circle.fill" : "circle", color: isOn ? .accentColor : .inkTertiary, detail: item.amount.text) {
                    ExpiryPill(day: item.expiresOn!, isEstimated: item.isEstimated)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private func food(_ item: PantryItem, symbol: String, color: Color, detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        // With very large text there is no room beside the name.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color).accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline).foregroundStyle(Color.ink)
                    Text(detail).font(.subheadline).foregroundStyle(Color.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing()
            }
        }
    }

    private func write(with items: [PantryItem]) {
        let names = items.prefix(10).map { $0.name.prefix(1).lowercased() + $0.name.dropFirst() }
        request = PrefilledRequest(request: RecipeRequest(text: String(localized: "Something with \(names.formatted(.list(type: .and)))")))
    }

    private func planMeal(with items: [PantryItem]) {
        plan.path = []
        plan.start(with: items.prefix(10).map(\.name))
        selectedTab.wrappedValue = .plan
    }

    private func throwAway(_ item: PantryItem) {
        guard let household = household.household else { return }
        Task { await pantry.take(item, .thrownAway, household: household.id, toasts: toasts) }
    }
}

extension EnvironmentValues {
    /// The tab that shows, so a screen can lead to another one.
    @Entry var selectedTab: Binding<AppTab> = .constant(.launchDefault)
}
