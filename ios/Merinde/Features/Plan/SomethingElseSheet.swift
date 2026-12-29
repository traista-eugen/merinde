import SwiftUI

/// Gives one person something else at a planned meal: a changed variant of the shared dish, a saved recipe or a new one.
/// Has it written first where needed, and keeps the request until there is an answer.
@MainActor
@Observable
final class SomethingElseModel {
    enum Kind: Equatable { case changed, saved, new }

    enum Status: Equatable {
        case idle, writing, saving
        /// Written, but it breaks an allergy of theirs, so it isn't saved.
        case conflict([MemberCheck])
        /// It isn't surely safe for them.
        case asks(MealTable.Food, question: String)
        case failed(AIFailure)
        /// Written if it had to be, but it isn't in the plan yet.
        case unsaved(MealTable.Food)
    }

    let place: MealPlace
    let person: UUID
    private(set) var status = Status.idle

    private struct Asked: Equatable {
        /// Nil for a new recipe.
        let base: RecipeVersion.ID?
        let text: String
    }

    /// What is being written, or was when the answer got lost: the same again, so nothing is written twice.
    private var asked: (what: Asked, call: AICall)?
    /// The dishes on screen at the tap.
    private var seen: [PlannedMeal.ID] = []
    /// The recipe of the dish they were to share: saved with one more person, that has a new id.
    private var given: RecipeVariant.ID?
    private var task: Task<Void, Never>?

    private let plan: PlanModel
    private let recipes: RecipesModel
    private let household: () -> HouseholdInfo?

    init(place: MealPlace, person: UUID, plan: PlanModel, recipes: RecipesModel, household: @escaping () -> HouseholdInfo?) {
        (self.place, self.person, self.plan, self.recipes, self.household) = (place, person, plan, recipes, household)
    }

    var isBusy: Bool { status == .writing || status == .saving }

    /// Of what is there now, for this person.
    func question(_ food: MealTable.Food) -> String? {
        switch food {
        // One that isn't there any more can't be given either.
        case .dish(let id): plan.dishes(at: place).first { $0.id == id }.flatMap { recipes.planQuestion($0.variantID, for: [person], in: household()) }
        case .recipe(let id): recipes.planQuestion(id, for: [person], in: household())
        case .nothing: nil
        }
    }

    /// Has a dish written and plans it. `base` is the dish to change, nil for a new one. Done when it returns something.
    func write(_ text: String, changing base: RecipeVariant?) async -> PlanModel.Saved? {
        guard !isBusy else { return nil }
        let what = Asked(base: base?.current.id, text: text)
        if let asked, asked.what != what { recipes.giveUp(asked.call) }
        let call = asked?.what == what ? asked!.call : AICall()
        asked = (what, call)
        seen = plan.dishes(at: place).map(\.id)
        status = .writing
        var result: PlanModel.Saved?
        let work = Task {
            do {
                let written = if let base {
                    try await recipes.writeVariant(of: base, text: text, for: [person], call)
                } else {
                    try await recipes.writeRecipe(text, for: [person], call)
                }
                guard !Task.isCancelled else { return }
                asked = nil
                switch written {
                case .saved(let variant): result = await put(.recipe(variant), seen: nil)
                case .conflict(let checks): status = .conflict(checks)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let failure = AIFailure(error)
                if failure != .interrupted { asked = nil }
                status = .failed(failure)
            }
        }
        task = work
        await work.value
        return result
    }

    /// Gives them a dish that is there. Nil when there is a question or a failure to show.
    func give(_ food: MealTable.Food) async -> PlanModel.Saved? {
        guard !isBusy else { return nil }
        let dishes = plan.dishes(at: place)
        seen = dishes.map(\.id)
        given = if case .dish(let id) = food { dishes.first { $0.id == id }?.variantID } else { nil }
        return await put(food, seen: nil)
    }

    /// "Plan it anyway", or once more after a failure.
    func again(_ food: MealTable.Food, seen question: String? = nil) async -> PlanModel.Saved? { await put(food, seen: question) }

    private func put(_ food: MealTable.Food, seen question: String?) async -> PlanModel.Saved? {
        status = .saving
        let person = person
        let saved = await plan.change(place, dishes: seen, seen: question, question: { self.question(food) }, isThere: { has(food, $0) }) {
            $0.giving(food, to: person)
        }
        switch saved {
        case .all, .notAll:
            status = .idle
            return saved
        case .asks: status = self.question(food).map { .asks(food, question: $0) } ?? .idle
        case .failed: status = .unsaved(food)
        }
        return nil
    }

    private func has(_ food: MealTable.Food, _ table: MealTable) -> Bool {
        let dish = table.dish(of: person)
        return switch food {
        case .nothing: table.leftOut.contains(person)
        case .recipe(let variant): dish?.variantID == variant
        case .dish(let id): dish?.id == id || given != nil && dish?.variantID == given
        }
    }

    func dismissQuestion() { if case .asks = status { status = .idle } }

    /// The person leaves or taps Stop. What was written by then is in Recipes.
    func stop() {
        task?.cancel()
        task = nil
        if let asked { recipes.giveUp(asked.call) }
        asked = nil
        if status == .writing { status = .idle }
    }
}

/// "Something else for Ioana" ([Separate food](../../../../docs/design/pantry-plan-list.md#separate-food)).
struct SomethingElseSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household

