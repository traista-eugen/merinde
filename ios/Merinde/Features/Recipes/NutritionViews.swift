import SwiftUI

/// Above the ingredients: one serving in four numbers ([Recipe](../../../../docs/design/recipes.md#recipe-pushed), 7).
/// Shown, not judged: no colours for high or low.
struct NutritionCard: View {
    @Environment(RecipesModel.self) private var recipes

    let nutrition: RecipeNutrition
    let content: RecipeContent
    /// The variant whose current version this is. Nil in the history, where nothing is asked.
    let variant: RecipeVariant?
    let onShowMore: () -> Void

    /// Nothing to say in the history about a version nobody asked about.
    static func shows(_ nutrition: RecipeNutrition, canAsk: Bool) -> Bool { nutrition.perServing != nil || !nutrition.canAsk || canAsk }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let values = nutrition.perServing {
                more { strip(values) }
                    .accessibilityLabel(Text(verbatim: spoken(values)))
            } else if !nutrition.canAsk {
                more {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: NutritionText.cantBeWorkedOut).foregroundStyle(Color.ink)
                        missing
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let variant, nutrition.canAsk {
                NutritionAsk(
                    place: .recipe(variant.id), versions: recipes.openNutrition(of: [variant]),
                    explanation: nutrition.perServing == nil ? String(localized: "Merinde can estimate calories and nutrients from the ingredients.") : nil,
                    title: nutrition.perServing == nil ? "Work out nutrition" : "Work out the rest")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func more(@ViewBuilder _ label: () -> some View) -> some View {
        Button(action: onShowMore, label: label)
            .buttonStyle(.plain)
            .accessibilityHint("Shows the nutrition of each ingredient")
    }

    private func strip(_ values: RecipeNutrition.Values) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Never a cut word: two by two when four don't fit, and one below the other when the text is very large.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    kcal(values)
                    Spacer(minLength: 12)
                    protein(values)
                    Spacer(minLength: 12)
                    carbs(values)
                    Spacer(minLength: 12)
                    fat(values)
                }
                Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 8) {
                    GridRow { kcal(values); protein(values) }
                    GridRow { carbs(values); fat(values) }
                }
                VStack(alignment: .leading, spacing: 8) { kcal(values); protein(values); carbs(values); fat(values) }
            }
            missing.font(.footnote.weight(.semibold))
            HStack(spacing: 4) {
                Text(nutrition.isEstimated ? "per serving, estimated" : "per serving")
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func number(_ value: String, _ name: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: value).font(.headline).monospacedDigit().foregroundStyle(Color.ink)
            Text(name).font(.caption).foregroundStyle(Color.inkSecondary)
        }
        .lineLimit(1)
    }

    private func kcal(_ values: RecipeNutrition.Values) -> some View { number(NutritionText.energy(values.kcal, isEstimated: nutrition.isEstimated), "kcal") }
    private func protein(_ values: RecipeNutrition.Values) -> some View { number(NutritionText.grams(values.protein), "protein") }
    private func carbs(_ values: RecipeNutrition.Values) -> some View { number(NutritionText.grams(values.carbs), "carbs") }
    private func fat(_ values: RecipeNutrition.Values) -> some View { number(NutritionText.grams(values.fat), "fat") }

    @ViewBuilder
    private var missing: some View {
        if let text = NutritionText.missing(nutrition, in: content) {
            Text(verbatim: text).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
        }
    }

    private func spoken(_ values: RecipeNutrition.Values) -> String {
        let numbers = "\(String(localized: "Per serving")): \(NutritionText.spoken(values, isEstimated: nutrition.isEstimated))"
        return [numbers, NutritionText.missing(nutrition, in: content)].compactMap(\.self).joined(separator: ", ")
    }
}

/// The button that has the AI estimate what is missing, and what comes of it. For a recipe or for the whole plan.
struct NutritionAsk: View {
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity

    let place: NutritionRequest.Place
    let versions: [RecipeVersion.ID]
    let explanation: String?
    let title: LocalizedStringKey

