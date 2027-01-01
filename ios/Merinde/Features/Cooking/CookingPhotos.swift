import SwiftUI

/// The photos of the step that is being cooked ([Cooking mode](../../../../docs/design/cooking.md#cooking-mode-full-screen)).
/// Cooking goes on with the version it began with, and the recipe may be a newer one by now: then the step is the one that says
/// the same.
struct CookingPhotos {
    let all: RecipePhotos
    let place: StepPlace
    /// Its number in the recipe as it is now, from 1.
    let step: Int

    /// Nil when the recipe, its variant or this step isn't there any more: then a photo would end up where nobody looks for it.
    @MainActor
    init?(_ cooking: Cooking, step: Int, _ recipes: RecipesModel) {
        guard cooking.content.steps.indices.contains(step), let recipe = recipes.recipe(ofVariant: cooking.variant),
            let variant = recipe.variants.first(where: { $0.id == cooking.variant })
        else { return nil }
        place = StepPlace(step, of: cooking)
        guard let now = place.step(in: variant.current) else { return nil }
        (all, self.step) = (RecipePhotos(recipe, variant), now)
    }

    @MainActor
    func items(_ photos: PhotosModel) -> [RecipePhotos.Item] { all.items(on: step, photos) }

    /// Nil when the step is full.
    @MainActor
    func free(_ photos: PhotosModel) -> StepPlace? { all.hasRoom(on: step, photos) ? place : nil }
}

/// The first one large, to compare with what is in the pan, and the others beside it.
struct CookingPhotoRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chosen = ChosenPhoto()

    let photos: CookingPhotos
    let items: [RecipePhotos.Item]

    private static let height: CGFloat = 190

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                large(items[0])
                if items.count > 1 {
                    VStack(spacing: 10) { ForEach(1..<min(items.count, 3), id: \.self) { tile($0, size: nil, corner: 14) } }.frame(width: 74)
                }
            }
            .frame(height: Self.height)
            if typeSize.isAccessibilitySize, let caption = items[0].caption {
                // It wouldn't fit on the photo. VoiceOver reads it with that.
                Text(verbatim: caption).font(.headline).foregroundStyle(Color.ink).accessibilityHidden(true)
            }
            if items.count > 3 {
                FlowLayout { ForEach(3..<items.count, id: \.self) { tile($0, size: CGSize(width: 64, height: 64), corner: 10) } }
            }
            WaitingLine(items: items)
        }
        .modifier(ShowsChosenPhoto(all: photos.all, step: photos.step, chosen: $chosen))
    }

    private func tile(_ index: Int, size: CGSize?, corner: CGFloat) -> some View {
        StepPhotoTile(
            all: photos.all, step: photos.step, item: items[index], number: index + 1, count: items.count, size: size, corner: corner, chosen: $chosen)
    }

    private func large(_ item: RecipePhotos.Item) -> some View {
        Button { chosen.choose(item) } label: {
            PhotoView(id: item.id, size: .full)
                .background(Color.fill)
                .overlay(alignment: .bottom) {
                    if !typeSize.isAccessibilitySize, let caption = item.caption {
                        Text(verbatim: caption)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 12)
                            .padding(.trailing, item.waiting == nil ? 12 : 34)
                            .padding(.top, 22)
                            .padding(.bottom, 10)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    }
                }
                .overlay(alignment: .bottomTrailing) { WaitingBadge(item: item).padding(4) }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                // The picture is higher than its place.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: photos.all.spoken(item, 1, of: items.count, on: photos.step)))
    }
}

/// Instead of the ring, which would push the photos off the screen.
struct TimerCard<Buttons: View>: View {
    let name: String
    let timer: Cooking.Timer
    let now: Date
    @ViewBuilder let buttons: Buttons

    var body: some View {
        let seconds = timer.secondsLeft(at: now), until = CookingText.time(timer.endsAt, from: now)
        let left = VStack(alignment: .leading, spacing: 2) {
            (Text(verbatim: "\(name) · ") + Text("until \(until)")).font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSecondary)
            Text(verbatim: CookingText.left(seconds)).font(.largeTitle.bold()).foregroundStyle(Color.ink).lineLimit(1)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(CookingText.spokenLeft(name, seconds)), until \(until)"))
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                left.fixedSize()
                Spacer(minLength: 4)
                buttons
            }
            VStack(alignment: .leading, spacing: 12) {
                left
                HStack(spacing: 8) { buttons }
            }
        }
        .modifier(CookingCard())
    }
}

/// On the camera and a photo on the whole screen: a timer that ends under them comes over them.
struct CoversCooking: ViewModifier {
    @Environment(CookingModel.self) private var kitchen

    func body(content: Content) -> some View {
        content.onAppear { kitchen.covered(true) }.onDisappear { kitchen.covered(false) }
    }
}
