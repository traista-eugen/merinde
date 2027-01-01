import SwiftUI

/// A recipe, or the request it is being written from: the same screen from "Write recipe" to the result.
struct RecipeScreen: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(PantryModel.self) private var pantry
    @Environment(PlanModel.self) private var plan
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(ToastCenter.self) private var toasts
    @Environment(CookingModel.self) private var kitchen
    @Environment(PhotosModel.self) private var photos
    let route: RecipeRoute
    /// The planned meal this was opened from, until it closes. Nil when it wasn't.
    @State private var meal: OpenMeal?

    @State private var editing: RecipeJob?
    @State private var history: HistoryTarget?
    @State private var cooked: CookedPage?
    /// "Cooked it", with this recipe put aside on an earlier day: which pot is it?
    @State private var asksWhich: WhichPot?
    @State private var planning: VariantTarget?
    @State private var timing: VariantTarget?
    @State private var renaming: VariantTarget?
    @State private var deleting: VariantTarget?
    @State private var picturing: VariantTarget?
    /// Goes up with each tap on "+ Variant", which puts the cursor in the change bar.
    @State private var variantRequests = 0

    init(route: RecipeRoute) {
        self.route = route
        if case .planned(_, let meal) = route { _meal = State(initialValue: meal) }
    }

    var body: some View {
        Group {
            switch route {
            case .recipe(let id), .planned(let id, _):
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
        // Someone left the household: whoever was tapped counts again, as in `membersLeft`. The plan does the same.
        .onChange(of: recipes.gone) { old, new in
            if !new.isSubset(of: old) { meal?.countTapped() }
        }
        .sheet(item: $history) { HistorySheet(target: $0) }
        .sheet(item: $cooked) { page in
            if let stove = page.stove {
                CookedSheet(stove.model, variant: page.variant.id, endsCooking: true) { saved in
                    if kitchen.end(stove.cooking) { saved.show(pantry, plan, toasts) }
                }
            } else {
                CookedSheet(variant: page.variant, servings: recipes.servings(of: page.variant, meal: meal), for: page.target)
            }
        }
        // It was saved at the end of cooking meanwhile, or stopped: there is nothing left to save here.
        .onChange(of: kitchen.cooking?.id) { _, now in
            if let stove = cooked?.stove, stove.cooking != now { cooked = nil }
        }
        .alert(
            asksWhich.map { CookingText.leftSince($0.title, $0.since) } ?? "", isPresented: Binding { asksWhich != nil } set: { if !$0 { asksWhich = nil } },
            presenting: asksWhich
        ) { which in
            Button("I cooked that one") { open(which.variant, onStove: true) }
            Button("I cooked another one") { open(which.variant, onStove: false) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $planning) { target in
            if let recipe = recipes.recipe(target.recipe) {
                AddToPlanSheet(recipe: recipe, variant: target.variant) { meal?.count($0) }
            }
        }
        .sheet(item: $timing) { target in
            if let recipe = recipes.recipe(target.recipe) {
                // The planned meal it is open for, or another variant in its place, or a new one.
                let dish = planned(target.variant.id), planned = dish?.variantID == target.variant.id && dish?.isCooked == false ? dish : nil
                ReadyBySheet(
                    recipe: recipe, variant: target.variant, meal: planned, place: meal?.place.flatMap(plan.open), onUndo: { meal?.count($0) },
                    onCook: { cook(recipe, target.variant, readyBy: $0) })
            }
        }
        .sheet(item: $picturing) { target in
            if let recipe = recipes.recipe(target.recipe) { CoverSheet(target: CoverTarget(recipe, target.variant, photos)) }
        }
        .sheet(item: $editing) { job in
            NewRecipeSheet(asked: job.request) { recipes.retry(job.id, with: $0) }
        }
        .modifier(VariantDialogs(renaming: $renaming, deleting: $deleting))
        .takesStepPhotos()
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

    /// As it is on the screen, which can be behind the variant the sheet was opened with.
    private func cook(_ recipe: Recipe, _ variant: RecipeVariant, readyBy: Date? = nil) {
        guard let home = household.household else { return }
        let current = recipes.recipe(recipe.id)?.variants.first { $0.id == variant.id } ?? variant
        kitchen.begin(Cooking(recipe, current, for: meal, readyBy: readyBy, recipes, plan, in: home, now: kitchen.now))
    }

    /// Decided at the tap: once it is saved, nothing is on the stove any more.
    private struct CookedPage: Identifiable {
        let variant: RecipeVariant
        let target: CookedTarget
        let stove: (cooking: Cooking.ID, model: CookedModel)?
        var id: RecipeVariant.ID { variant.id }
    }

    private struct WhichPot {
        let variant: RecipeVariant
        let title: String
        let since: Date
    }

    private func target(_ variant: RecipeVariant.ID) -> CookedTarget {
        meal.map { plan.target(of: $0, showing: variant) } ?? .recipe(on: Day())
    }

    private func cookedIt(_ variant: RecipeVariant) {
        let isOnStove = kitchen.isOnStove(variant.id, for: target(variant.id))
        if isOnStove, let since = kitchen.leftSince, let title = kitchen.cooking?.title {
            asksWhich = WhichPot(variant: variant, title: title, since: since)
        } else {
            open(variant, onStove: isOnStove)
        }
    }

    private func open(_ variant: RecipeVariant, onStove isOnStove: Bool) {
        cooked = CookedPage(
            variant: variant, target: target(variant.id),
            stove: isOnStove ? kitchen.cooking.flatMap { cooking in kitchen.cookedModel().map { (cooking.id, $0) } } : nil)
    }

    private func planned(_ shown: RecipeVariant.ID) -> PlannedMeal? { meal.flatMap { plan.dishes(of: $0, showing: shown).first } }

    private func saved(_ recipe: Recipe) -> some View {
        let variant = recipes.selectedVariant(of: recipe), shown = variant?.id
        let leavesOut = meal.map { plan.leavesOut($0, showing: shown) }
        let actions = RecipePageActions(
            history: { history = HistoryTarget(recipe: recipe.id, variant: $0.id) },
            newVariant: { variantRequests += 1 },
            goesOn: { kitchen.goesOn($0.id, for: target($0.id)) },
            cook: { cook(recipe, $0) },
            cooked: { cookedIt($0) },
            plan: { planning = VariantTarget(recipe: recipe.id, variant: $0) },
            readyBy: { timing = VariantTarget(recipe: recipe.id, variant: $0) },
            favourite: { variant in
                // Stays on this variant, whichever one would open by default now.
                recipes.select(variant.id, of: recipe.id)
                setFavourite(!variant.isFavourite, variant, of: recipe)
            },
            rename: { renaming = VariantTarget(recipe: recipe.id, variant: $0) },
            delete: { deleting = VariantTarget(recipe: recipe.id, variant: $0) },
            photo: { picturing = VariantTarget(recipe: recipe.id, variant: $0) })
        return RecipePage(recipe: recipe, meal: $meal, leavesOut: leavesOut, actions: actions) { variant in
            guard case .updated(_, _, let highlights) = recipes.changes[recipe.id]?.status,
                recipes.changes[recipe.id]?.variantID == variant.id
            else { return RecipeHighlights() }
            return highlights
        } bar: { variant in
            ChangeBar(
                recipe: recipe, variant: variant, mealLeavesOut: leavesOut, onNotEating: { meal?.leaveOut($0) },
                focusRequests: variantRequests)
        } cards: { check, content, stock in
            if let photo = photos.unwanted(at: [.recipe(recipe.id)] + (shown.map { [.variant($0, of: recipe.id)] } ?? [])) { UnwantedPhotoCard(photo: photo) }
            if let variant = recipes.selectedVariant(of: recipe) { LostStepsCard(recipe: recipe, variant: variant) }
            OutdatedAllergiesCard()
            if !check.conflicts.isEmpty {
                AllergyCard(check: check, isSaved: true) { ingredients in
                    guard let variant = recipes.selectedVariant(of: recipe) else { return }
                    recipes.change(recipe.id, variant, text: without(ingredients), kind: .variant, meal: leavesOut)
                } onNotEating: { person in
                    recipes.leaveOut(person.id, of: recipe.id)
                    meal?.leaveOut(person.id)
                }
                .disabled(recipes.changes[recipe.id]?.status == .running)
            }
            if let unsure = check.unsure { UncheckedAllergyCard(text: unsure) }
            if let place = meal?.place { KeepApartCards(all: plan.keepApart(at: place, recipes, in: household.household)) }
            notEating(check, separate: meal.flatMap { plan.separate($0, showing: shown) }) { isSeparate in
                recipes.countEveryone(in: recipe.id)
                if isSeparate { meal?.countTapped() } else { meal?.countEveryone() }
            }
            if let stock, stock.missing + stock.notEnough > 0 {
                PantryCard(ingredients: content.ingredients, stock: stock) { names in
                    guard let variant = recipes.selectedVariant(of: recipe) else { return }
                    recipes.change(recipe.id, variant, text: without(names), kind: .variant, meal: leavesOut)
                } onAdd: { foods in
                    Task { await shoppingList.add(foods, toasts: toasts) }
                }
                .disabled(recipes.changes[recipe.id]?.status == .running || shoppingList.isAdding)
            }
        }
        // Someone may have added an allergy, or cooked or shopped, since.
        .task { await recipes.load() }
        .task { await pantry.load() }
        .task { await shoppingList.load() }
        .task { if meal != nil { await plan.load() } }
        .onChange(of: meal.map { plan.leftOut(of: $0, showing: shown) }) { old, new in
            if let old, let new { meal?.planChanged(from: old, to: new) }
        }
        // The dish of the variant on screen, so that "Cooked it" starts from its servings.
        .onChange(of: shown.flatMap { shown in meal.flatMap { plan.servings(of: $0, showing: shown) } }, initial: true) {
            if let variant, let open = meal { meal?.show(variant, planned: plan.servings(of: open, showing: variant.id)) }
        }
        .onChange(of: shown) {
            if let variant, let open = meal { meal?.show(variant, planned: plan.servings(of: open, showing: variant.id)) }
        }
        .onAppear { recipes.recipeAppeared(recipe.id) }
        .onDisappear { recipes.recipeDisappeared(recipe.id) }
    }

    /// Who doesn't eat it. With separate food at the meal, the others have their own: only those tapped here can be undone.
    @ViewBuilder
    private func notEating(_ check: AllergyCheck, separate: MealTable.Seat?, onUndo: @escaping (_ isSeparate: Bool) -> Void) -> some View {
        if let separate, !separate.dish.isShared, let eaters = separate.eaters, !eaters.isEmpty {
            Label("Only for \(PlanText.names(eaters, in: household.household))", systemImage: "person")
                .font(.subheadline)
                .foregroundStyle(Color.inkSecondary)
        }
        let away = check.notEating(in: household.household).filter { person in
            separate.map { ($0.eaters?.contains(person.id) ?? true) && meal?.tapped.contains(person.id) == true } ?? true
        }
        if !away.isEmpty { NotEatingRow(names: away.map(\.name)) { onUndo(separate != nil) } }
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
            title: result.title, cover: result.cover, content: result.content, times: result.times,
            check: AllergyCheck(result.checks, eaters: Set(result.eaters), in: household.household)
        ) { check, _, _ in
            OutdatedAllergiesCard(isDraftOutdated: recipes.isOutdated(job))
            AllergyCard(check: check, isSaved: false) { ingredients in
                recipes.retry(job.id, with: job.request.without(ingredients))
            } onNotEating: { person in
                var request = job.request
                request.away.insert(person.id)
                recipes.retry(job.id, with: request)
            }
            if let unsure = check.unsure { UncheckedAllergyCard(text: unsure) }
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
    /// Whether "Start cooking" goes back to what is on the stove.
    let goesOn: (RecipeVariant) -> Bool
    let cook: (RecipeVariant) -> Void
    let cooked: (RecipeVariant) -> Void
    let plan: (RecipeVariant) -> Void
    let readyBy: (RecipeVariant) -> Void
    let favourite: (RecipeVariant) -> Void
    let rename: (RecipeVariant) -> Void
    let delete: (RecipeVariant) -> Void
    let photo: (RecipeVariant) -> Void
}

/// The recipe as a page: cover, cards, ingredients and steps
/// ([Recipe](../../../../docs/design/recipes.md#recipe-pushed)).
struct RecipePage<Cards: View, Bar: View>: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(PhotosModel.self) private var photos

    let title: String
    let cover: Int
    /// Nil for a recipe that isn't saved.
    private let recipe: Recipe?
    /// The planned meal it is open for.
    @Binding private var meal: OpenMeal?
    /// Who doesn't eat it. Nil without one.
    private let leavesOut: Set<UUID>?
    private let unsaved: RecipeContent?
    private let unsavedTimes: RecipeTimes?
    /// The server's check, for a recipe that isn't saved.
    private let unsavedCheck: AllergyCheck?
    private let actions: RecipePageActions?
    private let highlights: (RecipeVariant) -> RecipeHighlights
    /// At the bottom, for the variant that is showing.
    private let bar: (RecipeVariant) -> Bar
    /// Gets the recipe as shown, and what the pantry has of it (nil until that is known).
    private let cards: (AllergyCheck, RecipeContent, RecipeStock?) -> Cards

    @State private var isTitleHidden = false

    init(
        recipe: Recipe, meal: Binding<OpenMeal?>, leavesOut: Set<UUID>?, actions: RecipePageActions,
        highlights: @escaping (RecipeVariant) -> RecipeHighlights,
        @ViewBuilder bar: @escaping (RecipeVariant) -> Bar,
        @ViewBuilder cards: @escaping (AllergyCheck, RecipeContent, RecipeStock?) -> Cards
    ) {
        title = recipe.title
        cover = recipe.cover
        self.recipe = recipe
        _meal = meal
        self.leavesOut = leavesOut
        unsaved = nil
        unsavedTimes = nil
        unsavedCheck = nil
        self.actions = actions
        self.highlights = highlights
        self.bar = bar
        self.cards = cards
    }

    init(
        title: String, cover: Int, content: RecipeContent, times: RecipeTimes?, check: AllergyCheck,
        @ViewBuilder cards: @escaping (AllergyCheck, RecipeContent, RecipeStock?) -> Cards
    ) where Bar == EmptyView {
        self.title = title
        self.cover = cover
        recipe = nil
        _meal = .constant(nil)
        leavesOut = nil
        unsaved = content
        unsavedTimes = times
        unsavedCheck = check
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
        variant.map { recipes.content(of: $0, meal: meal) } ?? unsaved
    }

    /// Only for a saved recipe: one that isn't can't be cooked from.
    private var stock: RecipeStock? {
        guard variant != nil, pantry.state == .loaded, let shown else { return nil }
        return RecipeStock(shown.ingredients, in: PantryIndex(pantry.items))
    }

    var body: some View {
        let stock = stock
        ScrollViewReader { scroll in
            page(stock) { withAnimation { scroll.scrollTo(NutritionSection.id, anchor: UnitPoint(x: 0, y: 0.2)) } }
        }
    }

    private func page(_ stock: RecipeStock?, onShowNutrition: @escaping () -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header(stock)
                if let content, let shown {
                    let check = unsavedCheck ?? recipes.check(variant, of: recipe?.id ?? UUID(), meal: leavesOut, in: household.household)
                    VStack(alignment: .leading, spacing: 24) {
                        if let recipe, let actions { VariantChips(recipe: recipe, actions: actions) }
                        cards(check, shown, stock)
                        if let variant {
                            servings(variant)
                            if let meal { DishParts(open: meal, title: title, variant: variant) }
                        }
                        RecipeBody(
                            content: shown, times: variant?.current.times ?? unsavedTimes, variant: variant, stock: stock, check: check,
                            photos: recipe.flatMap { recipe in variant.map { RecipePhotos(recipe, $0) } }, written: content.servings, highlights: variant.map(highlights) ?? RecipeHighlights(),
                            nutrition: variant?.current.nutrition, onShowNutrition: onShowNutrition,
                            onReadyBy: variant.flatMap { variant in actions.map { actions in { actions.readyBy(variant) } } },
                            goesOn: variant.flatMap { actions?.goesOn($0) } ?? false, onCook: variant.flatMap { variant in actions.map { actions in { actions.cook(variant) } } })
                        if let variant, let actions {
                            Button { actions.cooked(variant) } label: { Text("Cooked it").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                        }
                        if variant != nil, check.eating.contains(where: { !$0.allergies.isEmpty }) {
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

    private var photo: UUID? { recipe.flatMap { photos.cover(of: $0, variant) } }

    /// "Add a photo" or "Change", and what became of one that isn't sent yet.
    private func photoButton(_ recipe: Recipe, _ variant: RecipeVariant, _ actions: RecipePageActions) -> some View {
        FlowLayout {
            Button { actions.photo(variant) } label: {
                Label(photo == nil ? "Add a photo" : "Change", systemImage: "camera")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(.white.opacity(0.2), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(photo == nil ? Text("Add a photo") : Text("Change the photo"))
            if let waiting = photos.waitingCover(at: .variant(variant.id, of: recipe.id)) ?? photos.waitingCover(at: .recipe(recipe.id)), waiting.id == photo {
                CoverStatus(photo: waiting)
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
            if let recipe, let variant, let actions { photoButton(recipe, variant, actions) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 40)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // White on any photo: the shade is there where the text starts, however long it is.
        .background {
            if photo != nil {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 80)
                    Color.black.opacity(0.6)
                }
                .padding(.top, -70)
            }
        }
        .padding(.top, 80)
        .frame(maxWidth: .infinity, minHeight: photo == nil ? 268 : 320, alignment: .bottomLeading)
        .background { CoverBackground(title: title, cover: cover, photo: photo) }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: HeaderBottomKey.self, value: proxy.frame(in: .named("page")).maxY)
            }
        }
    }

    private func meta(_ content: RecipeContent, _ stock: RecipeStock?) -> String {
        let today = Day()
        let expiring = stock?.ingredients.filter { $0.expiresOn.map { (0...2).contains($0.days(since: today)) } ?? false }.count ?? 0
        let parts = [
            Amount.minutes(variant?.current.totalMinutes ?? content.totalMinutes),
            String(localized: "serves \(content.servings)"),
            expiring > 0 ? String(localized: "uses \(expiring) expiring") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private func servings(_ variant: RecipeVariant) -> some View {
        ServingsStepper(written: variant.current.content.servings, count: Binding { recipes.servings(of: variant, meal: meal) } set: {
            if meal == nil { recipes.setServings($0, of: variant) } else { meal?.setServings($0, of: variant) }
        })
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
    /// How long the steps take, if anybody knows.
    let times: RecipeTimes?
    /// The variant it is the current version of: what is missing can be asked for. Nil for an old one, or one that isn't saved.
    var variant: RecipeVariant?
    var stock: RecipeStock?
    var check = AllergyCheck()
    /// Nil for a recipe that isn't saved.
    var photos: RecipePhotos?
    /// The recipe's own servings: steps can mention amounts too, and those stay as written when the ingredients are
    /// scaled.
    var written: Int?
    /// What the last change touched.
    var highlights = RecipeHighlights()
    /// Of one serving, whatever the number of servings on screen.
    var nutrition: RecipeNutrition?
    var onShowNutrition: () -> Void = {}
    /// Only for a recipe that can be planned.
    var onReadyBy: (() -> Void)?
    /// Only for a saved recipe, as it is now.
    var goesOn = false
    var onCook: (() -> Void)?

    /// VoiceOver goes along when the strip's tap scrolls to the section.
    @AccessibilityFocusState private var isNutritionFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private let numberWidth: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let nutrition, NutritionCard.shows(nutrition, canAsk: variant != nil) {
                NutritionCard(nutrition: nutrition, content: content, variant: variant) {
                    onShowNutrition()
                    isNutritionFocused = true
                }
            }
            ingredients
            steps
            if let photos { OtherPhotos(all: photos) }
            if let nutrition, NutritionSection.shows(nutrition) { NutritionSection(nutrition: nutrition, content: content, isFocused: $isNutritionFocused) }
        }
    }

    private var ingredients: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Ingredients")
            ForEach(Array(content.ingredients.enumerated()), id: \.offset) { index, ingredient in
                IngredientRow(
                    ingredient: ingredient, stock: stock?.ingredients[index], isChanged: highlights.ingredients.contains(index),
                    warnings: check.notes(ingredient: index))
                Divider().overlay(Color.hairline)
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                heading("Steps")
                if let times {
                    Text(StepTimesText.total(times))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .accessibilityLabel(StepTimesText.total(times, Amount.spokenMinutes))
                }
                if let written, written != content.servings {
                    Group {
                        if times == nil {
                            Text("Amounts and times in the steps are for \(written) servings.")
                        } else {
                            if let note = StepTimesText.servings(written: written, shown: content.servings) { Text(note) }
                            Text("Amounts in the steps are for \(written) servings.")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
                }
            }
            if let onCook, !content.steps.isEmpty {
                Button(action: onCook) { Text(goesOn ? "Back to cooking" : "Start cooking").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            if let onReadyBy, !content.steps.isEmpty {
                Button("Ready by…", systemImage: "clock", action: onReadyBy)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            if times == nil, let variant, !content.steps.isEmpty { StepTimesCard(variant: variant) }
            ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 8) {
                    stepText(index, step)
                    if let photos {
                        // Under the text, where there is room next to the number.
                        StepPhotoTiles(all: photos, step: index + 1).padding(.leading, typeSize.isAccessibilitySize ? 0 : numberWidth + 14)
                    }
                }
                .padding(.vertical, 6)
                .background { if highlights.steps.contains(index) { ChangedBackground() } }
            }
        }
    }

    private func stepText(_ index: Int, _ step: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(index + 1, format: .number)
                .font(.title2.bold())
                .fontDesign(.serif)
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: numberWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(step)
                    .foregroundStyle(Color.ink)
                    .textSelection(.enabled)
                if let time = times?.steps[index] {
                    Label(StepTimesText.step(time), systemImage: time.handsOff ? "flame" : "clock")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel(StepTimesText.step(time, Amount.spokenMinutes))
                }
                AllergyNotes(notes: check.notes(step: index))
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(highlights.steps.contains(index) ? Text("Changed") : Text(verbatim: ""))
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
    /// "Mihai: allergic to nuts"
    let warnings: [String]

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
                AllergyNotes(notes: warnings)
            }
            Spacer(minLength: 0)
            if let day = soon { ExpiryPill(day: day, isEstimated: stock?.isEstimated ?? false) }
        }
        .foregroundStyle(Color.ink)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background {
            if !warnings.isEmpty {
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
        let changed = isChanged ? [String(localized: "Changed")] : []
        let pantry = [
            stock?.state.spoken, stock.flatMap(RecipeStockText.note),
            soon.map { Expiry.spoken($0, isEstimated: stock?.isEstimated ?? false) },
        ].compactMap { $0 }
        return ([name] + pantry + changed + warnings).joined(separator: ", ")
    }
}

/// Under an ingredient or a step that isn't safe for someone.
struct AllergyNotes: View {
    let notes: [String]

    var body: some View {
        ForEach(notes, id: \.self) { note in
            Label(note, systemImage: "exclamationmark.triangle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.beet)
        }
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

/// For how many a recipe is shown or planned.
struct ServingsStepper: View {
    /// What the recipe is written for.
    let written: Int
    @Binding var count: Int

    var body: some View {
        let range = RecipeRequest.servingsRange
        Stepper(value: $count, in: range.lowerBound...max(range.upperBound, written)) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Serves \(count)")
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(Color.ink)
                if count != written {
                    Text("Scaled from \(written)")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                }
            }
        }
    }
}
