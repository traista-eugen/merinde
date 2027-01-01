import Foundation

/// What a cover is for. A variant without its own shows the recipe's.
enum CoverPlace: Codable, Hashable, Sendable {
    case recipe(UUID)
    case variant(UUID, of: UUID)

    var recipe: UUID {
        switch self {
        case .recipe(let id), .variant(_, let id): id
        }
    }
}

/// Something that shows a photo. The server deletes one that nothing shows, a day after it was sent.
enum PhotoUse: Hashable {
    case cover(CoverPlace)
    case steps(RecipeVariant.ID)
}

enum PhotoSize: Sendable {
    /// At most 400 px on a side, for tiles.
    case small
    case full

    var maxSide: Int { self == .small ? 400 : PhotoJPEG.maxSide }
}

/// What the app needs from the server for photos. `APIPhotoService` is the real one; tests use a fake.
protocol PhotoService: Sendable {
    /// The same id again is the same photo, so it can be sent again.
    func send(_ jpeg: Data, id: UUID) async throws
    func photo(_ id: UUID, _ size: PhotoSize) async throws -> Data
    /// `replaces` is the cover of this very place as last read. Refused as `changed` when there is another by now, and as
    /// `gone` when the photo or the place isn't there.
    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) async throws
}

/// Photos on our server ([addresses](../../../../docs/api.md#photos)).
struct APIPhotoService: PhotoService {
    let client: APIClient

    func send(_ jpeg: Data, id: UUID) async throws {
        struct Reply: Decodable { let id: UUID }
        let _: Reply = try await client.send(jpeg, to: "v1/photos", query: [
            URLQueryItem(name: "id", value: id.uuidString.lowercased()), URLQueryItem(name: "kind", value: "recipe"),
        ])
    }

    func photo(_ id: UUID, _ size: PhotoSize) async throws -> Data {
        try await client.data(
            "v1/photos/\(id)", query: size == .small ? [URLQueryItem(name: "size", value: "small")] : [], type: "image/jpeg")
    }

    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) async throws {
        struct Body: Encodable {
            let cover_photo_id: UUID?
            let replaces: UUID?

            private enum CodingKeys: CodingKey { case cover_photo_id, replaces }

            /// Null means something here, so it is sent.
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(cover_photo_id, forKey: .cover_photo_id)
                try container.encode(replaces, forKey: .replaces)
            }
        }
        struct Reply: Decodable { let id: UUID }
        let path = switch place {
        case .recipe(let id): "v1/recipes/\(id)"
        case .variant(let id, _): "v1/variants/\(id)"
        }
        let _: Reply = try await client.call(.patch, path, body: Body(cover_photo_id: photo, replaces: replaces))
    }
}
