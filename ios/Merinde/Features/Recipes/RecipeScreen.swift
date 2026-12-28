import SwiftUI

/// A recipe, or the request it is being written from: the same screen from "Write recipe" to the result.
struct RecipeScreen: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(ToastCenter.self) private var toasts
    let route: RecipeRoute

    @State private var editing: RecipeJob?
    @State private var history: HistoryTarget?
    @State private var cooking: RecipeVariant?
    @State private var planning: VariantTarget?
    @State private var renaming: VariantTarget?
    @State private var deleting: VariantTarget?
    /// Goes up with each tap on "+ Variant", which puts the cursor in the change bar.
    @State private var variantRequests = 0

    var body: some View {
        Group {
            switch route {
            case .recipe(let id):
                if let recipe = recipes.recipe(id) { saved(recipe) } else { gone }
            case .job(let id):
                if let job = recipes.job(id) { jobView(job) } else { gone }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { if case .job(let id) = route { recipes.jobAppeared(id) } }
        .onDisappear { if case .job(let id) = route { recipes.jobDisappeared(id) } }
        .sheet(item: $history) { HistorySheet(target: $0) }
        .sheet(item: $cooking) { CookedSheet(variant: $0, servings: recipes.servings(of: $0)) }
        .sheet(item: $planning) { target in
            if let recipe = recipes.recipe(target.recipe) { AddToPlanSheet(recipe: recipe, variant: target.variant) }
        }
        .sheet(item: $editing) { job in
            NewRecipeSheet(request: job.request) { recipes.retry(job.id, with: $0) }
        }
        .modifier(VariantDialogs(renaming: $renaming, deleting: $deleting))
    }

    @ViewBuilder
    private func jobView(_ job: RecipeJob) -> some View {
        switch job.status {
        case .writing:
            RecipeWritingView(request: job.request, pantry: recipes.pantry)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Stop") { recipes.discard(job.id) }
                    }
                }
        case .failed(let failure):
            ContentUnavailableView {
                Label(failure.title, systemImage: "exclamationmark.circle")
            } description: {
                Text(failure.explanation)
                Text("“\(job.request.trimmedText)”").italic()
            } actions: {
                if failure != .refused {
                    Button("Try again") { recipes.retry(job.id) }
                        .buttonStyle(.borderedProminent)
                }
                Button("Edit request") { editing = job }
                    .buttonStyle(.bordered)
            }
        case .done(let result):
            if let id = result.saved?.id {
                // The list's copy, so later changes show here too.
                if let recipe = recipes.recipe(id) { saved(recipe) } else { gone }
            } else {
                conflicting(job, result)
            }
        }
    }

    private func saved(_ recipe: Recipe) -> some View {
        let everyone = household.household?.people ?? []
        let eating = recipes.eating(recipe.id, of: everyone)
        let away = everyone.filter { !$0.allergies.isEmpty && !eating.contains($0) }
        let actions = RecipePageActions(
            history: { history = HistoryTarget(recipe: recipe.id, variant: $0.id) },
            newVariant: { variantRequests += 1 },
            cooked: { cooking = $0 },
            plan: { planning = VariantTarget(recipe: recipe.id, variant: $0) },
            favourite: { variant in
                // Stays on this variant, whichever one would open by default now.
                recipes.select(variant.id, of: recipe.id)
                setFavourite(!variant.isFavourite, variant, of: recipe)
            },
            rename: { renaming = VariantTarget(recipe: recipe.id, variant: $0) },
            delete: { deleting = VariantTarget(recipe: recipe.id, variant: $0) })
        return RecipePage(recipe: recipe, eating: eating, actions: actions) { variant in
            guard case .updated(_, _, let highlights) = recipes.changes[recipe.id]?.status,
                recipes.changes[recipe.id]?.variantID == variant.id
            else { return RecipeHighlights() }
            return highlights
        } bar: { variant in
            ChangeBar(recipe: recipe, variant: variant, focusRequests: variantRequests)
        } cards: { check, content, stock in
            if !check.conflicts.isEmpty {
                AllergyCard(
                    conflicts: check.conflicts, eaters: eating.map { Eater(userID: $0.id, name: $0.name) }, isSaved: true
                ) { ingredients in
                    guard let variant = recipes.selectedVariant(of: recipe) else { return }
                    recipes.change(recipe.id, variant, text: without(ingredients), kind: .variant)
                } onNotEating: { person in
                    recipes.setEaters(Set(eating.map(\.id)).subtracting([person.userID]), of: recipe.id)
                }
                .disabled(recipes.changes[recipe.id]?.status == .running)
            }
            if !check.unchecked.isEmpty { UncheckedAllergyCard(unchecked: check.unchecked) }
            if !away.isEmpty { NotEatingRow(names: away.map(\.name)) { recipes.setEaters(nil, of: recipe.id) } }
            if let stock, stock.missing + stock.notEnough > 0 {
                PantryCard(ingredients: content.ingredients, stock: stock) { names in
                    guard let variant = recipes.selectedVariant(of: recipe) else { return }
                    recipes.change(recipe.id, variant, text: without(names), kind: .variant)
                } onAdd: { foods in
                    guard let household = household.household else { return }
                    Task { await shoppingList.add(foods, household: household.id, toasts: toasts) }
                }
                .disabled(recipes.changes[recipe.id]?.status == .running)
            }
        }
        // Someone may have cooked or shopped since.
        .task { await pantry.load() }
        .task { await shoppingList.load() }
        .onAppear { recipes.recipeAppeared(recipe.id) }
        .onDisappear { recipes.recipeDisappeared(recipe.id) }
    }

    /// What to ask for a variant that leaves these out.
    private func without(_ ingredients: [String]) -> String {
        let list = ingredients.formatted(.list(type: .and))
        return String(String(localized: "without \(list)").prefix(RecipeChange.maxLength))
    }

    private func setFavourite(_ isFavourite: Bool, _ variant: RecipeVariant, of recipe: Recipe) {
        Task {
            if await !recipes.setFavourite(isFavourite, variant.id, of: recipe.id) {
                toasts.show(String(localized: "Couldn't save the favourite"), actionTitle: String(localized: "Try again")) {
                    setFavourite(isFavourite, variant, of: recipe)
                }
            }
        }
    }

    private func conflicting(_ job: RecipeJob, _ result: GeneratedRecipe) -> some View {
        RecipePage(
            title: result.title, cover: result.cover, content: result.content,
            check: AllergyCheck(conflicts: result.conflicts, unchecked: result.unchecked)
        ) { check, _, _ in
            AllergyCard(conflicts: check.conflicts, eaters: result.eaters, isSaved: false) { ingredients in
                recipes.retry(job.id, with: job.request.without(ingredients))
            } onNotEating: { person in
                var request = job.request
                request.eaters = Set(result.eaters.map(\.userID)).subtracting([person.userID])
                recipes.retry(job.id, with: request)
            }
            if !check.unchecked.isEmpty { UncheckedAllergyCard(unchecked: check.unchecked) }
        }
    }

    private var gone: some View {
        ContentUnavailableView(
            "This recipe is gone", systemImage: "book.closed",
            description: Text("Someone in your household may have deleted it."))
    }
}

