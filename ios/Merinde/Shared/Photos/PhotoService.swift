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

/// The step that a photo was taken for.
struct StepPlace: Codable, Hashable, Sendable {
    let recipe: UUID
    let variant: UUID
    /// The recipe may change before the photo is sent: the server follows the step from here.
    let version: UUID
    /// From 1; nil for Other photos.
    let step: Int?
    /// What the step said, to show the photo there until the server has it.
    let text: String?

    init(_ step: Int?, of variant: RecipeVariant, in recipe: UUID) {
        self.recipe = recipe
        self.variant = variant.id
        self.step = step
        version = variant.current.id
        text = step.flatMap { variant.current.content.steps.indices.contains($0 - 1) ? variant.current.content.steps[$0 - 1] : nil }
    }

    /// For a step of the version that is being cooked, which may not be the newest any more.
    init(_ step: Int, of cooking: Cooking) {
        (recipe, variant, version, self.step) = (cooking.recipe, cooking.variant, cooking.version, step + 1)
        text = cooking.content.steps[step]
    }

    /// Where it belongs in this version. Nil under Other photos.
    func step(in version: RecipeVersion) -> Int? {
        if version.id == self.version { return step }
        let same = version.content.steps.indices.filter { version.content.steps[$0] == text }
        return same.count == 1 ? same[0] + 1 : nil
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
    /// Never refused for its place: with no room there it goes to Other photos. Again, it changes nothing.
    func add(_ photo: UUID, to place: StepPlace, caption: String?) async throws -> VariantPhotos
    /// Refused as `changed` when `version` isn't the newest any more, or the step is full.
    func move(_ photo: UUID, in variant: UUID, version: UUID, to step: Int?) async throws -> VariantPhotos
    /// Off every version of this variant, and off its own cover. Refused as `changed` when nothing else shows it.
    func takeOff(_ photo: UUID, from variant: UUID) async throws -> VariantPhotos
    func setCaption(_ caption: String?, of photo: UUID) async throws
    /// Everywhere, for everyone.
    func delete(_ photo: UUID) async throws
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

    func add(_ photo: UUID, to place: StepPlace, caption: String?) async throws -> VariantPhotos {
        struct Body: Encodable {
            let photo_id, version_id: UUID
            let step: Int?
            let caption: String?
        }
        return try await photos(place.variant, "", Body(photo_id: photo, version_id: place.version, step: place.step, caption: caption))
    }

    func move(_ photo: UUID, in variant: UUID, version: UUID, to step: Int?) async throws -> VariantPhotos {
        struct Body: Encodable {
            let photo_id, version_id: UUID
            let step: Int?

            private enum CodingKeys: CodingKey { case photo_id, version_id, step }

            /// Null is Other photos, so it is sent.
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(photo_id, forKey: .photo_id)
                try container.encode(version_id, forKey: .version_id)
                try container.encode(step, forKey: .step)
            }
        }
        return try await photos(variant, "/move", Body(photo_id: photo, version_id: version, step: step))
    }

    func takeOff(_ photo: UUID, from variant: UUID) async throws -> VariantPhotos {
        struct Body: Encodable { let photo_id: UUID }
        return try await photos(variant, "/remove", Body(photo_id: photo))
    }

    private func photos(_ variant: UUID, _ action: String, _ body: any Encodable) async throws -> VariantPhotos {
        struct Reply: Decodable {
            let version_id: UUID
            let photos: [StepPhoto]
            let cover_photo_id: UUID?
        }
        let reply: Reply = try await client.call(.post, "v1/variants/\(variant)/photos\(action)", body: body)
        return VariantPhotos(version: reply.version_id, photos: reply.photos, cover: reply.cover_photo_id)
    }

    func setCaption(_ caption: String?, of photo: UUID) async throws {
        struct Body: Encodable {
            let caption: String?

            private enum CodingKeys: CodingKey { case caption }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(caption, forKey: .caption)
            }
        }
        struct Reply: Decodable { let id: UUID }
        let _: Reply = try await client.call(.patch, "v1/photos/\(photo)", body: Body(caption: caption))
    }

    func delete(_ photo: UUID) async throws { try await client.run(.delete, "v1/photos/\(photo)") }
}
