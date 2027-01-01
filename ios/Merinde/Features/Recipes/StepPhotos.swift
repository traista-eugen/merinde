import SwiftUI

/// The photos of one version of a recipe ([Photos](../../../../docs/design/recipes.md#photos)).
struct RecipePhotos {
    let recipe: Recipe
    let variant: RecipeVariant
    let version: RecipeVersion
    /// One in the history only shows them.
    let isCurrent: Bool

    init(_ recipe: Recipe, _ variant: RecipeVariant) {
        (self.recipe, self.variant, version, isCurrent) = (recipe, variant, variant.current, true)
    }

    init(_ recipe: Recipe, _ variant: RecipeVariant, inHistory version: RecipeVersion) {
        (self.recipe, self.variant, self.version, isCurrent) = (recipe, variant, version, false)
    }

    /// A photo to show, on the server or still waiting.
    struct Item: Identifiable, Equatable {
        let id: UUID
        var caption: String?
        var createdBy: UUID?
        var createdAt: Date?
        var waiting: WaitingPhoto?
    }

    /// Without those that were given up here, when the server had them already.
    @MainActor
    private func shown(_ photos: PhotosModel) -> [StepPhoto] { version.photos.filter { !photos.deleted.contains($0.id) } }

    /// Nil for Other photos.
    @MainActor
    func items(on step: Int?, _ photos: PhotosModel) -> [Item] {
        let placed = shown(photos).filter { $0.step == step }.map { Item(id: $0.id, caption: $0.caption, createdBy: $0.createdBy, createdAt: $0.createdAt) }
        guard isCurrent else { return placed }
        return placed + photos.waiting(for: variant).filter { $0.step?.step(in: version) == step }.map { Item(id: $0.id, caption: $0.caption, waiting: $0) }
    }

    @MainActor
    func hasRoom(on step: Int, _ photos: PhotosModel) -> Bool {
        items(on: step, photos).count < StepPhoto.maxPerStep
            && shown(photos).count + photos.waiting(for: variant).count < StepPhoto.maxPerVariant
    }

    /// "Step 2 · Roast"
    func title(_ step: Int?) -> String {
        guard let step else { return String(localized: "Other photos") }
        let name = version.times.flatMap { $0.steps.indices.contains(step - 1) ? $0.steps[step - 1].name : nil }
        return [String(localized: "Step \(step)"), name].compactMap(\.self).joined(separator: " · ")
    }

    /// "Photo 1 of 2, step 2, Roast, this brown"
    func spoken(_ item: Item, _ number: Int, of count: Int, on step: Int?) -> String {
        let state: String? = switch item.waiting?.problem {
        case nil: item.waiting == nil ? nil : String(localized: "Waiting to be sent")
        case .some: String(localized: "Couldn't be sent")
        }
        return [String(localized: "Photo \(number) of \(count)"), title(step), item.caption, state].compactMap(\.self).joined(separator: ", ")
    }
}

/// Small tiles under a step, then one with a camera.
struct StepPhotoTiles: View {
    @Environment(PhotosModel.self) private var photos

    let all: RecipePhotos
    /// Nil for Other photos, which takes no new ones.
    let step: Int?

    @State private var chosen = ChosenPhoto()

    var body: some View {
        let items = all.items(on: step, photos), camera = step.flatMap { all.isCurrent && all.hasRoom(on: $0, photos) ? $0 : nil }
        if !items.isEmpty || camera != nil {
            VStack(alignment: .leading, spacing: 6) {
                FlowLayout {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        StepPhotoTile(all: all, step: step, item: item, number: index + 1, count: items.count, chosen: $chosen)
                    }
                    if let camera {
                        AddStepPhoto(place: StepPlace(camera, of: all.variant, in: all.recipe.id)) { CameraTile(isLarge: !items.isEmpty) }
                    }
                }
                WaitingLine(items: items)
            }
            .modifier(ShowsChosenPhoto(all: all, step: step, chosen: $chosen))
        }
    }
}

/// The photo that was tapped: to see it, or to decide about one that couldn't be sent.
struct ChosenPhoto {
    fileprivate struct Opened: Identifiable { let id: UUID }
    fileprivate var opened: Opened?
    fileprivate var asked: WaitingPhoto?

    mutating func choose(_ item: RecipePhotos.Item) {
        if item.waiting?.problem == nil { opened = Opened(id: item.id) } else { asked = item.waiting }
    }
}

/// On what holds a step's photos, which stays when one of them goes.
struct ShowsChosenPhoto: ViewModifier {
    @Environment(PhotosModel.self) private var photos

    let all: RecipePhotos
    let step: Int?
    @Binding var chosen: ChosenPhoto

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $chosen.opened) { StepPhotoViewer(all: all, step: step, start: $0.id).modifier(CoversCooking()) }
            .confirmationDialog(
                "The photo couldn't be sent", isPresented: Binding { chosen.asked != nil } set: { if !$0 { chosen.asked = nil } },
                titleVisibility: .visible, presenting: chosen.asked
            ) { photo in
                if photo.problem == .full { Button("Try again") { photos.tryAgain(photo.id) } }
                Button("Remove photo", role: .destructive) { photos.remove(photo.id) }
            } message: { photo in
                if let problem = photo.problem { Text(CoverText.problem(problem)) }
            }
    }
}