    let place: MealPlace
    let person: UUID
    let onDone: (PlanModel.Saved) -> Void

    var body: some View {
        SomethingElsePage(
            model: SomethingElseModel(place: place, person: person, plan: plan, recipes: recipes, household: { [household] in household.household }),
            onDone: onDone)
    }
}

private struct SomethingElsePage: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    @State var model: SomethingElseModel
    let onDone: (PlanModel.Saved) -> Void

    @State private var picked = SomethingElseModel.Kind.changed
    @State private var text = ""
    @State private var isPicking = false
    @FocusState private var isTyping: Bool

    private var home: HouseholdInfo? { household.household }
    private var member: HouseholdMember? { home?.members.first { $0.userID == model.person } }
    private var table: MealTable? { plan.table(at: model.place) }
    private var name: String { PlanText.names([model.person], in: home) }

    /// Those of the shared dish. Nil when its recipe isn't here.
    private var base: RecipeVariant? { table?.shared?.variantID.flatMap(recipes.variant) }
    private var kind: SomethingElseModel.Kind { picked == .changed && base == nil ? .new : picked }

    var body: some View {
        let table = table, dish = table?.dish(of: model.person)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: String(localized: "Something else for \(name)"), subtitle: subtitle(table, dish), initials: member?.initials) { close() }
                if let table, table.canChange(model.person) {
                    if model.status == .writing {
                        writing
                    } else {
                        problem
                        if table.hasRoom(for: model.person) {
                            options
                            if kind != .saved { wish }
                        } else {
                            Text("This meal has \(MealTable.maxOwn) separate dishes already, so \(name) can only have one that is there.")
                                .foregroundStyle(Color.inkSecondary)
                        }
                        others(table, dish)
                    }
                } else {
                    Text("This can't be changed any more.").foregroundStyle(Color.inkSecondary)
                }
            }
            .padding(20)
            .disabled(model.status == .saving)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) { if table?.canChange(model.person) == true, table?.hasRoom(for: model.person) == true { mainButton } }
        .presentationDetents([.large])
        .interactiveDismissDisabled(model.isBusy)
        .onDisappear { model.stop() }
        .sheet(isPresented: $isPicking) {
            PickRecipeSheet(place: model.place, target: .person(model.person)) { finish($0) }
        }
        .alert("Plan it anyway?", isPresented: .init(get: { asked != nil }, set: { if !$0 { model.dismissQuestion() } }), presenting: asked) { asked in
            Button("Cancel", role: .cancel) {}
            Button("Plan it anyway", role: .destructive) { run { await model.again(asked.food, seen: asked.question) } }
        } message: { asked in
            Text(verbatim: asked.question)
        }
    }

    private var asked: (food: MealTable.Food, question: String)? {
        if case .asks(let food, let question) = model.status { (food, question) } else { nil }
    }

    /// "Thursday, dinner · the others: Roast chicken with salad"
    private func subtitle(_ table: MealTable?, _ dish: PlannedMeal?) -> String {
        guard let shared = table?.shared, let title = shared.variantID.flatMap(recipes.recipe(ofVariant:))?.title else { return model.place.title }
        return "\(model.place.title) · \(String(localized: "the others: \(title)"))"
    }

    // MARK: What it can be

    private var options: some View {
        VStack(spacing: 10) {
            if base != nil {
                option(.changed, "Same dish, changed", Text("The least work: cook one base and change a part."), "arrow.triangle.swap")
            }
            option(.saved, "A saved recipe", Text("From the household's recipes"), "book.closed")
            option(.new, "A new one", Text("The AI writes one just for \(name)"), "sparkles")
        }
    }

    private func option(_ kind: SomethingElseModel.Kind, _ title: LocalizedStringKey, _ about: Text, _ symbol: String) -> some View {
        let isOn = self.kind == kind, shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return Button { picked = kind } label: {
            layout {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle").foregroundStyle(isOn ? Color.accentColor : .inkSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.ink)
                    about.font(.subheadline).foregroundStyle(Color.inkSecondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: symbol).foregroundStyle(isOn ? Color.accentColor : .inkSecondary).accessibilityHidden(true)
                }
            }
            .padding(14)
            .background(Color.card, in: shape)
            .overlay(shape.strokeBorder(isOn ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var wish: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kind == .changed ? "What should be different" : "What they'd like").font(.headline).foregroundStyle(Color.ink)
            TextField(kind == .changed ? "For example: chickpeas instead of chicken" : "For example: something with lentils", text: $text, axis: .vertical)
                .lineLimit(1...4)
                .focused($isTyping)
                .padding(14)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(isTooLong ? "That's too long. Make it shorter." : "The AI keeps to their diet and allergies.")
                .font(.footnote)
                .foregroundStyle(isTooLong ? Color.beet : .inkSecondary)
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool {
        trimmed.unicodeScalars.count > (kind == .changed ? RecipeChange.maxLength : RecipeRequest.maxLength)
    }

    /// Without words of their own, a variant is for their diet and allergies, and a new recipe goes with the shared dish.
    private var request: String? {
        guard trimmed.isEmpty else { return isTooLong ? nil : trimmed }
        switch kind {
        case .changed:
            return member?.needs.isEmpty == false ? String(localized: "Make it fit the diet and allergies of whoever eats it") : nil
        case .new:
            let title = table?.shared?.variantID.flatMap(recipes.recipe(ofVariant:))?.title
            return title.map { String(localized: "Something simple that goes with “\($0)”") } ?? String(localized: "Something simple")
        case .saved: return ""
        }
    }

    private var mainButton: some View {
        Group {
            if model.status == .writing {
                Button { model.stop() } label: { Text("Stop").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
            } else {
                Button(action: go) {
                    Text(kind == .changed ? "Write the variant" : kind == .new ? "Write recipe" : "Pick a recipe").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(request == nil || model.isBusy || plan.isPlanning || !connectivity.isOnline)
            }
        }
        .controlSize(.large)
        .padding(16)
        .background(Color.paper)
    }

    /// What there is without writing anything.
    @ViewBuilder
    private func others(_ table: MealTable, _ dish: PlannedMeal?) -> some View {
        let open = table.seats.filter { !$0.dish.isCooked && $0.dish.id != dish?.id }
        VStack(spacing: 0) {
            ForEach(open, id: \.dish.id) { seat in
                let people = PlanText.names(seat.eaters ?? [], in: home)
                Button { run { await model.give(.dish(seat.dish.id)) } } label: {
                    Text(!seat.dish.isShared ? "The same as \(people)" : dish == nil ? "The shared dish" : "Back to the shared dish").modifier(WideLabel())
                }
            }
            if dish != nil, table.giving(.nothing, to: model.person) != nil {
                Button { run { await model.give(.nothing) } } label: { Text("Not eating at home").modifier(WideLabel()) }
            }
        }
        .buttonStyle(.borderless)
        .fontWeight(.semibold)
        .disabled(model.isBusy || plan.isPlanning || !connectivity.isOnline)
    }

    // MARK: How it goes

    private var writing: some View {
        HStack(spacing: 12) {
            ProgressView().accessibilityHidden(true)
            Text(kind == .changed ? "Writing the variant…" : "Writing the recipe…").foregroundStyle(Color.inkSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private var problem: some View {
        switch model.status {
        case .conflict(let checks):
            let check = AllergyCheck(checks, eaters: [model.person], in: home)
            VStack(alignment: .leading, spacing: 8) {
                AllergyCard(check: check, isSaved: false)
                if let unsure = check.unsure { UncheckedAllergyCard(text: unsure) }
            }
        case .failed(let failure):
            message(failure == .changed ? String(localized: "Someone changed this recipe meanwhile. Look at it, then try again.") : failure.explanation)
        case .unsaved(let food):
            VStack(alignment: .leading, spacing: 8) {
                message(String(localized: "Couldn't save the change"))
                Button("Try again") { run { await model.again(food) } }.buttonStyle(.bordered).disabled(!connectivity.isOnline)
            }
        default: EmptyView()
        }
    }

    private func message(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Color.beet)
    }

    private func go() {
        isTyping = false
        guard kind != .saved else { return isPicking = true }
        guard let request else { return }
        let base = kind == .changed ? base : nil
        run { await model.write(request, changing: base) }
    }

    private func run(_ work: @escaping () async -> PlanModel.Saved?) {
        Task { if let saved = await work() { finish(saved) } }
    }

    private func finish(_ saved: PlanModel.Saved) {
        dismiss()
        onDone(saved)
    }

    private func close() {
        model.stop()
        dismiss()
    }
}

/// The whole width can be tapped, and enough of the height.
private struct WideLabel: ViewModifier {
    func body(content: Content) -> some View { content.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
}
