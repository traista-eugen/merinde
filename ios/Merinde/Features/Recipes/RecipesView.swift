import SwiftUI

/// Root of the Recipes tab: the household's recipes and the ones being written
/// ([recipe list](../../../../docs/design/recipes.md#recipe-list-recipes-tab-root)).
struct RecipesView: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(PhotosModel.self) private var photos
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(ToastCenter.self) private var toasts

    @State private var search = ""
    @State private var onlyFavourites = false
    @State private var showingNewRecipe = false
    @State private var deleting: Recipe?

    var body: some View {
        @Bindable var recipes = recipes
        TabRootScaffold(title: "Recipes", path: $recipes.path) {
            list
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New recipe", systemImage: "plus") { showingNewRecipe = true }
                    }
                }
                .navigationDestination(for: RecipeRoute.self) { RecipeScreen(route: $0) }
        }
        .task { await load() }
        .sheet(isPresented: $showingNewRecipe) {
            NewRecipeSheet { recipes.path = [.job(recipes.write($0))] }
        }
        .confirmationDialog(
            "Delete this recipe?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { recipe in
            Button("Delete recipe", role: .destructive) { Task { await recipes.delete(recipe) } }
        } message: { recipe in
            if recipe.hasPhotos || photos.waiting(in: recipe.id) > 0 {
                Text("“\(recipe.title)” is deleted for everyone in your household, with all its variants and photos.")
            } else {
                Text("“\(recipe.title)” is deleted for everyone in your household, with all its variants.")
            }
        }
    }

    /// Loading, failed and empty go over the list instead of replacing it: a list that arrives later
    /// starts with the large title collapsed.
    @ViewBuilder
    private var placeholder: some View {
        switch recipes.state {
        case .loading where recipes.jobs.isEmpty:
            ProgressView()
        case .failed where recipes.fullScreenFailure != nil:
            ContentUnavailableView {
                Label("Couldn't load", systemImage: "exclamationmark.circle")
            } description: {
                Text(recipes.fullScreenFailure ?? "")
            } actions: {
                Button("Try again") { Task { await recipes.load() } }
                    .buttonStyle(.borderedProminent)
            }
        case .loaded where recipes.recipes.isEmpty && recipes.openJobs.isEmpty:
            ContentUnavailableView {
                Label("No recipes yet", systemImage: "book.closed")
            } description: {
                Text("Ask for anything: “quick dinner with the spinach”.")
            } actions: {
                Button("New recipe") { showingNewRecipe = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        default:
            if onlyFavourites, !recipes.recipes.contains(where: \.isFavourite) {
                ContentUnavailableView {
                    Label("No favourites yet", systemImage: "heart")
                } description: {
                    Text("Tap the heart on a recipe you want to cook again.")
                }
            } else if !search.isEmpty, found.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    /// Of the recipe as it opens.
    private func check(_ recipe: Recipe) -> AllergyCheck {
        recipes.check(recipes.selectedVariant(of: recipe), of: recipe.id, in: household.household)
    }

    private var found: [Recipe] {
        recipes.search(search).filter { !onlyFavourites || $0.isFavourite }
    }

    private var filter: some View {
        FlowLayout {
            Button { onlyFavourites = false } label: { Text("All").modifier(FilledChip(isOn: !onlyFavourites)) }
                .accessibilityAddTraits(onlyFavourites ? [] : .isSelected)
            Button { onlyFavourites = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "heart.fill")
                        .imageScale(.small)
                        .foregroundStyle(onlyFavourites ? .white : Color.accentColor)
                        .accessibilityHidden(true)
                    Text("Favourites")
                }
                .modifier(FilledChip(isOn: onlyFavourites))
            }
            .accessibilityAddTraits(onlyFavourites ? .isSelected : [])
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func toggleFavourite(_ recipe: Recipe) {
        Task {
            if await !recipes.toggleFavourite(recipe) {
                toasts.show(String(localized: "Couldn't save the favourite"), actionTitle: String(localized: "Try again")) {
                    if let recipe = recipes.recipe(recipe.id) { toggleFavourite(recipe) }
                }
            }
        }
    }

    private var list: some View {
        List {
            if !recipes.recipes.isEmpty { filter }
            if let message = recipes.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(Color.beet)
                    .listRowBackground(Color.card)
            }
            if let message = recipes.rowFailure {
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(Color.beet)
                    Button("Try again") { Task { await recipes.load() } }.buttonStyle(.bordered)
                }
                .listRowBackground(Color.card)
            }
            if recipes.mayBeOutdated {
                OutdatedAllergiesCard()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !recipes.openJobs.isEmpty, search.isEmpty, !onlyFavourites {
                Section {
                    ForEach(recipes.openJobs) { job in
                        NavigationLink(value: RecipeRoute.job(job.id)) { RecipeJobRow(job: job, pantry: recipes.pantry) }
                            .listRowBackground(Color.card)
                            .swipeActions {
                                Button("Discard", role: .destructive) { recipes.discard(job.id) }
                                    .tint(Color.beet)
                            }
                    }
                }
            }
            let index = pantry.state == .loaded ? PantryIndex(pantry.items) : nil
            Section {
                ForEach(found) { recipe in
                    let content = recipes.selectedVariant(of: recipe).map { recipes.content(of: $0) }
                    NavigationLink(value: RecipeRoute.recipe(recipe.id)) {
                        RecipeRowView(
                            recipe: recipe, variant: recipes.selectedVariant(of: recipe), minutes: recipes.selectedVariant(of: recipe)?.current.totalMinutes, check: check(recipe),
                            stock: index.flatMap { index in content.map { RecipeStock($0.ingredients, in: index) } })
                    }
                        .listRowBackground(Color.card)
                        .swipeActions {
                            // Not the destructive role: the row must stay until the person confirms.
                            Button("Delete") { deleting = recipe }
                                .tint(Color.beet)
                            Button(recipe.isFavourite ? "Unfavourite" : "Favourite") { toggleFavourite(recipe) }
                                .tint(Color.accentColor)
                        }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { placeholder }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search recipes")
        .refreshable { await load() }
    }

    /// The household too: someone may have added an allergy on their phone.
    private func load() async {
        async let members: Void = household.load()
        async let stock = pantry.load()
        await recipes.load()
        _ = await (members, stock)
    }
}

/// The dish's initial on its cover colour.
struct CoverTile: View {
    let title: String
    let cover: Int
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 46

    var body: some View {
        Text(Self.initial(of: title))
            .font(.title2.bold())
            .fontDesign(.serif)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.cover(cover), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }

    static func initial(of title: String) -> String {
        title.first(where: \.isLetter).map { String($0).uppercased() } ?? "•"
    }
}

extension Color {
    /// A recipe's cover colour, 1 to 6.
    static func cover(_ number: Int) -> Color {
        switch number {
        case 2: .cover2
        case 3: .cover3
        case 4: .cover4
        case 5: .cover5
        case 6: .cover6
        default: .cover1
        }
    }
}

private struct RecipeRowView: View {
    let recipe: Recipe
    /// The one that opens.
    let variant: RecipeVariant?
    let minutes: Int?
    let check: AllergyCheck
    /// Nil until the pantry is loaded.
    let stock: RecipeStock?

    var body: some View {
        HStack(spacing: 12) {
            RecipeTile(recipe: recipe, variant: variant)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.title3.weight(.semibold))
                    .fontDesign(.serif)
                    .foregroundStyle(Color.ink)
                Text(meta)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                RecipePill(check: check, stock: stock)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var title: Text {
        guard recipe.isFavourite else { return Text(verbatim: recipe.title) }
        let heart = Text(Image(systemName: "heart.fill")).font(.footnote).foregroundColor(.accentColor)
            .accessibilityLabel("Favourite")
        return Text(verbatim: recipe.title + " ") + heart
    }

    private var meta: String {
        let time = minutes.map(Amount.minutes)
        let variants = recipe.variants.count > 1 ? String(localized: "\(recipe.variants.count) variants") : nil
        return [variants, time].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct RecipeJobRow: View {
    let job: RecipeJob
    let pantry: PantrySummary?
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 46

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch job.status {
                case .writing: ProgressView()
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(Color.beet)
                case .done: Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.beet)
                }
            }
            .frame(width: size, height: size)
            .background(Color.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("“\(job.request.trimmedText)”")
                    .font(.title3.weight(.medium).italic())
                    .fontDesign(.serif)
                    .foregroundStyle(Color.ink)
                    .lineLimit(3)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(job.status == .writing ? Color.inkSecondary : Color.beet)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        switch job.status {
        case .writing: RecipeStatus.writing(job.request, pantry: pantry)
        case .failed(let failure): failure.title
        case .done: String(localized: "Not saved: allergy warning")
        }
    }
}

enum RecipeStatus {
    /// One honest line from what is already known: "Writing… using 23 pantry items, 3 expire soon".
    static func writing(_ request: RecipeRequest, pantry: PantrySummary?) -> String {
        guard request.usePantry, let pantry, pantry.itemCount > 0 else { return String(localized: "Writing…") }
        let items = String(localized: "\(pantry.itemCount) pantry items")
        guard !pantry.expiringSoon.isEmpty else { return String(localized: "Writing… using \(items)") }
        let soon = String(localized: "\(pantry.expiringSoon.count) expire soon")
        return String(localized: "Writing… using \(items), \(soon)")
    }
}

#if DEBUG
#Preview {
    RecipesView()
        .previewEnvironment()
}
#endif
