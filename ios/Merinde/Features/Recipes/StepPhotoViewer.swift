import SwiftUI

/// Which photo shows, and what is being asked. A question stays about the photo it was asked for: someone else may delete
/// or move that one meanwhile, and then another one shows.
struct PhotoViewing {
    struct Question {
        enum Kind {
            case caption, delete
            /// The recipe as it was then: its steps don't move under the finger, and the server refuses when it is another.
            case move(RecipePhotos)
            case cover(CoverTarget)
        }
        let kind: Kind
        let photo: UUID
    }

    var shown: UUID
    private(set) var question: Question?

    mutating func ask(_ kind: Question.Kind) { question = Question(kind: kind, photo: shown) }
    mutating func close() { question = nil }

    /// False when there is nothing to show any more.
    mutating func changed(from before: [UUID], to now: [UUID]) -> Bool {
        if let photo = question?.photo, !now.contains(photo) { question = nil }
        guard !now.contains(shown) else { return true }
        guard !now.isEmpty else { return false }
        // The one that took its place.
        shown = now[min(before.firstIndex(of: shown) ?? 0, now.count - 1)]
        return true
    }
}

/// The photos of one step on the whole screen: swipe, zoom, and what can be done with them.
struct StepPhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PhotosModel.self) private var photos
    @Environment(RecipesModel.self) private var recipes
    @Environment(Connectivity.self) private var connectivity
    @Environment(HouseholdModel.self) private var household

    private let opened: RecipePhotos
    private let step: Int?
    @State private var viewing: PhotoViewing
    @State private var isWorking = false
    @State private var problem: String?

    init(all: RecipePhotos, step: Int?, start: UUID) {
        (opened, self.step) = (all, step)
        _viewing = State(initialValue: PhotoViewing(shown: start))
    }

    /// As it is now, unless it is an older version.
    private var all: RecipePhotos {
        guard opened.isCurrent, let recipe = recipes.recipe(opened.recipe.id), let variant = recipe.variants.first(where: { $0.id == opened.variant.id })
        else { return opened }
        return RecipePhotos(recipe, variant)
    }

    var body: some View {
        let all = all, items = all.items(on: step, photos), index = items.firstIndex { $0.id == viewing.shown }
        VStack(spacing: 0) {
            bar(all, items, index)
            TabView(selection: $viewing.shown) {
                ForEach(Array(items.enumerated()), id: \.element.id) { place, item in
                    ZoomedPhoto(id: item.id, isNear: abs(place - (index ?? place)) <= 1, label: [String(localized: "Photo \(place + 1) of \(items.count)"), item.caption].compactMap(\.self).joined(separator: ", "))
                        .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            if let index { below(all, items[index]) }
        }
        .background(Color.black.ignoresSafeArea())
        // Its questions and sheets too.
        .preferredColorScheme(.dark)
        .tint(.white)
        // The photo needs the room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onChange(of: items.map(\.id)) { before, now in
            if !viewing.changed(from: before, to: now) { dismiss() }
        }
        .alert("That didn't work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }, presenting: problem) { _ in
            Button("OK") {}
        } message: { Text($0) }
        .sheet(item: sheet) { sheet in
            switch sheet.question.kind {
            case .caption:
                CaptionSheet(caption: items.first { $0.id == sheet.id }?.caption) { change(sheet.id, .caption($0), in: all.variant) }
            case .move(let all):
                MovePhotoSheet(all: all, from: step) { change(sheet.id, .move(to: $0), in: all.variant) }
            case .delete, .cover: EmptyView()
            }
        }
    }

    private struct Sheet: Identifiable {
        let question: PhotoViewing.Question
        var id: UUID { question.photo }
    }

    private var sheet: Binding<Sheet?> {
        Binding {
            switch viewing.question?.kind {
            case .caption, .move: viewing.question.map(Sheet.init)
            case .delete, .cover, nil: nil
            }
        } set: { if $0 == nil { viewing.close() } }
    }

    private var deleting: UUID? { if case .delete = viewing.question?.kind { viewing.question?.photo } else { nil } }
    private var covering: CoverChoice.Question? {
        if let question = viewing.question, case .cover(let target) = question.kind { CoverChoice.Question(photo: question.photo, target: target) } else { nil }
    }

    private func bar(_ all: RecipePhotos, _ items: [RecipePhotos.Item], _ index: Int?) -> some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Close")
            VStack(spacing: 2) {
                Text(all.title(step)).font(.headline).lineLimit(1)
                if let index { Text(verbatim: detail(items[index], index, items.count)).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Group { if isWorking { ProgressView() } else { Color.clear } }.frame(width: 44, height: 44)
        }
        .foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, 12)
    }

    /// "1 of 2 · Ana, 30 Oct"
    private func detail(_ item: RecipePhotos.Item, _ index: Int, _ count: Int) -> String {
        let who = household.household?.members.first { $0.userID == item.createdBy }?.displayName
        let when = item.createdAt?.formatted(.dateTime.day().month(.abbreviated))
        let origin = item.waiting == nil ? [who, when].compactMap(\.self).joined(separator: ", ") : String(localized: "Waiting to be sent")
        return [String(localized: "\(index + 1) of \(count)"), origin].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func below(_ all: RecipePhotos, _ item: RecipePhotos.Item) -> some View {
        VStack(spacing: 12) {
            // Its line is there without one too, so that the photos stay in place when swiping. VoiceOver reads it with the photo.
            Text(item.caption ?? " ")
                .font(.body)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .accessibilityHidden(true)
            if all.isCurrent {
                if !connectivity.isOnline, item.waiting == nil { Text("Needs internet").font(.footnote).foregroundStyle(.white.opacity(0.75)) }
                actions(all, item).disabled(isWorking || (!connectivity.isOnline && item.waiting == nil))
            }
        }
        .padding(.vertical, 12)
    }

    private func actions(_ all: RecipePhotos, _ item: RecipePhotos.Item) -> some View {
        let isCover = photos.cover(of: all.recipe, all.variant) == item.id
        return HStack(alignment: .top, spacing: 0) {
            action("Caption", "text.bubble") { viewing.ask(.caption) }
            // Both need it on the server.
            if item.waiting == nil {
                action("Move", "arrow.up.arrow.down") { viewing.ask(.move(all)) }
                action(isCover ? "Is the cover" : "Cover", isCover ? "checkmark.circle" : "photo") { viewing.ask(.cover(CoverTarget(all.recipe, all.variant, photos))) }
                    .disabled(isCover)
                    .modifier(CoverChoice(question: covering, onClose: { viewing.close() }, onChoose: makeCover))
            }
            action("Delete", "trash") { viewing.ask(.delete) }
                .confirmationDialog(
                    "Delete the photo?", isPresented: Binding { deleting != nil } set: { if !$0 { viewing.close() } }, titleVisibility: .visible, presenting: deleting
                ) { photo in
                    if !StepPhotoText.elsewhere(photo, all, recipes).isEmpty {
                        Button("Only from this variant") { change(photo, .takeOff, in: all.variant) }
                        Button("Delete everywhere", role: .destructive) { change(photo, .delete, in: all.variant) }
                    } else {
                        Button("Delete", role: .destructive) { change(photo, .delete, in: all.variant) }
                    }
                } message: { photo in
                    let isWaiting = all.items(on: step, photos).first { $0.id == photo }?.waiting != nil
                    Text(isWaiting ? String(localized: "It hasn't been sent yet, so it is gone for good.") : StepPhotoText.deleting(photo, all, recipes))
                }
        }
        .padding(.horizontal, 12)
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3).frame(height: 26)
                Text(title).font(.caption).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .top)
            .contentShape(Rectangle())
        }
    }

    private func change(_ id: UUID, _ change: PhotosModel.StepChange, in variant: RecipeVariant) {
        run { await photos.change(id, change, in: variant) }
    }

    private func makeCover(_ id: UUID, _ place: CoverPlace, _ seen: SeenCover) {
        run { await photos.setCover(id, at: place, seen: seen) }
    }

    private func run(_ work: @escaping () async -> PhotosModel.Removal) {
        isWorking = true
        Task {
            switch await work() {
            case .done: break
            case .changed: problem = String(localized: "Someone changed this recipe meanwhile. Look at it, then try again.")
            case .failed: problem = String(localized: "Check your connection and try again.")
            }
            isWorking = false
        }
    }
}