/// What a saved recipe's page can ask for.
struct RecipePageActions {
    let history: (RecipeVariant) -> Void
    let newVariant: () -> Void
    let cooked: (RecipeVariant) -> Void
    let plan: (RecipeVariant) -> Void
    let favourite: (RecipeVariant) -> Void
    let rename: (RecipeVariant) -> Void
    let delete: (RecipeVariant) -> Void
}

/// The recipe as a page: cover, cards, ingredients and steps
/// ([Recipe](../../../../docs/design/recipes.md#recipe-pushed)).
struct RecipePage<Cards: View, Bar: View>: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry

    let title: String
    let cover: Int
    /// Nil for a recipe that isn't saved.
    private let recipe: Recipe?
    private let unsaved: RecipeContent?
    /// The backend's check, for a recipe that isn't saved.
    private let unsavedCheck: AllergyCheck?
    /// Whose allergies a saved recipe is checked against.
    private let eating: [AllergyCheck.Person]
    private let actions: RecipePageActions?
    private let highlights: (RecipeVariant) -> RecipeHighlights
    /// At the bottom, for the variant that is showing.
    private let bar: (RecipeVariant) -> Bar
    /// Gets the recipe as shown, and what the pantry has of it (nil until that is known).
    private let cards: (AllergyCheck, RecipeContent, RecipeStock?) -> Cards

    @State private var isTitleHidden = false

    init(
        recipe: Recipe, eating: [AllergyCheck.Person], actions: RecipePageActions,
        highlights: @escaping (RecipeVariant) -> RecipeHighlights,
        @ViewBuilder bar: @escaping (RecipeVariant) -> Bar,
        @ViewBuilder cards: @escaping (AllergyCheck, RecipeContent, RecipeStock?) -> Cards
    ) {
        title = recipe.title
        cover = recipe.cover
        self.recipe = recipe
        unsaved = nil
        unsavedCheck = nil
        self.eating = eating
        self.actions = actions
        self.highlights = highlights
        self.bar = bar
        self.cards = cards
    }

    init(
        title: String, cover: Int, content: RecipeContent, check: AllergyCheck,
        @ViewBuilder cards: @escaping (AllergyCheck, RecipeContent, RecipeStock?) -> Cards
    ) where Bar == EmptyView {
        self.title = title
        self.cover = cover
        recipe = nil
        unsaved = content
        unsavedCheck = check
        eating = []
        actions = nil
        highlights = { _ in RecipeHighlights() }
        bar = { _ in EmptyView() }
        self.cards = cards
    }

    private var variant: RecipeVariant? { recipe.flatMap(recipes.selectedVariant) }
    /// As written.
    private var content: RecipeContent? { variant?.current.content ?? unsaved }
    /// For the number of servings the person picked.
    private var shown: RecipeContent? {
        guard let variant else { return unsaved }
        return variant.current.content.scaled(to: recipes.servings(of: variant))
    }

    /// Only for a saved recipe: one that isn't can't be cooked from.
    private var stock: RecipeStock? {
        guard variant != nil, pantry.state == .loaded, let shown else { return nil }
        return RecipeStock(shown.ingredients, in: PantryIndex(pantry.items))
    }

    var body: some View {
        let stock = stock
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header(stock)
                if let content, let shown {
                    let check = unsavedCheck ?? AllergyCheck(content, for: eating)
                    VStack(alignment: .leading, spacing: 24) {
                        if let recipe, let actions { VariantChips(recipe: recipe, actions: actions) }
                        cards(check, shown, stock)
                        if let variant { servings(variant) }
                        RecipeBody(
                            content: shown, stock: stock, conflicts: check.conflicts,
                            stepsAreFor: shown.servings == content.servings ? nil : content.servings,
                            highlights: variant.map(highlights) ?? RecipeHighlights())
                        if let variant, let actions {
                            Button { actions.cooked(variant) } label: { Text("Cooked it").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                        }
                        if variant != nil, eating.contains(where: { !$0.allergies.isEmpty }) {
                            Text("Allergies are checked by the allergens stored with each ingredient. Still read the labels.")
                                .font(.footnote)
                                .foregroundStyle(Color.inkSecondary)
                        }
                        if let variant { footer(variant) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { if let variant { bar(variant) } }
        .clearTopEdge(!isTitleHidden)
        .coordinateSpace(name: "page")
        .onPreferenceChange(HeaderBottomKey.self) { bottom in isTitleHidden = bottom < 100 }
        .toolbarBackground(isTitleHidden ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(isTitleHidden ? 1 : 0)
                    .accessibilityHidden(!isTitleHidden)
            }
            if let recipe, let variant, let actions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // The name says it, as VoiceOver doesn't read "selected" on a toolbar button.
                    Button(
                        variant.isFavourite ? "Unfavourite" : "Favourite",
                        systemImage: variant.isFavourite ? "heart.fill" : "heart"
                    ) { actions.favourite(variant) }
                    Button("History", systemImage: "clock.arrow.circlepath") { actions.history(variant) }
                    Menu("More", systemImage: "ellipsis") {
                        VariantActions(recipe: recipe, variant: variant, actions: actions, isInToolbar: true)
                    }
                }
            }
        }
    }

    private func header(_ stock: RecipeStock?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.largeTitle.bold())
                .fontDesign(.serif)
                .accessibilityAddTraits(.isHeader)
            if let content = shown {
                Label(meta(content, stock), systemImage: "clock")
                    .font(.subheadline)
                    .opacity(0.88)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 120)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, minHeight: 268, alignment: .bottomLeading)
        .background(alignment: .topTrailing) {
            Text(CoverTile.initial(of: title))
                .font(.system(size: 230, weight: .bold, design: .serif))
                .foregroundStyle(.white.opacity(0.13))
                .offset(x: 6, y: 10)
                .accessibilityHidden(true)
        }
        .clipped()
        .background(alignment: .bottom) {
            // Taller than the header, so pulling down shows more cover, not paper.
            Color.cover(cover).padding(.top, -1000)
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: HeaderBottomKey.self, value: proxy.frame(in: .named("page")).maxY)
            }
        }
    }

    private func meta(_ content: RecipeContent, _ stock: RecipeStock?) -> String {
        let today = Day()
        let expiring = stock?.ingredients.filter { $0.expiresOn.map { $0.days(since: today) <= 2 } ?? false }.count ?? 0
        let parts = [
            Amount.minutes(content.totalMinutes),
            String(localized: "serves \(content.servings)"),
            expiring > 0 ? String(localized: "uses \(expiring) expiring") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private func servings(_ variant: RecipeVariant) -> some View {
        let written = variant.current.content.servings
        let count = Binding { recipes.servings(of: variant) } set: { recipes.setServings($0, of: variant) }
        let range = RecipeRequest.servingsRange
        return Stepper(value: count, in: range.lowerBound...max(range.upperBound, written)) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Serves \(count.wrappedValue)")
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(Color.ink)
                if count.wrappedValue != written {
                    Text("Scaled from \(written)")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func footer(_ variant: RecipeVariant) -> some View {
        let version = variant.current
        let when = version.createdAt.formatted(date: .abbreviated, time: .shortened)
        let author = household.household?.members.first { $0.userID == version.createdBy }?.displayName
        return Button { actions?.history(variant) } label: {
            HStack(spacing: 6) {
                if let author {
                    Text("Version \(version.number) of \(variant.name) · by \(author), \(when)")
                } else {
                    Text("Version \(version.number) of \(variant.name) · \(when)")
                }
                Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
            }
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the history")
    }
}

/// Ingredients and steps, for the recipe itself and for its older versions.
struct RecipeBody: View {
    let content: RecipeContent
    var stock: RecipeStock?
    var conflicts: [AllergyConflict] = []
    /// Set when the ingredients are scaled: steps can mention amounts too, and those stay as written.
    var stepsAreFor: Int?
    /// What the last change touched.
    var highlights = RecipeHighlights()

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ingredients
            steps
        }
    }

    private var ingredients: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Ingredients")
            ForEach(Array(content.ingredients.enumerated()), id: \.offset) { index, ingredient in
                IngredientRow(
                    ingredient: ingredient, stock: stock?.ingredients[index], isChanged: highlights.ingredients.contains(index),
                    conflicts: conflicts.filter { !$0.isInStep && $0.ingredient == ingredient.name })
                Divider().overlay(Color.hairline)
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                heading("Steps")
                if let stepsAreFor {
                    Text("Amounts and times in the steps are for \(stepsAreFor) servings.")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                }
            }
            ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(index + 1, format: .number)
                        .font(.title2.bold())
                        .fontDesign(.serif)
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 20, alignment: .leading)
                    Text(step)
                        .foregroundStyle(Color.ink)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .background { if highlights.steps.contains(index) { ChangedBackground() } }
                .accessibilityElement(children: .combine)
                .accessibilityValue(highlights.steps.contains(index) ? Text("Changed") : Text(verbatim: ""))
            }
        }
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.title2.bold())
            .fontDesign(.serif)
            .foregroundStyle(Color.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    /// iOS 26 fades content under the toolbar into the background, which washes out the cover.
    @ViewBuilder
    func clearTopEdge(_ isClear: Bool) -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectHidden(isClear, for: .top) } else { self }
    }
}

