#if DEBUG
import SwiftUI

/// Made-up photos of dishes. `-samplePhotos` picks how sending ends: `waiting` (no internet), `full` (the server has no
/// room, once per photo), `refused` or `someone` (chose another cover meanwhile, once). Debug builds only.
actor PreviewPhotoService: PhotoService {
    private let recipes: PreviewRecipeService
    private let outcome: String?
    private var sent: [UUID: Data] = [:]
    private var failed: Set<UUID> = []

    init(recipes: PreviewRecipeService, outcome: String? = UserDefaults.standard.string(forKey: "samplePhotos")) {
        self.recipes = recipes
        self.outcome = outcome
    }

    /// The sample recipes are new at every start, so a photo that waited for the last ones has no place any more.
    static func store() -> PhoneStore {
        let store = PhoneStore(name: "SamplePhotos")
        store.erase(PhotosModel.file)
        store.erase(PhotoFiles.waitingFolder)
        return store
    }

    func send(_ jpeg: Data, id: UUID) async throws {
        if outcome == "waiting" { throw URLError(.notConnectedToInternet) }
        try await Task.sleep(for: .seconds(2))
        if outcome == "refused" { throw APIError.refused(APIError.Code(rawValue: "invalid_request")) }
        if outcome == "full", failed.insert(id).inserted { throw APIError.later(.noSpace) }
        sent[id] = jpeg
    }

    func photo(_ id: UUID, _ size: PhotoSize) async throws -> Data {
        try await Task.sleep(for: .milliseconds(size == .small ? 200 : 600))
        if let jpeg = sent[id] { return jpeg }
        guard let seed = SampleDish.ids.firstIndex(of: id), let picture = SampleDish.picture(seed).cgImage,
            let jpeg = PhotoJPEG.data(picture, maxSide: size.maxSide)
        else { throw APIError.refused(.gone) }
        return jpeg
    }

    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) async throws {
        if outcome == "waiting" { throw URLError(.notConnectedToInternet) }
        if outcome == "someone", photo != nil, failed.isEmpty {
            failed.insert(UUID())
            try await recipes.setCover(SampleDish.ids[3], at: place, replaces: replaces)
        }
        try await recipes.setCover(photo, at: place, replaces: replaces)
    }

    func add(_ photo: UUID, to place: StepPlace, caption: String?) async throws -> VariantPhotos {
        if outcome == "waiting" { throw URLError(.notConnectedToInternet) }
        return try await recipes.add(photo, to: place, caption: caption)
    }

    func move(_ photo: UUID, in variant: UUID, version: UUID, to step: Int?) async throws -> VariantPhotos {
        try await Task.sleep(for: .milliseconds(400))
        return try await recipes.move(photo, in: variant, version: version, to: step)
    }

    func takeOff(_ photo: UUID, from variant: UUID) async throws -> VariantPhotos {
        try await Task.sleep(for: .milliseconds(400))
        return try await recipes.takeOff(photo, from: variant)
    }

    func setCaption(_ caption: String?, of photo: UUID) async throws { await recipes.setCaption(caption, of: photo) }

    func delete(_ photo: UUID) async throws {
        try await Task.sleep(for: .milliseconds(400))
        await recipes.deletePhoto(photo)
    }
}

/// Drawn, so that no photo has to be in the app.
enum SampleDish {
    /// The same after a restart, so that what was seen is found again.
    static let ids = (0..<8).map { UUID(uuidString: "00000000-0000-4000-8000-00000000000\($0)")! }

    static func picture(_ seed: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 1600, height: 1200)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            var random = SystemlessRandom(seed: UInt64(seed + 1))
            let hue = [0.09, 0.04, 0.13, 0.28, 0.07, 0.02, 0.11, 0.3][seed % 8]
            // A wooden table with light from one side.
            UIColor(hue: 0.08, saturation: 0.35, brightness: 0.78, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for line in 0..<14 {
                UIColor(white: 0, alpha: 0.04 + 0.04 * random.next()).setFill()
                context.fill(CGRect(x: 0, y: CGFloat(line) * 90, width: size.width, height: 6 + 40 * random.next()))
            }
            let plate = CGRect(x: 330, y: 130, width: 940, height: 940)
            context.cgContext.setShadow(offset: CGSize(width: 20, height: 40), blur: 60, color: UIColor(white: 0, alpha: 0.5).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: plate)
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(hue: hue, saturation: 0.75, brightness: 0.75, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: plate.insetBy(dx: 110, dy: 110))
            for _ in 0..<70 {
                let angle = random.next() * 2 * .pi, far = random.next() * 300, side = 40 + 90 * random.next()
                UIColor(hue: hue + 0.1 * random.next() - 0.03, saturation: 0.5 + 0.4 * random.next(), brightness: 0.5 + 0.5 * random.next(), alpha: 0.9).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: plate.midX + cos(angle) * far - side / 2, y: plate.midY + sin(angle) * far - side / 2, width: side, height: side * 0.7))
            }
        }
    }

    /// The same numbers for the same seed.
    private struct SystemlessRandom {
        var seed: UInt64

        mutating func next() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
    }
}
#endif