@MainActor
enum StepPhotoText {
    /// What else shows this photo, in words: other variants, and the recipe's cover.
    static func elsewhere(_ photo: UUID, _ all: RecipePhotos, _ recipes: RecipesModel) -> [String] {
        let uses = recipes.uses(of: photo)
        let variants = all.recipe.variants.filter { variant in
            variant.id != all.variant.id && (uses.contains(.steps(variant.id)) || uses.contains(.cover(.variant(variant.id, of: all.recipe.id))))
        }
        return variants.map(\.name) + (uses.contains(.cover(.recipe(all.recipe.id))) ? [String(localized: "the recipe's cover")] : [])
    }

    static func deleting(_ photo: UUID, _ all: RecipePhotos, _ recipes: RecipesModel) -> String {
        let elsewhere = elsewhere(photo, all, recipes)
        var parts: [String] = []
        if recipes.uses(of: photo).contains(.cover(.variant(all.variant.id, of: all.recipe.id))) { parts.append(String(localized: "It's this variant's cover too.")) }
        if !elsewhere.isEmpty { parts.append(String(localized: "It's also in: \(elsewhere.formatted(.list(type: .and))).")) }
        parts.append(String(localized: "Once deleted, it's gone for the whole household and can't be brought back."))
        return parts.joined(separator: " ")
    }
}

/// Asks which cover it becomes, and says what happens to the one that is there.
struct CoverChoice: ViewModifier {
    @Environment(RecipesModel.self) private var recipes

