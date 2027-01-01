import PhotosUI
import SwiftUI

enum PhotoSource: Identifiable {
    case camera, library
    var id: Self { self }
}

/// Black full screen from the camera or the library to a photo that fits
/// ([Placing](../../../../docs/design/recipes.md#photos)).
struct PhotoTaking: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let source: PhotoSource
    /// Gets the JPEG that is sent. Says why when it couldn't be kept; then the photo stays here.
    let onUse: (Data) async -> String?

    private enum Stage: Equatable {
        case starting, camera, library, loading
        case placing(CGImage)
        case noCamera
        case unreadable
    }

    /// Zoomed in, there is still enough for 2048 px.
    private nonisolated static let workingSide = 4096

    @State private var stage = Stage.starting
    @State private var isPicking = false
    @State private var picked: PhotosPickerItem?
    @State private var frame = PhotoFrame()
    @State private var isSaving = false
    @State private var problem: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch stage {
            case .starting, .library, .loading:
                ProgressView().tint(.white)
                closeBar
            case .camera:
                camera
            case .placing(let picture):
                placing(picture)
            case .noCamera:
                message("No access to the camera", "Allow it in Settings, or choose a photo from your library.") {
                    Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                }
                closeBar
            case .unreadable:
                message("Couldn't open this photo", "Choose another one.") {}
                closeBar
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .images)
        .task { if stage == .starting { await start(source) } }
        .onChange(of: picked) { _, item in if let item { load(item) } }
        .onChange(of: isPicking) { _, isPicking in
            guard !isPicking, stage == .library else { return }
            Task {
                // What was picked arrives a moment later than the picker goes.
                try? await Task.sleep(for: .milliseconds(400))
                if stage == .library { dismiss() }
            }
        }
    }

    private var camera: some View {
        #if DEBUG && targetEnvironment(simulator)
        PreviewCamera { taken($0) }
        #else
        PhotoCamera { taken($0) }.ignoresSafeArea()
        #endif
    }

    private func placing(_ picture: CGImage) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Move and zoom").font(.headline).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                HStack {
                    Button("Cancel") { dismiss() }.frame(minHeight: 44)
                    Spacer()
                }
            }
            // As in a navigation bar: both have to fit on one line.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(.horizontal, 20)
            PhotoPlacing(picture: picture, frame: frame).ignoresSafeArea(edges: .horizontal)
            VStack(spacing: 8) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.white)
                }
                Button { use(picture) } label: {
                    Group { if isSaving { ProgressView() } else { Text("Use photo") } }.font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .controlSize(.large)
                Button { Task { await start(source) } } label: { Text("Another photo").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .font(.headline)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .announces(problem)
        }
        .tint(.white)
        .disabled(isSaving)
        // The photo needs the room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func message<Action: View>(_ title: LocalizedStringKey, _ text: LocalizedStringKey, @ViewBuilder action: () -> Action) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "camera")
        } description: {
            Text(text)
        } actions: {
            action().buttonStyle(.borderedProminent).controlSize(.large)
            Button("Choose from library") { Task { await start(.library) } }.buttonStyle(.bordered).controlSize(.large)
        }
        .foregroundStyle(.white)
    }

    private var closeBar: some View {
        VStack {
            HStack {
                Button("Cancel") { dismiss() }.frame(minHeight: 44).tint(.white)
                Spacer()
            }
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private func start(_ source: PhotoSource) async {
        problem = nil
        switch source {
        case .camera:
            #if DEBUG && targetEnvironment(simulator)
            stage = .camera
            #else
            stage = await PhotoCamera.isAllowed() ? .camera : .noCamera
            #endif
        case .library:
            picked = nil
            // The one that is there stays when nothing else is picked.
            if case .placing = stage {} else { stage = .library }
            isPicking = true
        }
    }

    private func taken(_ photo: UIImage?) {
        guard let photo else { return dismiss() }
        stage = .loading
        Task {
            let picture = await Task.detached { PhotoJPEG.picture(from: photo, maxSide: Self.workingSide) }.value
            show(picture)
        }
    }

    private func load(_ item: PhotosPickerItem) {
        stage = .loading
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            guard picked == item else { return }
            show(await Task.detached { data.flatMap { PhotoJPEG.picture(from: $0, maxSide: Self.workingSide) } }.value)
        }
    }

    private func show(_ picture: CGImage?) { stage = picture.map(Stage.placing) ?? .unreadable }

    private func use(_ picture: CGImage) {
        let crop = frame.crop
        (isSaving, problem) = (true, nil)
        Task {
            let jpeg = await Task.detached { PhotoJPEG.data(picture, crop: crop) }.value
            guard let jpeg else {
                (isSaving, problem) = (false, String(localized: "Couldn't use this photo. Try another one."))
                return
            }
            problem = await onUse(jpeg)
            isSaving = false
            if problem == nil { dismiss() }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// The simulator has no camera, so it takes a made-up dish.
private struct PreviewCamera: View {
    let onPhoto: (UIImage?) -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(uiImage: SampleDish.picture(7)).resizable().scaledToFit()
            Spacer()
            HStack {
                Button("Cancel") { onPhoto(nil) }.frame(minHeight: 44)
                Spacer()
                Button { onPhoto(SampleDish.picture(7)) } label: { Circle().fill(.white).frame(width: 70, height: 70) }
                    .accessibilityLabel(Text(verbatim: "Shutter"))
                Spacer()
            }
            .padding(20)
        }
        .tint(.white)
    }
}
#endif
