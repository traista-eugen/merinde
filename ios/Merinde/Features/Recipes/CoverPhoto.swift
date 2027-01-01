import SwiftUI

/// The dish in lists: its photo, or the initial on its colour.
struct RecipeTile: View {
    @Environment(PhotosModel.self) private var photos
    let recipe: Recipe
    let variant: RecipeVariant?

    var body: some View {
        CoverTile(title: recipe.title, cover: recipe.cover)
            .overlay { if let photo = photos.cover(of: recipe, variant) { PhotoView(id: photo, size: .small) } }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Behind the title of a recipe: the photo under a dark gradient, or the colour with the dish's initial. It grows when the
/// page is pulled down.
struct CoverBackground: View {
    let title: String
    let cover: Int
    let photo: UUID?

    var body: some View {
        GeometryReader { proxy in
            let pulled = max(0, proxy.frame(in: .named("page")).minY)
            ZStack(alignment: .topTrailing) {
                Color.cover(cover)
                Text(CoverTile.initial(of: title))
                    .font(.system(size: 230, weight: .bold, design: .serif))
                    .foregroundStyle(.white.opacity(0.13))
                    .offset(x: 6, y: 10 + pulled)
                if let photo {
                    PhotoView(id: photo, size: .full)
                    // For the buttons on top, and the title wherever it ends.
                    Color.black.opacity(0.15)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height + pulled)
            .clipped()
            .offset(y: -pulled)
        }
        .accessibilityHidden(true)
    }
}

/// The recipe or one variant, for a new cover.
@MainActor
struct CoverTarget {
    let recipe: Recipe
    let variant: RecipeVariant
    /// What the variant shows now, of its own.
    let own: UUID?
    /// What shows now.
    let shown: UUID?
    /// What a new photo replaces, on the recipe and on the variant: a photo that comes later stays, and the person is asked.
    private let ofRecipe, ofVariant: SeenCover

    init(_ recipe: Recipe, _ variant: RecipeVariant, _ photos: PhotosModel) {
        (self.recipe, self.variant) = (recipe, variant)
        let place = CoverPlace.variant(variant.id, of: recipe.id)
        own = photos.cover(at: place, variant.coverPhoto)
        shown = photos.cover(of: recipe, variant)
        ofVariant = photos.seenCover(at: place, variant.coverPhoto)
        ofRecipe = photos.seenCover(at: .recipe(recipe.id), recipe.coverPhoto)
    }

    func seen(at place: CoverPlace) -> SeenCover { place == variantPlace ? ofVariant : ofRecipe }

    var variantPlace: CoverPlace { .variant(variant.id, of: recipe.id) }
    /// Where the photo is that shows now.
    var shownPlace: CoverPlace { own == nil ? .recipe(recipe.id) : variantPlace }

    /// A variant that has its own keeps having one. Else it is a choice, as soon as there is more than one variant.
    var isChoice: Bool { own == nil && recipe.variants.count > 1 }

    /// The recipe's, unless it has one already that is of another variant.
    var usual: CoverPlace {
        own != nil || (shown != nil && recipe.variants.first?.id != variant.id) ? variantPlace : .recipe(recipe.id)
    }
}

/// What to do about the photo of a recipe ([Adding a cover](../../../../docs/design/recipes.md#photos)).
struct CoverSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PhotosModel.self) private var photos
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts

    /// As it was when this opened. Someone may change the photo meanwhile, and nobody here saw that one.
    @State private var target: CoverTarget
    @State private var place: CoverPlace
    @State private var taking: PhotoSource?
    @State private var isRemoving = false

    init(target: CoverTarget) {
        _target = State(initialValue: target)
        _place = State(initialValue: target.usual)
    }

    /// One that was never sent only goes from this phone.
    private var isWaiting: Bool { target.shown.map { shown in photos.waiting.contains { $0.id == shown } } ?? false }

    var body: some View {
        NavigationStack {
            List {
                if target.isChoice {
                    Section {
                        Picker("Show it on", selection: $place) {
                            Text("All variants").tag(CoverPlace.recipe(target.recipe.id))
                            Text("Only “\(target.variant.name)”").tag(target.variantPlace)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("Show it on")
                    } footer: {
                        if case .recipe = place, target.recipe.variants.contains(where: { $0.coverPhoto != nil }) { Text("Variants with a photo of their own keep it.") }
                    }
                    .listRowBackground(Color.card)
                }
                Section {
                    Button("Take a photo", systemImage: "camera") { taking = .camera }
                    Button("Choose from library", systemImage: "photo.on.rectangle") { taking = .library }
                    if !target.variant.current.photos.isEmpty {
                        NavigationLink { StepPhotoPicker(all: RecipePhotos(target.recipe, target.variant), isShown: target.shown, onChoose: use) } label: {
                            Label("Use a photo from a step", systemImage: "square.grid.2x2").foregroundStyle(connectivity.isOnline ? Color.accentColor : Color.inkSecondary)
                        }
                        .disabled(!connectivity.isOnline)
                    }
                    if target.shown != nil {
                        Button("Remove photo", systemImage: "trash", role: .destructive) { isRemoving = true }
                            .foregroundStyle(connectivity.isOnline || isWaiting ? Color.beet : Color.inkSecondary)
                            .disabled(!connectivity.isOnline && !isWaiting)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if target.shown != nil, !connectivity.isOnline, !isWaiting { Text("Removing it needs internet.") }
                        if let note = CoverText.replacing(at: place, in: recipes) { Text(note) }
                        Text("Only your household sees it. Where you took it is removed from the photo, and the AI never gets it.")
                    }
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle(target.shown == nil ? "Add a photo" : "Change the photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .confirmationDialog("Remove the photo?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove photo", role: .destructive, action: remove)
        } message: {
            Text(CoverText.removing(target, isWaiting: isWaiting, in: recipes))
        }
        .fullScreenCover(item: $taking) { source in
            PhotoTaking(source: source) { jpeg in
                if let problem = await photos.addCover(jpeg, at: place, target.seen(at: place)) { return problem }
                dismiss()
                return nil
            }
        }
    }

    private func remove() {
        guard let photo = target.shown else { return }
        dismiss()
        if isWaiting { photos.remove(photo) } else { photos.setCover(nil, at: target.shownPlace, target.seen(at: target.shownPlace), toasts: toasts) }
    }

    private func use(_ photo: UUID) {
        dismiss()
        photos.setCover(photo, at: place, target.seen(at: place), toasts: toasts)
    }
}

/// The photos on the steps, to make one the cover.
private struct StepPhotoPicker: View {
    let all: RecipePhotos
    let isShown: UUID?
    let onChoose: (UUID) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(all.version.photos) { photo in
                    Button { onChoose(photo.id) } label: {
                        Color.fill
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { PhotoView(id: photo.id, size: .small) }
                            .overlay(alignment: .bottomTrailing) {
                                if photo.id == isShown { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(6) }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            // The picture is wider than its tile.
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(photo.id == isShown)
                    .accessibilityLabel(Text(verbatim: [all.title(photo.step), photo.caption].compactMap(\.self).joined(separator: ", ")))
                    .accessibilityAddTraits(photo.id == isShown ? .isSelected : [])
                }
            }
            .padding(20)
        }
        .background(Color.paper)
        .navigationTitle("Photos from the steps")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension PhotosModel {
    /// Nil when that worked, else what to say.
    func addCover(_ jpeg: Data, at place: CoverPlace, _ seen: SeenCover) async -> String? {
        do {
            try await addCover(jpeg, at: place, seen: seen)
            return nil
        } catch {
            return String(localized: "Couldn't keep the photo. Your iPhone may be full.")
        }
    }

    /// Goes on when the sheet is gone. Without a photo it takes off the one that is there.
    func setCover(_ photo: UUID?, at place: CoverPlace, _ seen: SeenCover, toasts: ToastCenter) {
        Task {
            switch await setCover(photo, at: place, seen: seen) {
            case .done: break
            case .changed: toasts.show(String(localized: "Someone changed the photo meanwhile"), actionTitle: String(localized: "OK")) {}
            case .failed:
                let message = photo == nil ? String(localized: "Couldn't remove the photo") : String(localized: "Couldn't change the photo")
                toasts.show(message, actionTitle: String(localized: "Try again")) {
                    self.setCover(photo, at: place, seen, toasts: toasts)
                }
            }
        }
    }
}

@MainActor
enum CoverText {
    /// Nil when nothing goes: there is no photo there yet, or something else shows it too.
    static func replacing(at place: CoverPlace, in recipes: RecipesModel) -> String? {
        guard let photo = recipes.coverPhoto(at: place), recipes.uses(of: photo) == [.cover(place)] else { return nil }
        return String(localized: "The photo that is there now is deleted within a day after you change it, as nothing else shows it.")
    }

    /// Where it is a choice, only the recipe's photo can go: the variant has none of its own.
    @MainActor
    static func replacing(_ target: CoverTarget, in recipes: RecipesModel) -> String? {
        guard target.isChoice else { return replacing(at: target.usual, in: recipes) }
        return replacing(at: .recipe(target.recipe.id), in: recipes) == nil
            ? nil : String(localized: "With “For all variants”, the photo that is there now is deleted within a day, as nothing else shows it.")
    }

    static func removing(_ target: CoverTarget, isWaiting: Bool, in recipes: RecipesModel) -> String {
        guard !isWaiting else { return String(localized: "It hasn't been sent yet, so it is gone for good.") }
        let isOnlyHere = target.shown.map { recipes.uses(of: $0) == [.cover(target.shownPlace)] } ?? false
        let variants = target.recipe.variants.count > 1 && target.own == nil ? String(localized: "It goes from every variant that shows it.") : nil
        let end = isOnlyHere
            ? String(localized: "It is deleted within a day, for everyone in your household.") : String(localized: "It stays where else it is used.")
        return [variants, end].compactMap(\.self).joined(separator: " ")
    }

    static func problem(_ problem: WaitingPhoto.Problem) -> String {
        switch problem {
        case .full: String(localized: "The server has no room for more photos now. Yours stays on this iPhone and is tried again.")
        case .refused, .otherChosen: String(localized: "The server can't use this photo. Remove it and choose another one.")
        }
    }
}

/// On a photo that isn't on the server yet.
struct CoverStatus: View {
    @Environment(PhotosModel.self) private var photos
    let photo: WaitingPhoto
    @State private var isAsking = false

    var body: some View {
        if let problem = photo.problem {
            Button { isAsking = true } label: {
                Label("Couldn't be sent", systemImage: "exclamationmark.icloud")
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
            .confirmationDialog("The photo couldn't be sent", isPresented: $isAsking, titleVisibility: .visible) {
                if problem == .full { Button("Try again") { photos.tryAgain(photo.id) } }
                Button("Remove photo", role: .destructive) { photos.remove(photo.id) }
            } message: {
                Text(CoverText.problem(problem))
            }
        } else if photos.sending == photo.id {
            Label("Sending the photo…", systemImage: "icloud.and.arrow.up").font(.footnote)
        } else {
            Label("Waiting to be sent", systemImage: "icloud.and.arrow.up").font(.footnote)
        }
    }
}

/// Someone chose another cover while this person's was still waiting: theirs stays until this is answered.
struct UnwantedPhotoCard: View {
    @Environment(PhotosModel.self) private var photos
    @Environment(RecipesModel.self) private var recipes
    let photo: WaitingPhoto

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PhotoView(id: photo.id, size: .small)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Someone changed the photo meanwhile").font(.headline).foregroundStyle(Color.ink)
                    Text("Yours was still waiting to be sent. Do you want to use it?").font(.subheadline).foregroundStyle(Color.ink)
                    if let place = photo.cover, let note = CoverText.replacing(at: place, in: recipes) {
                        Text(note).font(.footnote).foregroundStyle(Color.inkSecondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            FlowLayout {
                Button("Use mine") { photos.tryAgain(photo.id, replaces: photo.cover.flatMap(recipes.coverPhoto)) }
                Button("Leave it") { photos.remove(photo.id) }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 17))
            .font(.subheadline.weight(.semibold))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// "Take a photo of the dish", once it is cooked.
struct DishPhotoRow: View {
    @Environment(PhotosModel.self) private var photos
    @Environment(RecipesModel.self) private var recipes

    let recipe: Recipe
    let variant: RecipeVariant
    private struct Taking: Identifiable {
        let place: CoverPlace
        /// Before the camera opened.
        let seen: SeenCover
        var id: CoverPlace { place }
    }

    /// The one taken here, and where it shows.
    @State private var taken: (id: UUID, place: CoverPlace)?
    @State private var taking: Taking?
    @State private var isChoosing = false

    var body: some View {
        let target = CoverTarget(recipe, variant, photos), isTaken = taken != nil && taken?.id == target.shown
        Button { if target.isChoice, taken == nil { isChoosing = true } else { open(taken?.place ?? target.usual) } } label: {
            HStack(spacing: 12) {
                Group {
                    if let taken, isTaken {
                        PhotoView(id: taken.id, size: .small)
                    } else {
                        Image(systemName: "camera").foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.fill)
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if isTaken { Text("Photo added").foregroundStyle(Color.ink) } else { Text("Take a photo of the dish").foregroundStyle(Color.accentColor) }
                    Text(note(target)).font(.footnote).foregroundStyle(Color.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The same choice as in the sheet of the recipe.
        .confirmationDialog("Show it on", isPresented: $isChoosing, titleVisibility: .visible) {
            Button("All variants") { open(.recipe(recipe.id)) }
            Button("Only “\(variant.name)”") { open(target.variantPlace) }
        } message: {
            if CoverText.replacing(at: .recipe(recipe.id), in: recipes) != nil {
                Text("With “All variants”, the photo that is there now is deleted within a day, as nothing else shows it.")
            }
        }
        .fullScreenCover(item: $taking) { taking in
            PhotoTaking(source: .camera) { jpeg in
                if let problem = await photos.addCover(jpeg, at: taking.place, taking.seen) { return problem }
                taken = photos.waitingCover(at: taking.place).map { ($0.id, taking.place) }
                return nil
            }
        }
    }

    private func open(_ place: CoverPlace) { taking = Taking(place: place, seen: CoverTarget(recipe, variant, photos).seen(at: place)) }

    private func note(_ target: CoverTarget) -> String {
        if taken != nil { return String(localized: "Tap to take another one.") }
        if target.isChoice { return String(localized: "For all variants, or only for “\(variant.name)”.") }
        let ofVariant = if case .variant = target.usual { true } else { false }
        let place = switch (target.shown == nil, ofVariant) {
        case (true, _): String(localized: "It becomes the photo of this recipe.")
        case (false, false): String(localized: "It replaces the photo of this recipe.")
        case (false, true): String(localized: "It becomes the photo of “\(variant.name)”.")
        }
        return [place, CoverText.replacing(at: target.usual, in: recipes)].compactMap(\.self).joined(separator: " ")
    }
}

/// Says first how many photos would be lost.
struct SignOutButton: View {
    @Environment(AuthModel.self) private var auth
    @Environment(PhotosModel.self) private var photos
    var onSignOut: () -> Void = {}
    @State private var isAsking = false

    private var unsent: Int { photos.unsent(of: auth.user?.id) }

    var body: some View {
        Button("Sign out", role: .destructive) { if unsent > 0 { isAsking = true } else { signOut() } }
            .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Sign out", role: .destructive, action: signOut)
            } message: {
                Text("\(unsent) photos aren't sent yet. Signing out deletes them.")
            }
    }

    private func signOut() {
        auth.signOut()
        onSignOut()
    }
}
