import SwiftUI

/// The recipe's variants, one tap apart, and the way to a new one.
struct VariantChips: View {
    @Environment(RecipesModel.self) private var recipes

    let recipe: Recipe
    let actions: RecipePageActions

    /// The request behind a variant that is being made.
    private var request: String? {
        guard let change = recipes.changes[recipe.id], change.kind == .variant, change.status == .running else { return nil }
        return change.text
    }

    var body: some View {
        FlowLayout {
            ForEach(recipe.variants) { variant in
                let isOn = variant.id == recipes.selectedVariant(of: recipe)?.id
                Button { recipes.select(variant.id, of: recipe.id) } label: {
                    HStack(spacing: 5) {
                        if variant.isFavourite {
                            Image(systemName: "heart.fill")
                                .imageScale(.small)
                                .foregroundStyle(isOn ? .white : Color.accentColor)
                                .accessibilityLabel("Favourite")
                        }
                        Text(verbatim: variant.name)
                    }
                    .modifier(FilledChip(isOn: isOn))
                }
                .contextMenu { VariantActions(recipe: recipe, variant: variant, actions: actions) }
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            if let request {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: request.count > 18 ? request.prefix(18) + "…" : request).lineLimit(1)
                }
                .modifier(OutlinedChip(outline: .accentColor))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Making a variant…")
            } else {
                Button(action: actions.newVariant) {
                    Label("Variant", systemImage: "plus")
                        .foregroundStyle(Color.accentColor)
                        .modifier(OutlinedChip(outline: .hairline))
                }
                .accessibilityLabel("New variant")
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
    }
}

/// One of several choices, one of which is on.
struct FilledChip: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn ? .white : Color.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(isOn ? Color.accentColor : .fill, in: Capsule())
            .contentShape(Capsule())
    }
}

private struct OutlinedChip: ViewModifier {
    let outline: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .overlay(Capsule().strokeBorder(outline, lineWidth: 1))
            .contentShape(Capsule())
    }
}

/// In the More menu and behind a long press on a chip.
struct VariantActions: View {
    let recipe: Recipe
    let variant: RecipeVariant
    let actions: RecipePageActions

    /// The chips' own menu is only about the variant.
    var isInToolbar = false

    var body: some View {
        if isInToolbar {
            Button("Add to plan", systemImage: "calendar.badge.plus") { actions.plan(variant) }
            Button("Ready by…", systemImage: "clock") { actions.readyBy(variant) }
            Button("Cooked it", systemImage: "fork.knife") { actions.cooked(variant) }
        }
        if isInToolbar { Button("Photo of the dish", systemImage: "camera") { actions.photo(variant) } }
        Button("Rename variant", systemImage: "pencil") { actions.rename(variant) }
        if recipe.variants.count > 1 {
            Button("Delete variant", systemImage: "trash", role: .destructive) { actions.delete(variant) }
        }
    }
}

/// A variant to rename, delete or plan.
struct VariantTarget: Identifiable {
    let recipe: Recipe.ID
    let variant: RecipeVariant

    var id: RecipeVariant.ID { variant.id }
}

/// Asks for the new name, or whether to really delete.
struct VariantDialogs: ViewModifier {
    @Environment(RecipesModel.self) private var recipes
    @Environment(PhotosModel.self) private var waiting
    @Environment(ToastCenter.self) private var toasts

    @Binding var renaming: VariantTarget?
    @Binding var deleting: VariantTarget?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming?.variant.id) { if let renaming { name = renaming.variant.name } }
            .alert("Rename variant", isPresented: isPresent($renaming), presenting: renaming) { target in
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { rename(target, to: name) }
            }
            .alert("Delete this variant?", isPresented: isPresent($deleting), presenting: deleting) { target in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(target) }
            } message: { target in
                let photos = recipes.photosOnly(in: target.variant, of: target.recipe) + waiting.waiting(at: .variant(target.variant.id, of: target.recipe))
                if photos > 0 {
                    Text("“\(target.variant.name)” and its history are deleted. The other variants stay.") + Text(verbatim: " ")
                        + Text("\(photos) photos are only there and go with it.")
                } else {
                    Text("“\(target.variant.name)” and its history are deleted. The other variants stay.")
                }
            }
    }

    private func isPresent(_ target: Binding<VariantTarget?>) -> Binding<Bool> {
        Binding { target.wrappedValue != nil } set: { if !$0 { target.wrappedValue = nil } }
    }

    private func rename(_ target: VariantTarget, to name: String) {
        Task {
            if await !recipes.rename(target.variant, of: target.recipe, to: name) {
                toasts.show(String(localized: "Couldn't rename it"), actionTitle: String(localized: "Try again")) {
                    rename(target, to: name)
                }
            }
        }
    }

    private func delete(_ target: VariantTarget) {
        Task {
            switch await recipes.delete(target.variant, of: target.recipe) {
            case .done: break
            case .failed:
                toasts.show(String(localized: "Couldn't delete it"), actionTitle: String(localized: "Try again")) {
                    delete(target)
                }
            case .isLast:
                toasts.show(String(localized: "Not deleted: it's the only variant left"), actionTitle: String(localized: "OK")) {}
            }
        }
    }
}
