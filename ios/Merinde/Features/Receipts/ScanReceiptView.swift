import AVFoundation
import PhotosUI
import SwiftUI
import VisionKit

/// Takes or chooses the photos of a receipt, and shows how reading them goes.
struct ScanReceiptView: View {
    @Environment(ReceiptsModel.self) private var receipts
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.openURL) private var openURL

    @State private var showsCamera = false
    /// Once per sheet, so that closing the camera doesn't open it again.
    @State private var didOpenCamera = false
    @State private var isCameraRefused = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var isPreparing = false
    @State private var photoError: String?

    private var phase: ReceiptScan.Phase { receipts.scan?.phase ?? .choosing }
    private var photos: [Data] { receipts.scan?.photos ?? [] }
    private var hasCamera: Bool { VNDocumentCameraViewController.isSupported }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("Receipt")
            .fullScreenCover(isPresented: $showsCamera) {
                DocumentCamera { pages in
                    showsCamera = false
                    guard let pages else { return photoError = String(localized: "The camera stopped. Try again.") }
                    if !pages.isEmpty { prepare { pages } reads: { true } }
                }
                .ignoresSafeArea()
            }
            .onChange(of: picked) {
                guard !picked.isEmpty else { return }
                let items = picked
                picked = []
                prepare {
                    var pictures: [UIImage] = []
                    for item in items {
                        // One missing would be lines missing, so then none.
                        guard let data = try? await item.loadTransferable(type: Data.self), let picture = ReceiptPhoto.picture(from: data)
                        else { return [] }
                        pictures.append(picture)
                    }
                    return pictures
                    // The person sees first whether they are in the right order.
                } reads: { items.count == 1 }
            }
            .task {
                guard !didOpenCamera, phase == .choosing, photos.isEmpty else { return }
                didOpenCamera = true
                if hasCamera { await openCamera() }
            }
            .announces(news)
    }

    private var news: String? {
        switch phase {
        case .failed: String(localized: "Couldn't read this receipt")
        case .notReceipt: String(localized: "This doesn't look like a receipt")
        case .choosing, .reading: nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .choosing where photos.isEmpty: start
        case .choosing: chosen
        case .reading: reading
        case .failed(let failure):
            ContentUnavailableView {
                Label("Couldn't read this receipt", systemImage: "exclamationmark.circle")
            } description: {
                Text(failure.receiptExplanation)
                Text("Nothing is saved, and the photos are still here.")
            } actions: {
                Button("Try again") { receipts.read() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!connectivity.isOnline || isPreparing)
                if !connectivity.isOnline { needsInternet }
                again
            }
        case .notReceipt:
            ContentUnavailableView {
                Label("This doesn't look like a receipt", systemImage: "doc.questionmark")
            } description: {
                Text("Take it flat and in good light, with the shop's name and the total in the picture.")
            } actions: {
                again
            }
        }
    }

    /// The photos stay until there are new ones, so that closing the camera loses nothing.
    private var again: some View {
        VStack(spacing: 8) {
            if hasCamera { Button { Task { await openCamera() } } label: { Text("Take new photos").frame(maxWidth: .infinity) } }
            library
            preparing
        }
        .buttonStyle(.bordered)
        .disabled(isPreparing)
    }

    @ViewBuilder
    private var preparing: some View {
        problem
        if isPreparing { ProgressView("Preparing the photos…").padding(.top, 8) }
    }

    private var needsInternet: some View {
        Text("Needs internet").font(.footnote).foregroundStyle(Color.inkSecondary)
    }

    // MARK: Before reading

    private var start: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "doc.text.viewfinder").font(.system(size: 52)).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text("Scan the receipt")
                    .font(.title2.bold())
                    .fontDesign(.serif)
                    .accessibilityAddTraits(.isHeader)
                Text("Take a long receipt in 2 to 4 photos, from top to bottom. Let them overlap a little, so no line is missing.")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                    .multilineTextAlignment(.center)
                preparing
            }
            .padding(24)
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if hasCamera {
                    Button { Task { await openCamera() } } label: { Text("Open the camera").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                    library.buttonStyle(.bordered)
                } else {
                    library.buttonStyle(.borderedProminent)
                }
            }
            .disabled(isPreparing)
            .modifier(PinnedActions())
        }
    }

    @ViewBuilder
    private var problem: some View {
        if isCameraRefused {
            VStack(spacing: 8) {
                Label("Merinde can't use the camera.", systemImage: "camera").foregroundStyle(Color.saffron)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            .font(.subheadline)
        }
        if let photoError {
            Label(photoError, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Color.beet)
        }
    }

    private var library: some View {
        PhotosPicker(selection: $picked, maxSelectionCount: ReceiptPhoto.most, selectionBehavior: .ordered, matching: .images) {
            Text("Choose photos").frame(maxWidth: .infinity)
        }
    }

    private var chosen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("From top to bottom?").font(.title2.bold()).fontDesign(.serif).accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: 12) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { index, photo in tile(photo, index) }
                }
                if photos.count > ReceiptPhoto.most {
                    Label("A receipt can have at most 4 photos. Remove some, or take it again from a little farther away.", systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(Color.beet)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button { receipts.read() } label: { Text("Read receipt").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!receipts.canRead || !connectivity.isOnline || isPreparing)
                if !connectivity.isOnline { needsInternet }
                again
            }
            .modifier(PinnedActions())
        }
    }

    private func tile(_ photo: Data, _ index: Int) -> some View {
        ReceiptThumbnail(photo: photo, size: CGSize(width: 96, height: 140))
            .overlay(alignment: .topTrailing) {
                Button {
                    var left = photos
                    left.remove(at: index)
                    receipts.setPhotos(left)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Remove photo \(index + 1)")
            }
            .overlay(alignment: .bottomLeading) {
                Text(verbatim: "\(index + 1)").font(.footnote.bold()).foregroundStyle(.white).padding(6)
                    .background(.black.opacity(0.6), in: Circle()).padding(6).accessibilityHidden(true)
            }
    }

    // MARK: Reading

    private var reading: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    if let first = photos.first { ReceiptThumbnail(photo: first, size: CGSize(width: 62, height: 92)) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: "Kaufland").font(.title3)
                        Text(verbatim: "Calea Moșilor · 18:42").font(.footnote)
                        Text(verbatim: "187,40 RON").font(.title2)
                    }
                    .redacted(reason: .placeholder)
                }
                .accessibilityHidden(true)
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(0..<6, id: \.self) { _ in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "TELEMEA 400G").font(.caption)
                            Text(verbatim: "Telemea · 400 g").font(.headline)
                        }
                        Spacer()
                        Text(verbatim: "18,90")
                    }
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
                    .listRowBackground(Color.card)
                }
            } header: {
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text("Reading the receipt…")
                }
                .textCase(nil)
            } footer: {
                Text("This can take a minute. You can close this and go on; Merinde tells you when it's ready.")
            }
        }
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Stop") { receipts.stopReading() } }
        }
    }

    // MARK: Photos

    private func openCamera() async {
        photoError = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: isCameraRefused = false
        case .notDetermined: isCameraRefused = !(await AVCaptureDevice.requestAccess(for: .video))
        default: isCameraRefused = true
        }
        showsCamera = !isCameraRefused
    }

    /// Makes the photos small enough, and reads them at once when `reads` says so.
    private func prepare(_ pictures: @escaping () async -> [UIImage], reads: @escaping () -> Bool) {
        guard !isPreparing else { return }
        isPreparing = true
        photoError = nil
        Task {
            let pictures = await pictures()
            let jpegs = await Task.detached { ReceiptPhoto.jpegs(of: pictures) }.value
            isPreparing = false
            if jpegs.isEmpty || jpegs.count < pictures.count {
                photoError = String(localized: "Couldn't open that photo. Try another one.")
            } else {
                receipts.setPhotos(jpegs)
                if reads(), receipts.canRead, connectivity.isOnline { receipts.read() }
            }
        }
    }
}

/// Buttons pinned under a page.
struct PinnedActions: ViewModifier {
    func body(content: Content) -> some View {
        content
            .controlSize(.large)
            .padding(16)
            .background(Color.paper)
            // Pinned, so at the largest sizes it would hide what it is about.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

private struct ReceiptThumbnail: View {
    let photo: Data
    let size: CGSize

    var body: some View {
        Group {
            if let picture = UIImage(data: photo) { Image(uiImage: picture).resizable().scaledToFill() } else { Color.fill }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Apple's document camera. It finds the edges, and takes several pages.
private struct DocumentCamera: UIViewControllerRepresentable {
    /// Empty when the person cancels, nil when it fails.
    let onDone: ([UIImage]?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let onDone: ([UIImage]?) -> Void

        init(onDone: @escaping ([UIImage]?) -> Void) { self.onDone = onDone }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onDone((0..<scan.pageCount).map(scan.imageOfPage))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onDone([]) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onDone(nil) }
    }
}

extension AIFailure {
    var receiptExplanation: String {
        switch self {
        case .refused: String(localized: "Merinde couldn't use these photos. Take new ones.")
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        default: pantryExplanation
        }
    }
}
