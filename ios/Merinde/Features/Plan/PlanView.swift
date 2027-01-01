import SwiftUI

/// Root of the Plan tab: the meals of the next days, or what to plan
/// ([Plan](../../../../docs/design/pantry-plan-list.md#plan-tab-root)).
struct PlanView: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(PantryModel.self) private var pantry
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(CookingModel.self) private var kitchen
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.selectedTab) private var selectedTab

    @State private var picking: PickTarget?
    @State private var timing: TimingTarget?
    @State private var asksPlanAgain = false
    @State private var asksClear = false
    @State private var asksWho: AtMeal?
    @State private var givesOther: AtMeal?
    /// A meal that isn't planned, maybe because of a wish.
    @State private var changesWish: BlockedMeal?
    /// The shared dish of a meal with separate food.
    @State private var removing: PlannedMeal?
    /// Someone's own dish, though the shared one isn't surely safe for them.
    @State private var risky: Risky?

    private struct AtMeal: Identifiable {
        let place: MealPlace
        var person: UUID?
        var id: MealPlace { place }
    }

    private struct Risky {
        let dish: PlannedMeal
        let question: String
    }

    private struct PickTarget: Identifiable {
        let dish: PlannedMeal
        var id: PlannedMeal.ID { dish.id }
    }

    private struct TimingTarget: Identifiable {
        let recipe: Recipe
        let variant: RecipeVariant
        let meal: PlannedMeal
        var id: PlannedMeal.ID { meal.id }
    }

    private var isPlanned: Bool { !plan.meals.isEmpty || plan.isPlanning }

    var body: some View {
        @Bindable var plan = plan
        let stock = PlanStock(plan.meals, recipes: recipes.recipes, pantry: pantry.state == .loaded ? pantry.items : nil)
        TabRootScaffold(title: "Plan", path: $plan.path) {
            list(stock)
                .toolbar { toolbar }
                .navigationDestination(for: RecipeRoute.self) { RecipeScreen(route: $0) }
        }
        .task { await load() }
        .onChange(of: plan.dishToOpen(stock)?.id, initial: true) {
            guard let dish = plan.dishToOpen(stock) else { return }
            plan.opensMeal = nil
            show(dish)
        }
        .sheet(item: $picking) { PickRecipeSheet(place: $0.dish.place, target: .dish($0.dish)) }
        .sheet(item: $asksWho) { WhoEatsWhatSheet(place: $0.place) }
        .sheet(item: $givesOther) { SomethingElseSheet(place: $0.place, person: $0.person!) { _ in } }
        .sheet(item: $changesWish) { EatsSeparatelySheet(away: $0.away) }
        .sheet(item: $timing) { target in
            ReadyBySheet(
                recipe: target.recipe, variant: target.variant, meal: target.meal, goesOn: goesOn(target.meal), onCook: { cook(target.meal, readyBy: $0) })
        }
        .sheet(isPresented: $plan.isChangingDays, onDismiss: { if !plan.isPlanning { plan.foods = [] } }) { PlanSetupSheet() }
        .confirmationDialog("Plan everything again?", isPresented: $asksPlanAgain, titleVisibility: .visible) {
            Button("Plan again") { plan.planAgain(open(plan.meals)) }
        } message: {
            Text("New meals replace the ones in the plan. The recipes stay in Recipes.")
        }
        .confirmationDialog("Clear the plan?", isPresented: $asksClear, titleVisibility: .visible) {
            Button("Clear plan", role: .destructive) { remove(plan.meals) }
        } message: {
            Text("It goes for everyone in your household. The recipes stay in Recipes.")
        }
        .confirmationDialog(
            "Remove the whole meal?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
            presenting: removing
        ) { dish in
            Button("The whole meal", role: .destructive) { remove(plan.dishes(at: dish.place)) }
            Button("Only this dish") { remove([dish]) }
        } message: { _ in
            Text("Someone has their own dish at this meal. If you remove only the shared one, those who were to eat it count as not eating at home.")
        }
        .alert("Remove it anyway?", isPresented: .init(get: { risky != nil }, set: { if !$0 { risky = nil } }), presenting: risky) { risky in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove([risky.dish]) }
        } message: { risky in
            Text("The shared dish would be for \(PlanText.names(plan.eaters(of: risky.dish) ?? [], in: household.household)) too. \(risky.question)")
        }
    }

    private func load() async {
        async let members: Void = household.load()
        async let stock = pantry.load()
        async let known = recipes.load()
        async let list: Void = shoppingList.load()
        await plan.load()
        _ = await (members, stock, known, list)
    }

    /// What can be planned again: the meals without a cooked dish.
    private func open(_ meals: [PlannedMeal]) -> [PlannedMeal] {
        let cooked = Set(plan.meals.filter(\.isCooked).map(\.place))
        return meals.filter { !cooked.contains($0.place) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if plan.isPlanning {
                Button("Stop") { plan.stop() }
            } else if !plan.meals.isEmpty {
                Menu("More", systemImage: "ellipsis") {
                    Button("Change days", systemImage: "calendar.badge.plus") { plan.isChangingDays = true }
                    Button("Plan again", systemImage: "arrow.triangle.2.circlepath") { asksPlanAgain = true }
                        .disabled(!connectivity.isOnline || open(plan.meals).isEmpty)
                    Button("Clear plan", systemImage: "trash", role: .destructive) { asksClear = true }
                }
            }
        }
    }

    // MARK: The list

    private func list(_ stock: PlanStock) -> some View {
        List {
            if plan.state == .loaded || isPlanned {
                Section { summary(stock) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if let job = plan.job, case .failed(let failure) = job.status { failed(job, failure) }
            ForEach(plan.blocked) { blocked($0) }
            ForEach(plan.unplanned) { unplanned($0, stock) }
            if !plan.isPlanning, !stock.needs.isEmpty { missing(stock) }
            allergyNotes(stock)
            if reminders.missesStarts, let home = household.household, plan.toStart(recipes, in: home).contains(where: { $0.start.start > Date() }) {
                Section { StartRemindersOffNote() }.listRowBackground(Color.card)
            }
            if isPlanned {
                days(stock)
                nutrition(stock)
                if calories.goal != nil, !plan.meals.isEmpty {
                    Section {} footer: {
                        Label("Only you see your goal and the day's total. The others only see how many servings you take.", systemImage: "lock")
                    }
                }
            } else if plan.state == .loaded {
                if plan.foods.isEmpty { useSoon }
                PlanSetupSections()
            }
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .overlay { placeholder }
        .refreshable { await load() }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch plan.state {
        case .loading where !isPlanned:
            ProgressView()
        case .failed(let message) where !isPlanned:
            ContentUnavailableView {
                Label("Couldn't load", systemImage: "exclamationmark.circle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func summary(_ stock: PlanStock) -> some View {
        let count = Set(plan.meals.map(\.place)).union(plan.isPlanning ? plan.job!.places : []).count
        VStack(alignment: .leading, spacing: 10) {
            Text(isPlanned ? "\(PlanText.range(plan.days)) · \(String(localized: "\(count) meals"))" : String(localized: "Nothing planned yet"))
                .foregroundStyle(Color.inkSecondary)
            if let message = plan.errorMessage {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
            }
            if let job = plan.job, job.isRunning {
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text(PlanText.working(job, expiring: soonest(from: job.places.min()!.day, until: job.places.max()!.day).map(\.name), people: people(for: job)))
                        .foregroundStyle(Color.inkSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            } else if !plan.meals.isEmpty, stock.expiring > 0 {
                let all = stock.used == stock.expiring
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: all ? "checkmark" : "clock").foregroundStyle(all ? Color.herb : .saffron).accessibilityHidden(true)
                    Text(all ? "Uses all \(stock.expiring) items expiring this week" : "Uses \(stock.used) of \(stock.expiring) items expiring this week")
                        .foregroundStyle(Color.ink)
                }
            }
        }
        .font(.subheadline)
    }

    /// The dishes whose numbers aren't there yet, all in one go.
    @ViewBuilder
    private func nutrition(_ stock: PlanStock) -> some View {
        let versions = recipes.openNutrition(of: stock.dishes.compactMap(\.variant))
        if !versions.isEmpty, !plan.isPlanning {
            Section {
                NutritionAsk(
                    place: .plan, versions: versions, explanation: String(localized: "The nutrition of some dishes isn't complete yet."),
                    title: "Work out nutrition")
                    .padding(.vertical, 6)
            }
            .listRowBackground(Color.card)
        }
    }

    /// Those eating any of the meals.
    private func people(for job: PlanJob) -> [AllergyCheck.Person] {
        let everyone = household.household?.people ?? []
        let eating = everyone.filter { person in job.slots.contains { !$0.leftOut.contains(person.id) } }
        return eating.isEmpty ? everyone : eating
    }

    /// In the pantry, going bad between these days.
    private func soonest(from first: Day = Day(), until last: Day) -> [PantryItem] {
        pantry.items
            .filter { item in !item.amount.isOut && item.expiresOn.map { $0 >= first && $0 <= last } ?? false }
            .sorted { ($0.expiresOn!, $0.name) < ($1.expiresOn!, $1.name) }
    }

    @ViewBuilder
    private var useSoon: some View {
        let items = soonest(until: Day().adding(days: plan.setup.days - 1))
        if !items.isEmpty {
            Section {
                FlowLayout(spacing: 6) {
                    ForEach(items) { item in
                        let day = item.expiresOn!
                        Button {
                            pantry.path = [.item(item.id)]
                            selectedTab.wrappedValue = .pantry
                        } label: {
                            (Text(verbatim: item.name) + Text(verbatim: "  \(Expiry.text(day, isEstimated: item.isEstimated))").fontWeight(.regular))
                                .modifier(SaffronChip())
                        }
                        .accessibilityLabel(Text(verbatim: "\(item.name), \(Expiry.spoken(day, isEstimated: item.isEstimated))"))
                    }
                }
                .buttonStyle(.plain)
            } header: {
                Label("Use soon", systemImage: "clock").foregroundStyle(Color.saffron).fontWeight(.semibold)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    /// What to buy for the whole plan, in one tap.
    private func missing(_ stock: PlanStock) -> some View {
        let count = stock.needs.count, shown = count > 5 ? 4 : count
        let names = stock.needs.prefix(shown).map(\.name) + (count > shown ? [String(localized: "\(count - shown) more")] : [])
        let toBuy = stock.needs.filter { !shoppingList.covers($0) }
        return Section {
            PlanCard(
                color: .accentColor, symbol: "cart",
                title: "\(String(localized: "\(count) missing")) \(String(localized: "for \(stock.daysToCook) days"))"
            ) {
                Text(names.formatted(.list(type: .and)))
            } actions: {
                if toBuy.isEmpty {
                    Label("On the list", systemImage: "checkmark").foregroundStyle(Color.herb).padding(.vertical, 7)
                } else {
                    Button("Add to list") {
                        Task { await shoppingList.add(toBuy, toasts: toasts) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!connectivity.isOnline || shoppingList.isAdding)
                }
            }
        }
    }

    private func failed(_ job: PlanJob, _ failure: AIFailure) -> some View {
        Section {
            PlanCard(color: .beet, symbol: "exclamationmark.circle", title: String(localized: "Couldn't plan \(job.slots.count) meals")) {
                Text(failure.planExplanation)
                if job.hasPlanned {
                    // Its days may show meals: the old ones, or what the server saved after the connection dropped.
                    Text("What was planned before stays. This is about \(PlanText.range(Set(job.places.map(\.day)).sorted()))")
                } else if !job.mayHaveSaved {
                    Text("Nothing in the plan changed.")
                }
            } actions: {
                if job.canGoOn {
                    Button(job.isRefused ? "Plan the rest" : "Try again") { plan.retry() }.buttonStyle(.borderedProminent).disabled(!connectivity.isOnline)
                }
                Button("Dismiss") { plan.stop() }.buttonStyle(.bordered)
            }
        }
    }

    private func blocked(_ meal: BlockedMeal) -> some View {
        let home = household.household, found = meal.found(in: home)
        return Section {
            PlanCard(color: .beet, symbol: "exclamationmark.triangle", title: String(localized: "Not planned: \(meal.place.title)")) {
                ForEach(Array(found.lines.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
            } actions: {
                // Not where the setup doesn't show it either.
                if (home?.members.count ?? 0) > 1 {
                    ForEach(meal.wishes, id: \.people) { own in
                        Button { changesWish = meal } label: {
                            Text(verbatim: PlanText.wish(own, in: home)).multilineTextAlignment(.leading)
                                .font(.subheadline).foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Plan another") { plan.planAgain(meal) }
                    .buttonStyle(.borderedProminent)
                ForEach(found.canStayAway) { person in
                    Button(person.notEating) { plan.planAgain(meal, leavingOut: person.id) }.buttonStyle(.bordered)
                }
                Button("Dismiss") { plan.dismissBlocked(meal.place) }.buttonStyle(.bordered)
            }
            .disabled(plan.isPlanning || !connectivity.isOnline)
        }
    }

    private func unplanned(_ meals: UnplannedMeals, _ stock: PlanStock) -> some View {
        Section {
            PlanCard(color: .saffron, symbol: "exclamationmark.circle", title: String(localized: "\(meals.slots.count) meals aren't planned")) {
                Text(verbatim: meals.slots.map(\.place.title).formatted(.list(type: .and)))
                switch meals.reason {
                case .failed: Text("The plan came back incomplete, so nothing changed there.")
                case .tooMany: Text("These were too many dishes to plan at once.")
                case .refused: Text("Merinde won't plan these. You can still pick saved recipes for them.")
                }
            } actions: {
                // What it won't do, it won't do the second time.
                if meals.reason != .refused {
                    Button(meals.reason == .failed ? "Try again" : "Plan now") { plan.planAgain(meals, stock) }.buttonStyle(.borderedProminent)
                }
                Button("Dismiss") { plan.dismiss(meals) }.buttonStyle(.bordered)
            }
            .disabled(plan.isPlanning || !connectivity.isOnline)
        }
    }

    /// What the warnings on the meals below can't say.
    @ViewBuilder
    private func allergyNotes(_ stock: PlanStock) -> some View {
        let unsure = AllergyCheck.unsure(stock.dishes.filter { !$0.meal.isCooked }.compactMap { dish in
            guard let recipe = dish.recipe, let variant = dish.variant else { return nil }
            return AllergyCheck.Dish(id: variant.id, title: recipe.title, variant: variant.name, check: check(dish))
        })
        if !plan.meals.isEmpty, recipes.mayBeOutdated || unsure != nil {
            Section {
                OutdatedAllergiesCard()
                if let unsure {
                    UncheckedAllergyCard(
                        text: String(localized: "Merinde can't be sure about these. Read the ingredients and the labels."), dishes: unsure)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // MARK: Days

    private func check(_ dish: PlannedDish) -> AllergyCheck { plan.check(dish, in: household.household) }

    private func days(_ stock: PlanStock) -> some View {
        let planning = plan.isPlanning ? plan.job!.places : []
        return ForEach(plan.days, id: \.self) { day in
            let places = Set(plan.meals.map(\.place)).union(planning).filter { $0.day == day }.sorted()
            Section {
                ForEach(places, id: \.self) { place in
                    if planning.contains(place) {
                        PlanningRow(meal: place.meal)
                    } else {
                        let dishes = stock.dishes.filter { $0.meal.place == place }
                        ForEach(dishes) { row($0, of: dishes) }
                    }
                }
                .listRowBackground(Color.card)
            } header: {
                // Not while its meals change.
                let isPlanning = places.contains(where: planning.contains)
                let own = isPlanning ? nil : ownDay(day, stock)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        let name = Text(day.weekdayName)
                            .font(.title3.bold())
                            .fontDesign(.serif)
                            .foregroundStyle(Color.ink)
                            .accessibilityAddTraits(.isHeader)
                        if let own {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline) {
                                    name
                                    Spacer(minLength: 12)
                                    OwnDayTotal(total: own.total, goal: own.goal)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    name
                                    OwnDayTotal(total: own.total, goal: own.goal)
                                }
                            }
                        } else {
                            name
                        }
                        Spacer(minLength: 0)
                        let meals = open(plan.meals.filter { $0.place.day == day })
                        if !meals.isEmpty {
                            Button { plan.planAgain(meals) } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .frame(width: 44, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .foregroundStyle(Color.inkSecondary)
                            .accessibilityLabel("\(day.weekdayName): plan this day again")
                            .disabled(plan.isPlanning || !connectivity.isOnline)
                        }
                    }
                    if let own {
                        if let missing = NutritionText.missing(own.total) {
                            Text(verbatim: missing).font(.footnote).fontWeight(.regular).foregroundStyle(Color.inkSecondary)
                        }
                    } else if !isPlanning, calories.goal == nil {
                        DayTotals(groups: plan.nutrition(on: day, stock))
                    }
                }
                .textCase(nil)
            }
        }
    }

    /// Someone's own parts against their own goal. Nil without a goal, and for a day without numbers.
    private func ownDay(_ day: Day, _ stock: PlanStock) -> (total: DayNutrition, goal: CalorieGoal)? {
        guard let goal = calories.goal, let me = household.household?.currentUserID else { return nil }
        return plan.nutrition(of: me, on: day) { meal in stock.dishes.first { $0.id == meal.id }?.variant?.current.nutrition }.map { ($0, goal) }
    }

    /// "Your part: 1¼ · ~700 kcal", only with a goal: else the plan is as without.
    private func ownPart(_ dish: PlannedDish) -> OwnPart? {
        guard calories.goal != nil, let me = household.household?.currentUserID else { return nil }
        return OwnPart(dish.meal, of: me, dish.variant?.current.nutrition)
    }

    /// `dishes` are all of its meal.
    private func row(_ dish: PlannedDish, of dishes: [PlannedDish]) -> some View {
        let canChange = !plan.isPlanning && connectivity.isOnline, canPlan = canChange && !open([dish.meal]).isEmpty
        let home = household.household, members = (home?.members.count ?? 0) > 1 ? home!.members : []
        let people = dishes.count > 1 || !dish.meal.isShared ? plan.eaters(of: dish.meal) : nil
        let apart = dishes.count > 1 ? plan.keepApart(at: dish.meal.place, recipes, in: home).filter { $0.meal == dish.id }.map(\.notice) : []
        let start = dish.meal.isCooked ? nil : dish.variant.flatMap { plan.start(of: dish.meal, $0.current, in: home) }
        let isWithout = dish.meal.timing.ready == .never && !dish.meal.isCooked && home?.mealTimes[dish.meal.place.meal] != nil
        let canTime = dish.variant != nil && !dish.meal.isCooked
        return MealRow(
            dish: dish, shared: dishes.first { $0.meal.isShared }, eaters: people.map { PlanText.names($0, in: home, alone: !dish.meal.isShared) },
            initials: members.filter { people?.contains($0.userID) ?? false }.map(\.initials), isFirst: dish.id == dishes.first?.id,
            notices: check(dish).notices, apart: apart.uniqued(),
            time: start.map { ReadyByText.row($0, on: dish.meal.place.day) } ?? (isWithout ? String(localized: "No set time") : nil),
            part: ownPart(dish), hasStart: start != nil, cook: members.first { $0.userID == plan.cook(of: dish.meal) }.flatMap { $0.displayName ?? home?.shownName(of: $0) },
            onOpen: { show(dish) }, onTime: { time(dish) }
        )
        .disabled(dish.recipe == nil)
        .swipeActions(edge: .trailing) {
            // Not the destructive role: the row goes when the plan does.
            Button("Remove", systemImage: "trash") { askToRemove(dish.meal) }.tint(Color.beet)
            Button("Pick a recipe", systemImage: "book.closed") { picking = PickTarget(dish: dish.meal) }
                .tint(Color.inkSecondary)
        }
        .swipeActions(edge: .leading) {
            if canPlan, dish.meal.isShared {
                Button("Plan again", systemImage: "arrow.triangle.2.circlepath") { plan.planAgain([dish.meal]) }.tint(Color.accentColor)
            }
        }
        .contextMenu {
            if canTime, dish.content?.steps.isEmpty == false {
                Button(goesOn(dish.meal) ? "Back to cooking" : "Start cooking", systemImage: "flame") { cook(dish.meal) }
            }
            if !dish.meal.isShared, people?.count == 1, let person = people?.first {
                Button("Something else for \(PlanText.names([person], in: home))", systemImage: "person.crop.circle.badge.plus") {
                    givesOther = AtMeal(place: dish.meal.place, person: person)
                }
                .disabled(!canChange || dish.meal.isCooked)
            }
            if members.count > 1 { Button("Who eats what", systemImage: "person.2") { asksWho = AtMeal(place: dish.meal.place) } }
            if dish.meal.isShared {
                Button("Plan this meal again", systemImage: "arrow.triangle.2.circlepath") { plan.planAgain([dish.meal]) }.disabled(!canPlan)
            }
            Button("Pick a saved recipe", systemImage: "book.closed") { picking = PickTarget(dish: dish.meal) }
            if canTime {
                Button("Ready by…", systemImage: "clock") { time(dish) }
                if !members.isEmpty {
                    Picker(selection: Binding { plan.cook(of: dish.meal) } set: { cooks($0, dish.meal) }) {
                        ForEach(members) { Text(verbatim: home?.shownName(of: $0) ?? "").tag(UUID?.some($0.userID)) }
                    } label: {
                        Label("Who cooks", systemImage: "person")
                    }
                    .pickerStyle(.menu)
                    .disabled(!connectivity.isOnline)
                }
            }
            Button("Remove", systemImage: "trash", role: .destructive) { askToRemove(dish.meal) }
        }
    }

    /// Opens the recipe as planned: that variant, for those servings and without those the meal leaves
    /// out, as long as it is open.
    private func show(_ dish: PlannedDish) {
        guard let recipe = dish.recipe, let variant = dish.variant else { return }
        recipes.select(variant.id, of: recipe.id)
        plan.path = [plan.route(to: recipe.id, variant, for: dish.meal)]
    }

    private func cook(_ meal: PlannedMeal, readyBy: Date? = nil) {
        guard let home = household.household, let id = meal.variantID, let recipe = recipes.recipe(ofVariant: id),
            let variant = recipe.variants.first(where: { $0.id == id })
        else { return }
        kitchen.begin(Cooking(
            recipe, variant, for: plan.opened(meal, variant), readyBy: readyBy, recipes, plan, in: home, now: kitchen.now))
    }

    private func goesOn(_ meal: PlannedMeal) -> Bool {
        meal.variantID.map { kitchen.goesOn($0, for: .dish(Cooking.Meal(meal))) } ?? false
    }

    private func time(_ dish: PlannedDish) {
        guard let recipe = dish.recipe, let variant = dish.variant else { return }
        timing = TimingTarget(recipe: recipe, variant: variant, meal: dish.meal)
    }

    private func cooks(_ person: UUID?, _ meal: PlannedMeal) {
        guard let person, person != plan.cook(of: meal) else { return }
        Task {
            if await !plan.setTiming(TimingChange(cook: person), meal.id) {
                toasts.show(String(localized: "Couldn't save the change"), actionTitle: String(localized: "Try again")) { cooks(person, meal) }
            }
        }
    }

    /// Without their own dish, its people get the shared one. Without the shared one, the question is what stays.
    private func askToRemove(_ dish: PlannedMeal) {
        let table = plan.table(at: dish.place)
        guard let table, table.seats.count > 1 else { return remove([dish]) }
        if dish.isShared { return removing = dish }
        if let question = table.questionBeforeRemoving(dish, recipes, in: household.household) {
            return risky = Risky(dish: dish, question: question)
        }
        remove([dish])
    }

    private func remove(_ meals: [PlannedMeal]) {
        // All that is there of its meals, or only a dish of one.
        let isDish = meals.count == 1 && plan.dishes(at: meals[0].place).count > 1, count = Set(meals.map(\.place)).count
        let title = isDish ? meals[0].variantID.flatMap(recipes.recipe(ofVariant:))?.title : nil
        Task {
            guard await plan.remove(meals) else {
                return toasts.show(String(localized: "Couldn't save the change"), actionTitle: String(localized: "Try again")) { remove(meals) }
            }
            toasts.show(
                isDish ? title.map { String(localized: "Taken out of the plan: \($0)") } ?? String(localized: "Taken out of the plan")
                    : String(localized: "Removed \(count) meals"),
                actionTitle: String(localized: "Undo")) { putBack(meals) }
        }
    }

    private func putBack(_ meals: [PlannedMeal]) {
        Task {
            if await !plan.putBack(meals) {
                toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) { putBack(meals) }
            }
        }
    }
}

/// A tinted card with a title, some lines and buttons.
private struct PlanCard<Lines: View, Actions: View>: View {
    let color: Color
    let symbol: String
    let title: String
    @ViewBuilder let lines: Lines
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(color)
                lines
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
            .accessibilityElement(children: .combine)
            FlowLayout { actions }
                .buttonBorderShape(.roundedRectangle(radius: 17))
                .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 6)
        .listRowBackground(color.opacity(0.1).background(Color.card))
    }
}

/// Under a day's name: what a day of these dishes has, for one person.
private struct DayTotals: View {
    @Environment(HouseholdModel.self) private var household
    let groups: [DayNutrition.Group]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: NutritionText.line(group, in: household.household, total: NutritionText.total(group.total)))
                    if let missing = NutritionText.missing(group.total) { Text(verbatim: missing) }
                }
                .font(.footnote)
                .fontWeight(.regular)
                .monospacedDigit()
                .foregroundStyle(Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: NutritionText.spoken(group, in: household.household)))
            }
        }
    }
}

private struct MealRow: View {
    let dish: PlannedDish
    /// The shared one of its meal, which may be this one.
    let shared: PlannedDish?
    /// Who has it, where others have something else. Nil in a meal of one dish.
    let eaters: String?
    let initials: [String]
    /// The others of a meal are right below it.
    let isFirst: Bool
    let notices: [AllergyCheck.Notice]
    /// What someone with another dish mustn't get any of.
    let apart: [AllergyCheck.Notice]
    /// When to start, or that there is no set time.
    let time: String?
    /// What the person themselves takes, when they have a goal.
    let part: OwnPart?
    let hasStart: Bool
    let cook: String?
    let onOpen: () -> Void
    let onTime: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // With very large text there is no room beside the name.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if let recipe = dish.recipe { CoverTile(title: recipe.title, cover: recipe.cover) }
            VStack(alignment: .leading, spacing: 2) {
                if dish.meal.isShared || eaters == nil {
                    MealLabel(meal: dish.meal.place.meal, cook: cook, eaters: eaters)
                } else {
                    OwnDishLabel(meal: dish.meal.place.meal, eaters: eaters ?? "", initials: initials, cook: cook, showsMeal: isFirst)
                }
                Text(dish.recipe?.title ?? (dish.meal.variantID == nil ? String(localized: "This recipe was deleted") : String(localized: "This recipe couldn't be loaded")))
                    .font(.headline)
                    .fontDesign(.serif)
                    .foregroundStyle(dish.recipe == nil ? Color.inkSecondary : .ink)
                if let same = sameDish {
                    Text(verbatim: same).font(.footnote).foregroundStyle(Color.inkSecondary)
                } else if let recipe = dish.recipe, let variant = dish.variant, recipe.variants.count > 1 {
                    Text(verbatim: variant.name).font(.footnote).foregroundStyle(Color.inkSecondary)
                }
                if let time {
                    Button(action: onTime) {
                        Label(time, systemImage: "clock")
                            .labelStyle(TightLabelStyle())
                            .font(.footnote.weight(hasStart ? .semibold : .regular))
                            .foregroundStyle(hasStart ? Color.accentColor : .inkSecondary)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let part {
                    Text(verbatim: part.shown)
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel(Text(verbatim: part.spoken))
                }
                if !dish.expiring.isEmpty {
                    Text("uses \(dish.expiring.joined(separator: ", "))")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.saffron)
                }
                if !dish.mayGoOff.isEmpty {
                    // As in a sentence: "joi", not "Joi".
                    let day = dish.meal.place.day.date.formatted(.dateTime.weekday(.wide))
                    Text("May go off before \(day): \(dish.mayGoOff.joined(separator: ", "))")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                }
                if !(notices + apart).isEmpty { AllergyPills(notices: notices + apart) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            if dish.meal.isCooked {
                Pill(text: String(localized: "Cooked"), color: .herb)
            } else if let stock = dish.stock, notices.isEmpty {
                StockPill(stock: stock)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        // Not a button: the time in it is one.
        .onTapGesture { if isEnabled { onOpen() } }
        .accessibilityElement(children: .combine)
        // The time is a button of its own, which the label leaves out.
        .accessibilityValue(time ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions { if time != nil { Button("Ready by…", action: onTime) } }
    }

    /// "Same dish, without the sausages", for a variant of the shared dish's recipe.
    private var sameDish: String? {
        guard !dish.meal.isShared, let recipe = dish.recipe, recipe.id == shared?.recipe?.id, let variant = dish.variant else { return nil }
        guard variant.id != shared?.variant?.id else { return String(localized: "Same dish") }
        return String(localized: "Same dish, \(variant.name.prefix(1).localizedLowercase + variant.name.dropFirst())")
    }
}

private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.imageScale(.small)
            // On two lines rather than without the time it's ready.
            configuration.title.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "LUNCH", above a meal's name, or "LUNCH · ANA".
private struct MealLabel: View {
    let meal: Meal
    var cook: String?
    /// Only read out: on screen, the rows below name the others.
    var eaters: String?

    var body: some View {
        Text(verbatim: [meal.title, cook].compactMap { $0 }.joined(separator: " · "))
            .textCase(.uppercase)
            .font(.caption2.bold())
            .kerning(0.5)
            .foregroundStyle(Color.inkSecondary)
            .accessibilityLabel(Text(verbatim: [
                meal.title, eaters.map { String(localized: "for \($0)") }, cook.map { String(localized: "\($0) cooks") },
            ].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// "ONLY IOANA", above her own dish, or "ONLY IOANA · ANA COOKS".
private struct OwnDishLabel: View {
    let meal: Meal
    let eaters: String
    let initials: [String]
    var cook: String?
    /// When no shared dish above says which meal it is.
    let showsMeal: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let only = String(localized: "Only \(eaters)")
        HStack(spacing: 5) {
            // They don't grow with the text, so next to a very large one they are only a dot.
            if !typeSize.isAccessibilitySize {
                HStack(spacing: -4) {
                    ForEach(Array(initials.enumerated()), id: \.offset) {
                        InitialsCircle(initials: $0.element, size: 18, foreground: .white, background: .accentColor)
                    }
                }
                .accessibilityHidden(true)
            }
            // Another name right after theirs has to say why it is there.
            let cooks = cook.map { String(localized: "\($0) cooks") }
            Text(verbatim: [showsMeal ? meal.title : nil, only, cooks].compactMap { $0 }.joined(separator: " · "))
                .textCase(.uppercase)
                .font(.caption2.bold())
                .kerning(0.5)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(Text(verbatim: [meal.title, only, cooks].compactMap { $0 }.joined(separator: ", ")))
        }
    }
}

/// Where a meal is being planned.
private struct PlanningRow: View {
    let meal: Meal
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 46

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.fill).frame(width: size, height: size)
            VStack(alignment: .leading, spacing: 8) {
                MealLabel(meal: meal)
                bar(width: 190, height: 16)
                bar(width: 120, height: 11)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: meal.title))
        .accessibilityValue("Planning")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.fill).frame(maxWidth: width).frame(height: height)
    }
}

#if DEBUG
#Preview {
    PlanView()
        .previewEnvironment()
}
#endif