struct StepPhotoTile: View {
    let all: RecipePhotos
    let step: Int?
    let item: RecipePhotos.Item
    let number: Int
    let count: Int
    /// Nil takes the room there is.
    var size: CGSize? = CGSize(width: 64, height: 64)
    var corner: CGFloat = 10
    @Binding var chosen: ChosenPhoto

    var body: some View {
        Button { chosen.choose(item) } label: {
            PhotoView(id: item.id, size: .small)
                .frame(width: size?.width, height: size?.height)
                .background(Color.fill)
                .overlay(alignment: .bottomTrailing) { WaitingBadge(item: item) }
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                // The picture is wider than its tile.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: all.spoken(item, number, of: count, on: step)))
    }
}

/// On a photo that isn't on the server yet.
struct WaitingBadge: View {
    let item: RecipePhotos.Item

    var body: some View {
        if let waiting = item.waiting {
            Image(systemName: waiting.problem == nil ? "icloud.and.arrow.up" : "exclamationmark.icloud")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(waiting.problem == nil ? Color.white : .paper)
                .padding(4)
                .background(waiting.problem == nil ? Color.black.opacity(0.55) : Color.beet, in: Circle())
                .padding(3)
        }
    }
}

struct WaitingLine: View {
    @Environment(PhotosModel.self) private var photos
    let items: [RecipePhotos.Item]

    var body: some View {
        let waiting = items.count { $0.waiting != nil && $0.waiting?.problem == nil && $0.id != photos.sending }
        if waiting > 0 {
            Label("\(waiting) photos are waiting for internet", systemImage: "icloud.and.arrow.up")
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
        }
    }
}

/// A photo that is being taken for a step: for the one that was on the screen then, whatever the recipe says by now.
struct StepTaking: Identifiable {
    let source: PhotoSource
    let place: StepPlace
    let id = UUID()
}

extension EnvironmentValues {
    /// Opens the camera or the library. `takesStepPhotos` has to be around it.
    @Entry var takeStepPhoto: (StepTaking) -> Void = { _ in }
}

extension View {
    /// On the whole screen: the step's own button may go while the camera is open, and the photo with it.
    func takesStepPhotos() -> some View { modifier(TakesStepPhotos()) }
}

private struct TakesStepPhotos: ViewModifier {
    @Environment(PhotosModel.self) private var photos
    @State private var taking: StepTaking?

    func body(content: Content) -> some View {
        content
            .environment(\.takeStepPhoto) { taking = $0 }
            .fullScreenCover(item: $taking) { taking in
                PhotoTaking(source: taking.source, isPlaced: false) { await photos.addStepPhoto($0, to: taking.place) }.modifier(CoversCooking())
            }
    }
}

/// The camera for one step.
struct AddStepPhoto<Icon: View>: View {
    @Environment(\.takeStepPhoto) private var take

    let place: StepPlace
    @ViewBuilder let icon: Icon

    var body: some View {
        Menu {
            Button("Take a photo", systemImage: "camera") { take(StepTaking(source: .camera, place: place)) }
            Button("Choose from library", systemImage: "photo.on.rectangle") { take(StepTaking(source: .library, place: place)) }
        } label: {
            icon
        }
        .accessibilityLabel("Add a photo to step \(place.step ?? 0)")
    }
}

/// At the end of a step's tiles: a small one while the step has no photos.
private struct CameraTile: View {
    let isLarge: Bool

    var body: some View {
        Image(systemName: "camera")
            .font(isLarge ? .title3 : .subheadline)
            .foregroundStyle(Color.accentColor)
            .frame(width: isLarge ? 64 : 44, height: isLarge ? 64 : 32)
            .background(Color.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

extension PhotosModel {
    /// Nil when that worked, else what to say.
    func addStepPhoto(_ jpeg: Data, to place: StepPlace) async -> String? {
        do {
            try await add(jpeg, to: place)
            return nil
        } catch {
            return String(localized: "Couldn't keep the photo. Your iPhone may be full.")
        }
    }
}

/// Under the steps: those whose step is gone.
struct OtherPhotos: View {
    @Environment(PhotosModel.self) private var photos
    let all: RecipePhotos

    var body: some View {
        if !all.items(on: nil, photos).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Other photos").font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                if all.isCurrent {
                    Text("They stay here until you move them to a step or delete them.").font(.footnote).foregroundStyle(Color.inkSecondary)
                }
                StepPhotoTiles(all: all, step: nil)
            }
        }
    }
}

/// On top after a change that left out steps with photos.
struct LostStepsCard: View {
    @Environment(RecipesModel.self) private var recipes
    let recipe: Recipe
    let variant: RecipeVariant

    var body: some View {
        let count = recipes.photosWithoutStep(in: variant, of: recipe.id)
        if count > 0 {
            Label("\(count) photos lost their step. They're below the steps.", systemImage: "photo.on.rectangle")
                .font(.subheadline)
                .foregroundStyle(Color.ink)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
