import SwiftUI

/// A photo, filling the space it gets. See-through until it is there, so what is behind it shows.
struct PhotoView: View {
    @Environment(PhotosModel.self) private var photos
    @Environment(Connectivity.self) private var connectivity

    let id: UUID
    let size: PhotoSize

    private struct Loaded {
        let id: UUID
        let image: UIImage
    }
    @State private var loaded: Loaded?

    private struct Wanted: Equatable {
        let id: UUID
        let isOnline: Bool
    }

    private var image: UIImage? {
        photos.known(id, size) ?? (loaded?.id == id ? loaded?.image : nil) ?? (size == .full ? photos.known(id, .small) : nil)
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: Wanted(id: id, isOnline: connectivity.isOnline)) {
                // Blurred is better than nothing while the large one comes, or when there is no internet.
                if size == .full, image == nil, let small = await photos.seen(id, .small) { loaded = Loaded(id: id, image: small) }
                if let picture = await photos.picture(id, size, waits: connectivity.isOnline ? [.seconds(3), .seconds(15), .seconds(60)] : []), !Task.isCancelled { loaded = Loaded(id: id, image: picture) }
            }
    }
}