    var body: some View {
        let request = recipes.nutritionRequest(place, for: versions)
        VStack(alignment: .leading, spacing: 10) {
            switch request?.status {
            case nil: if let explanation { Text(verbatim: explanation).foregroundStyle(Color.ink) }
            case .running: EmptyView()
            case .failed(let failure):
                Label(failure.explanationOfNutrition, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
            case .partly:
                Label(NutritionText.partly, systemImage: "exclamationmark.circle").foregroundStyle(Color.ink)
            }
            if let request, request.status == .running {
                FlowLayout(spacing: 12) {
                    HStack(spacing: 8) {
                        ProgressView().accessibilityHidden(true)
                        Text("Working out nutrition…").foregroundStyle(Color.inkSecondary)
                    }
                    .frame(minHeight: 34)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.updatesFrequently)
                    Button("Stop") { recipes.stopNutrition(request.call) }.bordered()
                }
            } else if request?.status != .failed(.refused), request?.status != .failed(.signedOut) {
                Button(request == nil ? title : "Try again", action: ask)
                    .bordered()
                    .disabled(!connectivity.isOnline)
            }
        }
        .font(.subheadline)
    }

    /// The button goes when the numbers are there, so what came of it is said from here.
    private func ask() {
        Task {
            guard let done = await recipes.workOutNutrition(place, for: versions) else { return }
            AccessibilityNotification.Announcement(done).post()
        }
    }
}

private extension View {
    func bordered() -> some View {
        buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 17)).fontWeight(.semibold)
    }
}

/// Under the steps: all numbers of a serving, and what each ingredient adds to it.
struct NutritionSection: View {
    /// Of its heading, to scroll to.
    static let id = "nutrition"

    let nutrition: RecipeNutrition
    let content: RecipeContent
    /// Of VoiceOver, on the heading.
    let isFocused: AccessibilityFocusState<Bool>.Binding

    /// Only once somebody has asked: until then each row would say the same.
    static func shows(_ nutrition: RecipeNutrition) -> Bool { nutrition.perServing != nil || !nutrition.canAsk }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Nutrition")
                    .font(.title2.bold())
                    .fontDesign(.serif)
                    .foregroundStyle(Color.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(isFocused)
                Text("Per serving").font(.subheadline).foregroundStyle(Color.inkSecondary)
                if let missing = NutritionText.missing(nutrition, in: content) {
                    Text(verbatim: missing).font(.subheadline).foregroundStyle(Color.ink)
                }
            }
            .padding(.bottom, 8)
            .id(Self.id)
            if let values = nutrition.perServing {
                let isEstimated = nutrition.isEstimated
                row("Calories", NutritionText.calories(values.kcal, isEstimated: isEstimated), NutritionText.spokenCalories(values.kcal, isEstimated: isEstimated))
                row("Protein", values.protein)
                row("Carbs", values.carbs)
                row("Fat", values.fat)
                row("of which saturated fat", values.saturated)
            }
            Text("By ingredient")
                .font(.headline)
                .foregroundStyle(Color.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 20)
                .padding(.bottom, 4)
            ForEach(Array(zip(content.ingredients, nutrition.lines).enumerated()), id: \.offset) { _, pair in
                let (ingredient, line) = pair, note = NutritionText.note(line)
                NutritionRow(
                    name: Text(verbatim: ingredient.name), note: note,
                    value: line.kcal.map { NutritionText.calories($0, isEstimated: line.isEstimated) },
                    spoken: line.kcal.map { NutritionText.spokenCalories($0, isEstimated: line.isEstimated) })
            }
            if nutrition.isEstimated {
                Text("Estimates, not measured values. A package can say something else.")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ name: LocalizedStringKey, _ grams: Double) -> some View {
        row(name, NutritionText.grams(grams), NutritionText.spokenGrams(grams))
    }

    private func row(_ name: LocalizedStringKey, _ value: String, _ spoken: String) -> some View {
        NutritionRow(name: Text(name), note: "", value: value, spoken: spoken)
    }
}

private struct NutritionRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    let name: Text
    let note: String
    let value: String?
    let spoken: String?

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        VStack(spacing: 0) {
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    if !note.isEmpty { Text(verbatim: note).font(.footnote).foregroundStyle(Color.inkSecondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(verbatim: value).monospacedDigit().accessibilityLabel(Text(verbatim: spoken ?? value))
                }
            }
            .foregroundStyle(Color.ink)
            .padding(.vertical, 9)
            Divider().overlay(Color.hairline)
        }
        .accessibilityElement(children: .combine)
    }
}