private struct HeaderBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

private struct IngredientRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var amountWidth: CGFloat = 92
    @ScaledMetric private var symbolWidth: CGFloat = 22

    let ingredient: Ingredient
    let stock: IngredientStock?
    let isChanged: Bool
    let conflicts: [AllergyConflict]

    var body: some View {
        // Side by side, or stacked when the text is very large.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let stock {
                    Image(systemName: stock.state.symbol ?? "circle")
                        .foregroundStyle(stock.state.color)
                        .opacity(stock.state.symbol == nil ? 0 : 1)
                        .frame(width: symbolWidth)
                }
                Text(Amount.text(ingredient.quantity, ingredient.unit) ?? "")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .frame(width: typeSize.isAccessibilitySize ? nil : amountWidth, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(ingredient.name)
                if ingredient.quantity == nil {
                    Text("to taste").font(.footnote).foregroundStyle(Color.inkSecondary)
                }
                if let stock, let note = RecipeStockText.note(stock) {
                    Text(note)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(stock.state == .have ? Color.inkSecondary : stock.state.color)
                }
                ForEach(Array(conflicts.enumerated()), id: \.offset) { _, conflict in
                    Label("\(conflict.person): allergic to \(conflict.allergyName)", systemImage: "exclamationmark.triangle")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.beet)
                }
            }
            Spacer(minLength: 0)
            if let day = soon { ExpiryPill(day: day, isEstimated: stock?.isEstimated ?? false) }
        }
        .foregroundStyle(Color.ink)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background {
            if !conflicts.isEmpty {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.beet.opacity(0.08))
                    .padding(.horizontal, -8)
            } else if isChanged {
                ChangedBackground()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// The date of what is in the pantry, when it is within the week.
    private var soon: Day? { stock?.expiresOn.flatMap { $0.days(since: Day()) <= 7 ? $0 : nil } }

    private var spoken: String {
        let name = Amount.spoken(ingredient.quantity, ingredient.unit).map { "\($0) \(ingredient.name)" }
            ?? "\(ingredient.name), \(String(localized: "to taste"))"
        let warnings = conflicts.map { String(localized: "\($0.person): allergic to \($0.allergyName)") }
        let changed = isChanged ? [String(localized: "Changed")] : []
        let pantry = [
            stock?.state.spoken, stock.flatMap(RecipeStockText.note),
            soon.map { Expiry.spoken($0, isEstimated: stock?.isEstimated ?? false) },
        ].compactMap { $0 }
        return ([name] + pantry + changed + warnings).joined(separator: ", ")
    }
}