    struct Question {
        let photo: UUID
        /// As it was when the question came up.
        let target: CoverTarget
    }
    let question: Question?
    let onClose: () -> Void
    let onChoose: (UUID, CoverPlace, SeenCover) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Use it as the cover?", isPresented: Binding { question != nil } set: { if !$0 { onClose() } }, titleVisibility: .visible, presenting: question
        ) { question in
            let target = question.target
            if target.isChoice {
                Button("For all variants") { choose(.recipe(target.recipe.id), question) }
                Button("Only for “\(target.variant.name)”") { choose(target.variantPlace, question) }
            } else {
                Button("Use as cover") { choose(target.usual, question) }
            }
        } message: { question in
            if let note = CoverText.replacing(question.target, in: recipes) { Text(note) }
        }
    }

    private func choose(_ place: CoverPlace, _ question: Question) { onChoose(question.photo, place, question.target.seen(at: place)) }
}

/// One line about a photo.
private struct CaptionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isFocused: Bool
    let onSave: (String?) -> Void

    init(caption: String?, onSave: @escaping (String?) -> Void) {
        _text = State(initialValue: caption ?? "")
        self.onSave = onSave
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Unicode scalars, as the server counts them.
    private var left: Int { StepPhoto.maxCaptionLength - trimmed.unicodeScalars.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("This brown, not darker", text: $text).focused($isFocused).submitLabel(.done).onSubmit(save).accessibilityLabel("Caption")
                } footer: {
                    if left < 0 { Text("\(-left) characters too many").foregroundStyle(Color.beet) } else { Text("Leave it empty to remove it.") }
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Caption")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(left < 0) }
            }
        }
        .tint(Color.accentColor)
        .presentationDetents([.height(260), .large])
        .onAppear { isFocused = true }
    }

    private func save() {
        guard left >= 0 else { return }
        onSave(trimmed.isEmpty ? nil : trimmed)
        dismiss()
    }
}

/// The recipe's steps, to pick the one a photo belongs to.
private struct MovePhotoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let all: RecipePhotos
    let from: Int?
    let onMove: (Int?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(all.version.content.steps.enumerated()), id: \.offset) { index, text in
                        row(index + 1, all.title(index + 1), text, isFull: all.version.photos.count { $0.step == index + 1 } >= StepPhoto.maxPerStep)
                    }
                }
                Section { row(nil, String(localized: "Other photos"), nil, isFull: false) }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Move to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Color.accentColor)
        .presentationDetents([.medium, .large])
    }

    private func row(_ step: Int?, _ title: String, _ text: String?, isFull: Bool) -> some View {
        Button {
            onMove(step)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let text { Text(text).font(.subheadline).foregroundStyle(Color.inkSecondary).lineLimit(2) }
                    if isFull, step != from { Text("Full: 5 photos").font(.footnote).foregroundStyle(Color.inkSecondary) }
                }
                Spacer(minLength: 8)
                if step == from { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(isFull ? Color.inkSecondary : Color.ink)
        .disabled(isFull || step == from)
        .accessibilityAddTraits(step == from ? .isSelected : [])
        .listRowBackground(Color.card)
    }
}

/// A photo that fits the screen, to zoom into.
private struct ZoomedPhoto: View {
    @Environment(PhotosModel.self) private var photos
    @Environment(Connectivity.self) private var connectivity
    let id: UUID
    /// Shown, or next to the one that is. The others let go of their picture, which takes some 16 MB.
    let isNear: Bool
    let label: String
    @State private var image: UIImage?
    @State private var isMissing = false

    private struct Wanted: Equatable {
        let isNear: Bool
        let isOnline: Bool
    }

    var body: some View {
        ZStack {
            if let image {
                ZoomArea(image: image, label: label).ignoresSafeArea(edges: .horizontal)
            } else if isMissing {
                Label(connectivity.isOnline ? "Couldn't load the photo" : "Needs internet", systemImage: "photo").foregroundStyle(.white.opacity(0.75))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Wanted(isNear: isNear, isOnline: connectivity.isOnline)) {
            guard isNear else { return image = nil }
            if image == nil { image = await photos.seen(id, .small) }
            let first = await photos.picture(id, .full)
            guard !Task.isCancelled else { return }
            if let first { image = first }
            isMissing = image == nil
            guard first == nil, connectivity.isOnline else { return }
            try? await Task.sleep(for: .seconds(3))
            if let full = await photos.picture(id, .full, waits: [.seconds(15), .seconds(60)]), !Task.isCancelled { (image, isMissing) = (full, false) }
        }
    }
}

private struct ZoomArea: UIViewRepresentable {
    let image: UIImage
    let label: String

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.show(image)
        view.accessibilityLabel = label
    }
}

/// Pinch or double-tap to zoom. Not zoomed in, a swipe is for the next photo.
private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var fitted = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        isAccessibilityElement = true
        accessibilityTraits = .image
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        // The large one comes in the place of the small one, zoomed in or not.
        if picture.image == nil { fitted = .zero }
        picture.image = image
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard fitted != bounds.size, bounds.width > 0, bounds.height > 0 else { return }
        fitted = bounds.size
        zoomScale = 1
        picture.frame = bounds.size.rect
        contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard zoomScale <= 1 else { return setZoomScale(1, animated: true) }
        let center = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

private extension CGSize {
    var rect: CGRect { CGRect(origin: .zero, size: self) }
}