/// Behind an ingredient or a step that the last change touched.
private struct ChangedBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.highlight)
            .padding(.horizontal, -8)
    }
}

/// The skeleton while a recipe is written.
private struct RecipeWritingView: View {
    let request: RecipeRequest
    let pantry: PantrySummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("“\(request.trimmedText)”")
                        .font(.title3.weight(.medium).italic())
                        .fontDesign(.serif)
                    HStack(spacing: 8) {
                        ProgressView().accessibilityHidden(true)
                        Text(RecipeStatus.writing(request, pantry: pantry)).font(.subheadline)
                    }
                }
                .foregroundStyle(Color.inkSecondary)
                .accessibilityElement(children: .combine)
                skeleton
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                bar(0.92, 30)
                bar(0.58, 30)
                bar(0.64, 14)
            }
            Text("Ingredients").font(.title2.bold()).fontDesign(.serif)
            VStack(alignment: .leading, spacing: 26) {
                ForEach([0.55, 0.65, 0.4, 0.6, 0.5], id: \.self) { bar($0, 14) }
            }
            Text("Steps").font(.title2.bold()).fontDesign(.serif)
            VStack(alignment: .leading, spacing: 10) {
                bar(1, 14)
                bar(0.94, 14)
                bar(0.6, 14)
            }
        }
        .foregroundStyle(Color.ink)
        .accessibilityHidden(true)
    }

    private func bar(_ share: CGFloat, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.fill)
            .frame(height: height)
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in (width - 40) * share }
    }
}
