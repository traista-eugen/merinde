import ImageIO
import XCTest
@testable import Merinde

/// Scripted stand-in for the server's photos.
final class FakePhotoService: PhotoService, @unchecked Sendable {
    enum Call: Equatable {
        case send(UUID)
        case cover(UUID?, CoverPlace, replaces: UUID?)
        case picture(UUID, PhotoSize)
        case step(UUID, StepPlace, caption: String?)
        case move(UUID, to: Int?, version: UUID)
        case takeOff(UUID, from: UUID)
        case caption(String?, UUID)
        case delete(UUID)
    }

    private(set) var calls: [Call] = []
    /// What goes wrong, in order; nil when it works. After the last one everything works.
    var sending: [Error?] = []
    var placing: [Error?] = []
    var pictures: [UUID: Data] = [:]
    var pictureError: Error?
    /// Run while a photo is on its way, while it is put in its place, and while one is loaded.
    var whileSending: (@Sendable () async -> Void)?
    var whilePlacing: (@Sendable () async -> Void)?
    var whileLoading: (@Sendable () async -> Void)?
    /// With it, covers go by the server's rules: only the one that is named is replaced.
    var shown: [CoverPlace: UUID]?
    /// Photos and places that aren't there.
    var gone: Set<UUID> = []
    /// How many of the next changes are made without the phone hearing of it.
    var lostAnswers = 0
    private(set) var atOnce = 0
    private(set) var mostAtOnce = 0

    var sent: [UUID] { calls.compactMap { if case .send(let id) = $0 { id } else { nil } } }

    func send(_ jpeg: Data, id: UUID) async throws {
        calls.append(.send(id))
        atOnce += 1
        mostAtOnce = max(mostAtOnce, atOnce)
        defer { atOnce -= 1 }
        await whileSending?()
        if !sending.isEmpty, let error = sending.removeFirst() { throw error }
    }

    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) async throws {
        calls.append(.cover(photo, place, replaces: replaces))
        await whilePlacing?()
        if !placing.isEmpty, let error = placing.removeFirst() { throw error }
        guard let now = shown else { return }
        if let photo, gone.contains(photo) { throw APIError.refused(.gone) }
        guard now[place] == replaces || now[place] == photo else { throw APIError.refused(.changed) }
        shown?[place] = photo
        if lostAnswers > 0 {
            lostAnswers -= 1
            throw URLError(.networkConnectionLost)
        }
    }

    /// What the server has on the variant after each change.
    var answer = VariantPhotos(version: UUID(), photos: [], cover: nil)
    var changing: [Error?] = []

    func add(_ photo: UUID, to place: StepPlace, caption: String?) async throws -> VariantPhotos {
        calls.append(.step(photo, place, caption: caption))
        await whilePlacing?()
        if !placing.isEmpty, let error = placing.removeFirst() { throw error }
        return VariantPhotos(version: place.version, photos: [StepPhoto(id: photo, step: place.step, caption: caption)], cover: nil)
    }

    func move(_ photo: UUID, in variant: UUID, version: UUID, to step: Int?) async throws -> VariantPhotos {
        try change(.move(photo, to: step, version: version))
        return answer
    }

    func takeOff(_ photo: UUID, from variant: UUID) async throws -> VariantPhotos {
        try change(.takeOff(photo, from: variant))
        return answer
    }

    func setCaption(_ caption: String?, of photo: UUID) async throws { try change(.caption(caption, photo)) }

    func delete(_ photo: UUID) async throws { try change(.delete(photo)) }

    private func change(_ call: Call) throws {
        calls.append(call)
        if !changing.isEmpty, let error = changing.removeFirst() { throw error }
    }

    private(set) var loadsAtOnce = 0
    private(set) var mostLoadsAtOnce = 0

    func photo(_ id: UUID, _ size: PhotoSize) async throws -> Data {
        calls.append(.picture(id, size))
        loadsAtOnce += 1
        mostLoadsAtOnce = max(mostLoadsAtOnce, loadsAtOnce)
        defer { loadsAtOnce -= 1 }
        await whileLoading?()
        if let pictureError { throw pictureError }
        guard let data = pictures[id] else { throw APIError.refused(.gone) }
        return data
    }
}

extension PhotosModel {
    func removeCover(_ photo: UUID, at place: CoverPlace) async -> Removal { await setCover(nil, at: place, seen: SeenCover(replaces: photo)) }

    /// As someone does who sees what is there now. `replaces` is what the server had when it was last read.
    func addCover(_ jpeg: Data, at place: CoverPlace, replaces: UUID?) async throws {
        try await addCover(jpeg, at: place, seen: seenCover(at: place, replaces))
    }
}

enum TestPicture {
    static func draw(_ width: Int, _ height: Int, _ space: CFString = CGColorSpace.sRGB) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Red on top, blue below.
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        return context.makeImage()!
    }

    static func file(_ picture: CGImage, _ properties: [CFString: Any] = [:], type: String = "public.jpeg") -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static let small = file(draw(40, 30))

    static func properties(_ data: Data) -> [CFString: Any] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    static func colour(_ picture: CGImage, x: Int, y: Int) -> [Int] {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(picture, in: CGRect(x: -x, y: y - picture.height + 1, width: picture.width, height: picture.height))
        return pixel.prefix(3).map(Int.init)
    }
}

final class PhotoJPEGTests: XCTestCase {
    private func made(_ data: Data, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) throws -> Data {
        try XCTUnwrap(PhotoJPEG.data(XCTUnwrap(PhotoJPEG.picture(from: data)), crop: crop))
    }

    func testItIsAtMost2048PixelsAndKeepsItsShape() throws {
        let made = TestPicture.properties(try made(TestPicture.file(TestPicture.draw(6000, 1500))))
        XCTAssertEqual(made[kCGImagePropertyPixelWidth] as? Int, 2048)
        XCTAssertEqual(made[kCGImagePropertyPixelHeight] as? Int, 512)
    }

    /// The server refuses a picture that only its metadata turns.
    func testAPictureLyingOnItsSideIsTurned() throws {
        let made = try made(TestPicture.file(TestPicture.draw(400, 300), [kCGImagePropertyOrientation: 6]))
        let properties = TestPicture.properties(made), picture = try XCTUnwrap(PhotoJPEG.picture(from: made))
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 300)
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int ?? 1, 1)
        // What was on top is on the right now.
        XCTAssertGreaterThan(TestPicture.colour(picture, x: 280, y: 200)[0], 200)
        XCTAssertGreaterThan(TestPicture.colour(picture, x: 20, y: 200)[2], 200)
    }

    func testTheCamerasPictureIsTurnedToo() throws {
        let photo = UIImage(cgImage: TestPicture.draw(400, 300), scale: 1, orientation: .right)
        let picture = try XCTUnwrap(PhotoJPEG.picture(from: photo))
        XCTAssertEqual([picture.width, picture.height], [300, 400])
        XCTAssertGreaterThan(TestPicture.colour(picture, x: 280, y: 200)[0], 200)
    }

    func testWhereAndWhenItWasTakenIsGone() throws {
        let file = TestPicture.file(TestPicture.draw(400, 300), [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 44.4, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:31 18:00:00", kCGImagePropertyExifUserComment: "at home"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone"],
        ])
        XCTAssertNotNil(TestPicture.properties(file)[kCGImagePropertyGPSDictionary])
        let made = try made(file), properties = TestPicture.properties(made)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal])
        XCTAssertNil((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
        XCTAssertNil(made.range(of: Data("at home".utf8)))
    }

    /// The server drops the profile, so the colours have to be right without it.
    func testColoursAreInSRGB() throws {
        let made = try made(TestPicture.file(TestPicture.draw(400, 300, CGColorSpace.displayP3)))
        let picture = try XCTUnwrap(PhotoJPEG.picture(from: made))
        XCTAssertEqual(picture.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertGreaterThan(TestPicture.colour(picture, x: 200, y: 20)[0], 245)
        XCTAssertTrue((TestPicture.properties(made)[kCGImagePropertyProfileName] as? String ?? "sRGB").contains("sRGB"))
    }

    func testItIsNotProgressive() throws {
        let progressive = TestPicture.file(TestPicture.draw(400, 300), [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]])
        // FF C2 begins a progressive picture, FF C0 one in a single pass.
        XCTAssertNotNil(progressive.range(of: Data([0xFF, 0xC2, 0x00, 0x11])))
        let made = try made(progressive)
        XCTAssertNil(made.range(of: Data([0xFF, 0xC2, 0x00, 0x11])))
        XCTAssertNotNil(made.range(of: Data([0xFF, 0xC0, 0x00, 0x11])))
    }

    func testOnlyWhatIsInTheFrameIsLeft() throws {
        let made = try made(TestPicture.file(TestPicture.draw(400, 300)), crop: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.5))
        let picture = try XCTUnwrap(PhotoJPEG.picture(from: made))
        XCTAssertEqual([picture.width, picture.height], [200, 150])
        XCTAssertGreaterThan(TestPicture.colour(picture, x: 100, y: 10)[2], 200, "The lower half is blue")
    }

    func testHEICWorksAndTextDoesNot() throws {
        XCTAssertNotNil(try made(TestPicture.file(TestPicture.draw(400, 300), type: "public.heic")))
        XCTAssertNil(PhotoJPEG.picture(from: Data("no picture".utf8)))
    }
}

@MainActor
final class PhotosModelTests: XCTestCase {
    private let owner = PhotosModel.Owner(user: UUID(), household: UUID())
    private let store = PhoneStore(folder: .temporaryDirectory.appending(path: "photos-\(UUID().uuidString)"))
    private let service = FakePhotoService()
    private lazy var photos = model()
    private var covers: [CoverPlace: UUID?] = [:]
    private let soup = CoverPlace.recipe(UUID()), offline = URLError(.notConnectedToInternet)

    /// Like the app after a restart.
    private func model(seenLimit: Int = 200_000_000) -> PhotosModel {
        let model = PhotosModel(service: service, store: store, retryTime: .seconds(60), fullTime: .seconds(60), seenLimit: seenLimit)
        model.onCover = { [weak self] in self?.covers[$1] = $0 }
        return model
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: store.folder) }

    private var files: [String] {
        let all = FileManager.default.enumerator(atPath: store.folder.path)?.allObjects as? [String] ?? []
        return all.filter { $0.hasSuffix(".jpg") }.sorted()
    }

    func testItShowsAtOnceAndGoesWhenThereIsInternetAlsoAfterARestart() async throws {
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        let id = try XCTUnwrap(photos.waitingCover(at: soup)?.id)
        let picture = await photos.picture(id, .full)
        XCTAssertNotNil(picture)
        await photos.waitForSending()
        XCTAssertEqual(photos.waiting.map(\.id), [id])
        XCTAssertNil(photos.waiting[0].problem)

        photos = model()
        photos.start(for: owner)
        XCTAssertEqual(photos.waiting.map(\.id), [id])
        await photos.waitForSending()
        XCTAssertEqual(service.calls.suffix(2), [.send(id), .cover(id, soup, replaces: nil)])
        XCTAssertEqual(covers, [soup: id])
        XCTAssertTrue(photos.waiting.isEmpty)
        // It isn't loaded to be seen again, in both sizes and without internet.
        service.pictureError = offline
        photos = model()
        photos.start(for: owner)
        for size in [PhotoSize.small, .full] {
            let picture = await photos.picture(id, size)
            XCTAssertNotNil(picture)
        }
    }

    func testOnlyOneIsSentAtATime() async throws {
        service.whileSending = { for _ in 0..<20 { await Task.yield() } }
        photos.start(for: owner)
        var places: [CoverPlace] = []
        for _ in 0..<3 {
            places.append(.recipe(UUID()))
            try await photos.addCover(TestPicture.small, at: places.last!, replaces: nil)
        }
        await photos.send()
        await photos.waitForSending()
        XCTAssertEqual(service.mostAtOnce, 1)
        XCTAssertEqual(Set(covers.keys), Set(places))
    }

    /// It lay there for a day, and the server cleaned up.
    func testOneThatIsGoneIsSentAgain() async throws {
        service.placing = [APIError.refused(.gone)]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        let id = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.calls, [.send(id), .cover(id, soup, replaces: nil), .send(id), .cover(id, soup, replaces: nil)])
        XCTAssertEqual(covers, [soup: id])
    }

    func testThePhotoOfADeletedRecipeIsDroppedAndTheNextGoesOn() async throws {
        service.sending = [offline]
        service.placing = [APIError.refused(.gone), APIError.refused(.gone)]
        var dropped = 0
        photos.onDropped = { _ in dropped += 1 }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: .recipe(UUID()), replaces: nil)
        await photos.waitForSending()
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        XCTAssertEqual(dropped, 1)
        XCTAssertEqual(Array(covers.keys), [soup])
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertFalse(files.contains { $0.hasPrefix("Waiting") })
    }

    func testSomeoneElsesStaysUntilThePersonSaysOtherwise() async throws {
        let before = UUID(), theirs = UUID()
        service.placing = [APIError.refused(.changed)]
        var reads = 0
        photos.onOutdated = { reads += 1 }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        let id = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertNil(photos.waitingCover(at: soup), "Theirs shows")
        XCTAssertEqual(photos.unwanted(at: [soup])?.id, id)
        XCTAssertEqual(reads, 1)
        await photos.send()
        XCTAssertEqual(service.calls.count, 2, "Not again without an answer")

        photos.tryAgain(id, replaces: theirs)
        await photos.waitForSending()
        XCTAssertEqual(service.calls.last, .cover(id, soup, replaces: theirs))
        XCTAssertEqual(service.sent, [id], "It is on the server already")
        XCTAssertEqual(covers, [soup: id])
    }

    func testAFullServerIsSaidAndTriedAgain() async throws {
        service.sending = [APIError.later(.noSpace)]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        let id = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(photos.waitingCover(at: soup)?.problem, .full)
        await photos.send()
        XCTAssertEqual(service.sent.count, 1)
        photos.tryAgain(id)
        await photos.waitForSending()
        XCTAssertEqual(covers, [soup: id])
    }

    func testOneTheServerCantUseDoesntHoldUpTheOthers() async throws {
        let bad = CoverPlace.recipe(UUID())
        service.sending = [APIError.tooLarge]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: bad, replaces: nil)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        XCTAssertEqual(photos.waiting.map(\.problem), [.refused])
        XCTAssertEqual(Array(covers.keys), [soup])
    }

    func testOnlyTheLastOneOfAPlaceIsSent() async throws {
        let before = UUID()
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        let first = photos.waiting[0].id
        await photos.waitForSending()
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        let last = try XCTUnwrap(service.sent.last)
        XCTAssertEqual(service.sent, [first, last])
        XCTAssertEqual(service.calls.last, .cover(last, soup, replaces: before))
    }

    func testOneThatIsOnItsWayIsReplacedByTheNext() async throws {
        let gate = Gate()
        service.whileSending = { await gate.wait() }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await until { photos.sending != nil && !service.sent.isEmpty }
        let first = photos.waiting[0].id
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        let second = photos.waiting[0].id
        XCTAssertEqual(photos.waiting.count, 1)
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.calls, [.send(first), .send(second), .cover(second, soup, replaces: nil)])
        XCTAssertEqual(covers, [soup: second])
    }

    func testOneTakenBackWhileItIsOnItsWayNeverShows() async throws {
        let gate = Gate()
        service.whileSending = { await gate.wait() }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await until { !service.sent.isEmpty }
        photos.remove(photos.waiting[0].id)
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertTrue(covers.isEmpty)
        XCTAssertTrue(files.isEmpty)
    }

    // MARK: Nobody's photo goes by mistake

    /// Too late to stop it. The family's photo from before would be deleted within a day.
    func testOneTakenBackWhileItIsPutInItsPlaceBringsTheOneBeforeBack() async throws {
        let gate = Gate(), before = UUID()
        service.shown = [soup: before]
        service.whilePlacing = { await gate.wait() }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await until { service.calls.count == 2 }
        photos.remove(photos.waiting[0].id)
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: before])
        XCTAssertEqual(covers, [soup: before])
        XCTAssertTrue(photos.takenBack.isEmpty)
        await until { files.isEmpty }
    }

    func testWhenTheOneBeforeWasDeletedThereIsNone() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        service.gone = [before]
        photos.remove(photos.waiting[0].id)
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [:])
        XCTAssertEqual(covers, [soup: nil])
    }

    /// The server shows it, and the phone doesn't know.
    func testOneWhoseAnswerGotLostIsTakenBackOnTheServerTooAlsoAfterARestart() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        let id = photos.waiting[0].id
        XCTAssertEqual(service.shown, [soup: id])
        service.placing = [offline]
        photos.remove(id)
        await photos.waitForSending()
        XCTAssertEqual(photos.cover(at: soup, id), before, "Also when the list is read meanwhile")
        XCTAssertEqual(photos.waiting(at: soup), 0)

        photos = model()
        photos.start(for: owner)
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: before])
        XCTAssertTrue(photos.takenBack.isEmpty)
    }

    func testTheNextOneReplacesOneWhoseAnswerGotLost() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        // The list was read again: it says that theirs is there.
        try await photos.addCover(TestPicture.small, at: soup, replaces: photos.waiting[0].id)
        let last = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: last])
        XCTAssertTrue(photos.waiting.isEmpty, "Nobody else changed it")
    }

    /// The server was asked, but never got it.
    func testTheNextOneReplacesTheOneBeforeWhenTheFirstNeverArrived() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.placing = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        let last = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: last])
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testGivingUpTheSecondOneBringsBackTheOneBeforeBoth() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        service.sending = [offline]
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        photos.remove(photos.waiting[0].id)
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: before])
    }

    func testANewOneWhileTheLastIsTakenBackStillFindsItsPlace() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        service.placing = [offline]
        photos.remove(photos.waiting[0].id)
        await photos.waitForSending()
        XCTAssertEqual(photos.takenBack.count, 1)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        let last = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: last])
        XCTAssertTrue(photos.waiting.isEmpty && photos.takenBack.isEmpty)
    }

    /// Mihai's photo arrives while Ana's camera is open.
    func testOneThatCameWhileTheCameraWasOpenStaysUntilThePersonSaysOtherwise() async throws {
        let before = UUID(), theirs = UUID()
        service.shown = [soup: before]
        photos.start(for: owner)
        let seen = photos.seenCover(at: soup, before)
        service.shown = [soup: theirs]
        try await photos.addCover(TestPicture.small, at: soup, seen: seen)
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: theirs])
        XCTAssertNotNil(photos.unwanted(at: [soup]))
        // Leaving theirs takes nothing off.
        photos.remove(photos.waiting[0].id)
        XCTAssertTrue(photos.takenBack.isEmpty)
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: theirs])
    }

    /// Their own arrives on the server while they take the next one.
    func testTheirOwnThatArrivesWhileTheCameraIsOpenIsReplaced() async throws {
        let before = UUID()
        service.shown = [soup: before]
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        let seen = photos.seenCover(at: soup, before)
        await photos.send()
        try await photos.addCover(TestPicture.small, at: soup, seen: seen)
        let last = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: last])
    }

    /// The first one is refused while the second waits: that is no change by someone else.
    func testOneRefusedWhileTheNextWaitsDoesntCount() async throws {
        let gate = Gate(), before = UUID()
        service.shown = [soup: before]
        service.whileSending = { await gate.wait() }
        service.sending = [APIError.tooLarge]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await until { !service.sent.isEmpty }
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        let last = photos.waiting[0].id
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: last])
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    /// Ana picks a photo from a step, and takes another one before the answer comes.
    func testACoverAddedWhileAnotherIsChosenStaysAndReplacesIt() async throws {
        for isQuick in [false, true] {
            let before = UUID(), chosen = UUID(), gate = Gate(), soup = CoverPlace.recipe(UUID())
            service.shown = [soup: before]
            photos.start(for: owner)
            let seen = photos.seenCover(at: soup, before)
            service.whilePlacing = { await gate.wait() }
            let calls = service.calls.count
            let choice = Task { await photos.setCover(chosen, at: soup, seen: seen) }
            await until { service.calls.count == calls + 1 }
            if isQuick { service.whilePlacing = nil }
            // Hers asks in vain when it is first, or the other way round.
            try await photos.addCover(TestPicture.small, at: soup, seen: photos.seenCover(at: soup, isQuick ? chosen : before))
            let new = photos.waiting[0].id
            if isQuick { await photos.waitForSending() }
            gate.open()
            let result = await choice.value
            service.whilePlacing = nil
            XCTAssertEqual(result, .done)
            XCTAssertEqual(photos.cover(at: soup, chosen), new)
            await photos.waitForSending()
            XCTAssertEqual(service.shown, [soup: new])
            XCTAssertTrue(photos.waiting.isEmpty)
            photos.reset()
        }
    }

    /// The new one was on its way when the other was chosen, so it still named the one before.
    func testACoverOnItsWayWhileAnotherIsChosenIsTriedAgain() async throws {
        let before = UUID(), chosen = UUID(), choosing = Gate(), placing = Gate()
        service.shown = [soup: before]
        photos.start(for: owner)
        let seen = photos.seenCover(at: soup, before)
        service.whilePlacing = { await choosing.wait() }
        let choice = Task { await photos.setCover(chosen, at: soup, seen: seen) }
        await until { service.calls.count == 1 }
        service.whilePlacing = { await placing.wait() }
        try await photos.addCover(TestPicture.small, at: soup, seen: photos.seenCover(at: soup, before))
        let new = photos.waiting[0].id
        await until { service.calls.last == .cover(new, soup, replaces: before) }
        choosing.open()
        let result = await choice.value
        XCTAssertEqual(result, .done)
        service.whilePlacing = nil
        placing.open()
        await photos.waitForSending()
        XCTAssertEqual(service.shown, [soup: new])
        XCTAssertEqual(service.calls.last, .cover(new, soup, replaces: chosen))
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testRemovingACoverComesBackWhenItCantBeSaved() async {
        let photo = UUID()
        photos.start(for: owner)
        service.placing = [offline, APIError.refused(.changed)]
        var result = await photos.removeCover(photo, at: soup)
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(covers, [soup: photo])
        result = await photos.removeCover(photo, at: soup)
        XCTAssertEqual(result, .changed)
        result = await photos.removeCover(photo, at: soup)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.last, .cover(nil, soup, replaces: photo))
        XCTAssertEqual(covers, [soup: nil])
    }

    // MARK: On the steps

    private let pie = FakeRecipeService.recipe("Pie")
    private var place: StepPlace { StepPlace(1, of: pie.variants[0], in: pie.id) }

    /// What the app was told, in order.
    private enum Told: Equatable {
        case steps([StepPhoto])
        case caption(String?)
        case deleted(UUID)
        case outdated
    }
    private var told: [Told] = []

    private func listen() {
        photos.onSteps = { [weak self] in self?.told.append(.steps($0.photos)); _ = $1 }
        photos.onCaption = { [weak self] in self?.told.append(.caption($0)); _ = $1 }
        photos.onDeleted = { [weak self] in self?.told.append(.deleted($0)) }
        photos.onOutdated = { [weak self] in self?.told.append(.outdated) }
        photos.start(for: owner)
    }

    func testAStepPhotoWaitsWithItsCaptionAndIsSentLater() async throws {
        service.sending = [offline]
        listen()
        try await photos.add(TestPicture.small, to: place)
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        let ids = photos.waiting(for: pie.variants[0]).map(\.id)
        XCTAssertEqual(ids.count, 2, "A step takes more than one")
        let result = await photos.change(ids[0], .caption("This brown"), in: pie.variants[0])
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.count, 1, "Nothing is asked of the server yet")

        await photos.send()
        XCTAssertEqual(
            service.calls.suffix(4),
            [.send(ids[0]), .step(ids[0], place, caption: "This brown"), .send(ids[1]), .step(ids[1], place, caption: nil)])
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertEqual(told.first, .steps([StepPhoto(id: ids[0], step: 1, caption: "This brown")]))
    }

    func testACaptionWrittenWhileThePhotoIsOnItsWayIsntLost() async throws {
        let gate = Gate()
        service.whilePlacing = { await gate.wait() }
        listen()
        try await photos.add(TestPicture.small, to: place)
        let id = photos.waiting[0].id
        await until { service.calls.count == 2 }
        _ = await photos.change(id, .caption("This brown"), in: pie.variants[0])
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.calls.last, .caption("This brown", id))
        XCTAssertEqual(told.last, .caption("This brown"))
    }

    func testAStepPhotoTakenBackWhileItIsPutThereIsDeleted() async throws {
        let gate = Gate()
        service.whilePlacing = { await gate.wait() }
        listen()
        try await photos.add(TestPicture.small, to: place)
        let id = photos.waiting[0].id
        await until { service.calls.count == 2 }
        _ = await photos.change(id, .delete, in: pie.variants[0])
        gate.open()
        await photos.waitForSending()
        XCTAssertEqual(service.calls.last, .delete(id))
        XCTAssertEqual(told.last, .deleted(id))
    }

    /// The server has it, and the phone doesn't know.
    func testAStepPhotoWhoseAnswerGotLostIsDeletedThereTooAlsoAfterARestart() async throws {
        service.placing = [URLError(.networkConnectionLost)]
        listen()
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        let id = photos.waiting[0].id
        service.changing = [offline]
        photos.remove(id)
        await photos.waitForSending()
        XCTAssertTrue(photos.waiting.isEmpty)
        // The recipe is read meanwhile.
        var recipe = pie
        recipe.variants[0].current.photos = [StepPhoto(id: id, step: 1)]
        XCTAssertTrue(RecipePhotos(recipe, recipe.variants[0]).items(on: 1, photos).isEmpty)

        photos = model()
        service.changing = [APIError.refused(.gone)]
        listen()
        await photos.waitForSending()
        XCTAssertEqual(service.calls.suffix(2), [.delete(id), .delete(id)])
        XCTAssertTrue(photos.deleted.isEmpty, "Also when someone else was first")
    }

    /// On the server, and in the recipe that was read since. The phone still has it on its list.
    private func answerLost(caption: String? = nil) async throws -> (id: UUID, recipe: Recipe) {
        service.placing = [URLError(.networkConnectionLost)]
        listen()
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        let id = photos.waiting[0].id
        var recipe = pie
        recipe.variants[0].current.photos = [StepPhoto(id: id, step: 1, caption: caption)]
        return (id, recipe)
    }

    func testOnlyFromThisVariantDeletesNothingAfterALostAnswer() async throws {
        let (id, recipe) = try await answerLost(), variant = recipe.variants[0]
        let result = await photos.change(id, .takeOff, in: variant)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.last, .takeOff(id, from: variant.id))
        XCTAssertTrue(photos.waiting.isEmpty, "Or it would be put there again")
        XCTAssertTrue(photos.deleted.isEmpty)
        await photos.sendNow()
        XCTAssertEqual(service.calls.last, .takeOff(id, from: variant.id))
        XCTAssertEqual(files.count, 2, "Its picture needn't be loaded")
    }

    func testMovingWorksAfterALostAnswerAndTakesTheCaptionAlong() async throws {
        let (id, recipe) = try await answerLost(), variant = recipe.variants[0]
        // Written before the recipe was read.
        _ = await photos.change(id, .caption("This brown"), in: pie.variants[0])
        let result = await photos.change(id, .move(to: 2), in: variant)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.suffix(2), [.caption("This brown", id), .move(id, to: 2, version: variant.current.id)])
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testACaptionAfterALostAnswerGoesToTheServer() async throws {
        let (id, recipe) = try await answerLost()
        _ = await photos.change(id, .caption("This brown"), in: pie.variants[0])
        let result = await photos.change(id, .caption("Darker"), in: recipe.variants[0])
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.last, .caption("Darker", id))
        XCTAssertFalse(service.calls.contains(.caption("This brown", id)))
        await photos.sendNow()
        XCTAssertEqual(service.calls.last, .caption("Darker", id))
    }

    /// Else it would be put back after it was taken off.
    func testAChangeWaitsWhileThePhotoIsPutThereOnceMore() async throws {
        let (id, recipe) = try await answerLost(), gate = Gate(), variant = recipe.variants[0]
        service.whilePlacing = { await gate.wait() }
        let before = service.calls.count
        let again = Task { await photos.sendNow() }
        await until { service.calls.count == before + 1 }
        let change = Task { await photos.change(id, .takeOff, in: variant) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.calls.count, before + 1)
        gate.open()
        let result = await change.value
        await again.value
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.last, .takeOff(id, from: variant.id))
    }

    func testACaptionWrittenAtTheLastMomentIsSent() async throws {
        listen()
        photos.onSteps = { [weak self] answer, _ in
            guard let self, let photo = photos.waiting.first else { return }
            _ = await photos.change(photo.id, .caption("This brown"), in: pie.variants[0])
        }
        try await photos.add(TestPicture.small, to: place)
        let id = photos.waiting[0].id
        await photos.waitForSending()
        XCTAssertEqual(service.calls.last, .caption("This brown", id))
        XCTAssertEqual(told.last, .caption("This brown"))
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testAPhotoSomeoneDeletedIsntSentAgainAfterALostAnswer() async throws {
        let (id, _) = try await answerLost()
        var dropped: [CoverPlace] = []
        photos.onDropped = { dropped.append($0) }
        service.placing = [APIError.refused(.gone)]
        await photos.sendNow()
        XCTAssertEqual(service.sent, [id], "Once")
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertTrue(dropped.isEmpty, "They meant to delete it")
        XCTAssertEqual(told.last, .outdated)
    }

    func testARecipeThatIsGoneAfterALostAnswerIsSaid() async throws {
        _ = try await answerLost()
        var dropped: [CoverPlace] = []
        photos.onDropped = { dropped.append($0) }
        photos.isThere = { _ in false }
        service.placing = [APIError.refused(.gone)]
        await photos.sendNow()
        XCTAssertEqual(dropped, [.variant(place.variant, of: place.recipe)])
    }

    /// Longer ago than the server keeps what nothing shows: it may never have been placed, and then it would be lost.
    func testAPhotoGoneByItselfIsSentAgainUnlessItWasSeenInTheRecipe() async throws {
        for wasSeen in [false, true] {
            let (id, _) = try await answerLost(), before = service.sent.count
            photos.pause()
            let list = store.folder.appending(path: PhotosModel.file)
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [String: Any])
            var photo = try XCTUnwrap((saved["photos"] as? [[String: Any]])?.first)
            XCTAssertNotNil(photo["sentAt"])
            photo["sentAt"] = Date(timeIntervalSinceNow: -2 * 86_400).timeIntervalSinceReferenceDate
            saved["photos"] = [photo]
            try JSONSerialization.data(withJSONObject: saved).write(to: list)
            let gate = Gate()
            service.whilePlacing = { await gate.wait() }
            service.placing = [offline]
            photos = model()
            listen()
            if wasSeen { await photos.keepOnly([id]) }
            gate.open()
            await photos.waitForSending()
            service.placing = [APIError.refused(.gone)]
            await photos.sendNow()
            XCTAssertEqual(service.sent.count, before + (wasSeen ? 0 : 1))
            XCTAssertTrue(photos.waiting.isEmpty)
            service.whilePlacing = nil
            photos.reset()
            await until { files.isEmpty }
        }
    }

    func testAStepPhotoThatWasNeverThereIsOnlyForgotten() async throws {
        service.sending = [offline]
        listen()
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        photos.remove(photos.waiting[0].id)
        await photos.waitForSending()
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertTrue(photos.deleted.isEmpty)
    }

    func testAStepPhotoOutlivesARestartWithItsPlaceAndCaption() async throws {
        service.sending = [offline, offline]
        listen()
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        _ = await photos.change(photos.waiting[0].id, .caption("This brown"), in: pie.variants[0])
        let before = photos.waiting
        photos = model()
        photos.start(for: owner)
        XCTAssertEqual(photos.waiting, before)
        XCTAssertEqual(photos.waiting.map(\.place), [.step(place)])
        await photos.waitForSending()
        XCTAssertFalse(store.has(PhotosModel.unreadFile))
    }

    func testStepPhotosCountWithTheirRecipeAndVariant() async throws {
        service.sending = [offline]
        listen()
        try await photos.add(TestPicture.small, to: place)
        await photos.waitForSending()
        let home = CoverPlace.variant(pie.variants[0].id, of: pie.id)
        XCTAssertEqual(photos.waiting(at: home), 1)
        XCTAssertEqual(photos.waiting(in: pie.id), 1)
        photos.isThere = { $0 != home }
        XCTAssertEqual(photos.unsent(of: owner.user), 0)
    }

    /// Their own cover may be there already, and the phone doesn't know.
    func testAPhotoFromAStepReplacesACoverWhoseAnswerGotLost() async throws {
        let step = UUID(), before = UUID()
        service.shown = [soup: before]
        service.lostAnswers = 1
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        let result = await photos.setCover(step, at: soup, seen: photos.seenCover(at: soup, before))
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.shown, [soup: step])
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testChangesShowOnceTheServerHasThem() async throws {
        let id = UUID(), variant = pie.variants[0]
        service.answer = VariantPhotos(version: variant.current.id, photos: [StepPhoto(id: id, step: nil)], cover: nil)
        listen()
        for change in [PhotosModel.StepChange.move(to: nil), .takeOff, .caption(nil), .delete] {
            let result = await photos.change(id, change, in: variant)
            XCTAssertEqual(result, .done)
        }
        XCTAssertEqual(service.calls, [.move(id, to: nil, version: variant.current.id), .takeOff(id, from: variant.id), .caption(nil, id), .delete(id)])
        XCTAssertEqual(told, [.steps(service.answer.photos), .steps(service.answer.photos), .caption(nil), .deleted(id)])
    }

    func testAChangeThatDidntWorkShowsNothingNew() async throws {
        let id = UUID()
        service.changing = [offline, APIError.refused(.changed)]
        listen()
        var result = await photos.change(id, .delete, in: pie.variants[0])
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(told, [])
        result = await photos.change(id, .move(to: 1), in: pie.variants[0])
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(told, [.outdated], "What someone else did is read")
    }

    func testAPhotoFromAStepReplacesACoverThatStillWaits() async throws {
        let step = UUID(), before = UUID()
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: before)
        await photos.waitForSending()
        let result = await photos.setCover(step, at: soup, seen: photos.seenCover(at: soup, before))
        XCTAssertEqual(result, .done)
        XCTAssertEqual(service.calls.last, .cover(step, soup, replaces: before))
        XCTAssertEqual(covers, [soup: step])
        XCTAssertTrue(photos.waiting.isEmpty, "This one was chosen later")
    }

    // MARK: What can't be sent

    func testOneThatAlwaysFailsHoldsUpNoOtherAndWaitsLongerEachTime() async throws {
        let bad = CoverPlace.recipe(UUID())
        service.sending = [APIError.later(nil), nil, APIError.later(nil), APIError.later(nil)]
        photos = PhotosModel(service: service, store: store, retryTime: .milliseconds(100), fullTime: .seconds(60))
        photos.onCover = { [weak self] in self?.covers[$1] = $0 }
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: bad, replaces: nil)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        XCTAssertEqual(Array(covers.keys), [soup])
        XCTAssertNil(photos.waiting[0].problem)
        let start = ContinuousClock.now
        // After 100, 200 and 400 ms.
        while !photos.waiting.isEmpty, start.duration(to: .now) < .seconds(10) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThan(start.duration(to: .now), .milliseconds(650))
        XCTAssertEqual(service.sent.count, 5)
    }

    func testWithoutInternetItWaitsAlsoAfterAPauseOfItsOwn() async throws {
        for stops: Error in [offline, APIError.signedOut] {
            let before = service.sent.count
            service.sending = [APIError.later(nil)] + Array(repeating: stops, count: 100_000)
            photos = PhotosModel(service: service, store: store, retryTime: .milliseconds(50), fullTime: .seconds(60))
            photos.start(for: owner)
            try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
            try await Task.sleep(for: .milliseconds(500))
            let tries = service.sent.count - before
            // At 0, 50, 100, 200 and 400 ms.
            XCTAssertGreaterThan(tries, 2)
            XCTAssertLessThan(tries, 7)
            photos.reset()
            await until { files.isEmpty }
        }
    }

    func testOneWithAPauseIsntForgottenWhenTheOneWithoutInternetIsRemoved() async throws {
        service.sending = [APIError.later(nil, after: .milliseconds(400)), offline]
        photos = PhotosModel(service: service, store: store, retryTime: .milliseconds(50), fullTime: .seconds(60))
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        try await photos.addCover(TestPicture.small, at: .recipe(UUID()), replaces: nil)
        await photos.waitForSending()
        photos.remove(photos.waiting[1].id)
        let start = ContinuousClock.now
        while !photos.waiting.isEmpty, start.duration(to: .now) < .seconds(5) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertEqual(service.sent.count, 3)
    }

    func testTheServerSaysHowLongToWait() async throws {
        service.sending = [APIError.later(nil, after: .seconds(300)), APIError.later(nil)]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        await photos.sendNow()
        XCTAssertEqual(service.sent.count, 1, "Opening the app doesn't make it shorter")
        try await photos.addCover(TestPicture.small, at: .recipe(UUID()), replaces: nil)
        await photos.waitForSending()
        await photos.send()
        XCTAssertEqual(service.sent.count, 2)
        await photos.sendNow()
        XCTAssertEqual(service.sent.count, 3, "The other one only waited for us")
    }

    func testItWaitsAsLongAsTheServerSaysByItselfToo() async throws {
        service.sending = [APIError.later(nil, after: .seconds(60))]
        photos = PhotosModel(service: service, store: store, retryTime: .milliseconds(1))
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.sent.count, 1)
    }

    func testWithoutRoomForItsListAPhotoIsntKept() async throws {
        photos.start(for: owner)
        await photos.waitForSending()
        // Nothing can be written over a folder.
        store.erase(PhotosModel.file)
        try FileManager.default.createDirectory(at: store.folder.appending(path: PhotosModel.file + "/in"), withIntermediateDirectories: true)
        let error = await thrown { try await self.photos.addCover(TestPicture.small, at: self.soup, replaces: nil) }
        XCTAssertNotNil(error)
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertTrue(files.isEmpty)
    }

    func testThoseOfADeletedRecipeArentCountedAsUnsent() async throws {
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
        XCTAssertEqual(photos.unsent(of: owner.user), 1)
        photos.isThere = { [soup] in $0 != soup }
        XCTAssertEqual(photos.unsent(of: owner.user), 0)
    }

    // MARK: The list on the phone

    private let picture = UUID(uuidString: "0A000000-0000-4000-8000-000000000001")!

    /// Written by hand, as the first version does it.
    private func write(_ photos: String, owner: String? = nil) throws {
        let mine = #"{"user": "\#(self.owner.user)", "household": "\#(self.owner.household)"}"#
        try store.save(Data(#"{"owner": \#(owner ?? mine), "photos": \#(photos)}"#.utf8), as: PhotosModel.file)
        try PhoneStore(folder: store.folder.appending(path: PhotoFiles.waitingFolder)).save(TestPicture.small, as: "\(picture).jpg")
    }

    private let first = #"{"id": "0A000000-0000-4000-8000-000000000001", "place": {"recipe": {"_0": "0A000000-0000-4000-8000-000000000002"}}, "replaces": "0A000000-0000-4000-8000-000000000003", "isSent": true, "problem": "otherChosen"}"#

    func testTheListOfTheFirstVersionIsRead() async throws {
        let recipe = UUID(uuidString: "0A000000-0000-4000-8000-000000000002")!, before = UUID(uuidString: "0A000000-0000-4000-8000-000000000003")!
        try write("[\(first), \(#"{"id": "0A000000-0000-4000-8000-000000000004", "place": {"variant": {"_0": "0A000000-0000-4000-8000-000000000005", "of": "0A000000-0000-4000-8000-000000000002"}}, "isSent": false}"#)]")
        service.sending = [offline]
        photos.start(for: owner)
        XCTAssertEqual(photos.waiting.map(\.place), [.cover(.recipe(recipe)), .cover(.variant(UUID(uuidString: "0A000000-0000-4000-8000-000000000005")!, of: recipe))])
        XCTAssertEqual(photos.waiting[0], WaitingPhoto(id: picture, place: .cover(.recipe(recipe)), replaces: before, isSent: true, problem: .otherChosen))
        await photos.waitForSending()
        XCTAssertFalse(store.has(PhotosModel.unreadFile))
    }

    /// Such as after going back to an older version: what it can't read is there for the next one.
    func testAListThatCantBeReadNeverErasesThePictures() async throws {
        for (list, whose) in [("[\(first), {\"id\": 7}]", nil), ("7", nil), ("[]", "7")] {
            try write(list, owner: whose)
            photos = model()
            photos.start(for: owner)
            await photos.waitForSending()
            XCTAssertEqual(files, ["Waiting/\(picture).jpg"], list)
            XCTAssertTrue(store.has(PhotosModel.unreadFile))
            photos.reset()
            await until { files.isEmpty }
            XCTAssertFalse(store.has(PhotosModel.unreadFile), "Signing out erases it")
        }
    }

    func testWhatCouldntBeReadComesBackOnceItCan() async throws {
        try write("[\(first)]")
        store.setAside(PhotosModel.file, as: PhotosModel.unreadFile)
        try store.save(Data(#"{"owner": {"user": "\#(owner.user)", "household": "\#(owner.household)"}, "photos": []}"#.utf8), as: PhotosModel.file)
        photos.start(for: owner)
        await photos.waitForSending()
        XCTAssertEqual(photos.waiting.map(\.id), [picture])
        XCTAssertFalse(store.has(PhotosModel.unreadFile))
        // It was sent since, so its picture is gone.
        photos.remove(picture)
        await until { files.isEmpty }
        try store.save(Data(#"{"owner": {"user": "\#(owner.user)", "household": "\#(owner.household)"}, "photos": [\#(first)]}"#.utf8), as: PhotosModel.unreadFile)
        photos = model()
        photos.start(for: owner)
        await photos.waitForSending()
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testWhatCouldntBeReadOfSomeoneElseGoes() async throws {
        try write("[\(first), 7]", owner: #"{"user": "\#(UUID())", "household": "\#(self.owner.household)"}"#)
        store.setAside(PhotosModel.file, as: PhotosModel.unreadFile)
        photos.start(for: owner)
        await photos.waitForSending()
        XCTAssertTrue(files.isEmpty)
        XCTAssertFalse(store.has(PhotosModel.unreadFile))
    }

    /// The app ended between the picture and its list.
    func testPicturesThatNoListNamesAreErased() async throws {
        try write("[]")
        photos.start(for: owner)
        await photos.waitForSending()
        XCTAssertTrue(files.isEmpty)
    }

    // MARK: Whose they are

    private func waitingOffline() async throws {
        service.sending = [offline]
        photos.start(for: owner)
        try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        await photos.waitForSending()
    }

    func testASessionThatEndsByItselfKeepsWhatWaitsForTheSamePerson() async throws {
        try await waitingOffline()
        photos.pause()
        XCTAssertTrue(photos.waiting.isEmpty)
        XCTAssertEqual(photos.unsent(of: owner.user), 1)
        XCTAssertEqual(photos.unsent(of: UUID()), 0)
        photos.start(for: owner)
        XCTAssertEqual(photos.waiting.count, 1)
        await photos.waitForSending()
    }

    func testAnotherPersonNeverGetsThem() async throws {
        try await waitingOffline()
        photos.pause()
        photos.start(for: PhotosModel.Owner(user: UUID(), household: owner.household))
        XCTAssertTrue(photos.waiting.isEmpty)
        await until { files.isEmpty }
        XCTAssertEqual(service.sent.count, 1)
    }

    func testSigningOutErasesEverythingAlsoWhatIsBeingLoaded() async throws {
        try await waitingOffline()
        let seen = UUID()
        service.pictures = [seen: TestPicture.small]
        _ = await photos.picture(seen, .small)
        XCTAssertEqual(files.count, 2)
        photos.reset()
        XCTAssertNil(photos.known(seen, .small))
        await until { files.isEmpty }
        XCTAssertEqual(photos.unsent(of: owner.user), 0)
        photos.start(for: owner)
        XCTAssertTrue(photos.waiting.isEmpty)
    }

    func testOneAddedWhileSigningOutIsNotKept() async throws {
        photos.start(for: owner)
        var isAdding = false
        let adding = Task {
            isAdding = true
            try await photos.addCover(TestPicture.small, at: soup, replaces: nil)
        }
        await until { isAdding }
        photos.reset()
        try await adding.value
        XCTAssertTrue(photos.waiting.isEmpty)
        await until { files.isEmpty }
    }

    func testAPictureThatArrivesAfterSigningOutIsNotKept() async throws {
        let gate = Gate(), id = UUID()
        service.whileLoading = { await gate.wait() }
        service.pictures = [id: TestPicture.small]
        photos.start(for: owner)
        let loading = Task { await photos.picture(id, .small) }
        await until { !service.calls.isEmpty }
        photos.reset()
        gate.open()
        let picture = await loading.value
        XCTAssertNil(picture)
        XCTAssertNil(photos.known(id, .small))
        XCTAssertTrue(files.isEmpty)
    }

    // MARK: Pictures

    func testAPictureIsLoadedOnceAndSeenWithoutInternet() async {
        let id = UUID()
        service.pictures = [id: TestPicture.small]
        photos.start(for: owner)
        async let one = photos.picture(id, .small)
        async let two = photos.picture(id, .small)
        let both = await [one, two]
        XCTAssertEqual(both.compactMap(\.self).count, 2)
        XCTAssertEqual(service.calls, [.picture(id, .small)])
        service.pictureError = offline
        photos = model()
        photos.start(for: owner)
        let picture = await photos.picture(id, .small)
        XCTAssertNotNil(picture)
        let never = await photos.picture(UUID(), .small)
        XCTAssertNil(never)
    }

    func testOnlySomeAreLoadedAtOnceAndThoseThatScrolledAwayNotAtAll() async throws {
        let gate = Gate(), ids = (0..<5).map { _ in UUID() }
        service.whileLoading = { await gate.wait() }
        service.pictures = Dictionary(uniqueKeysWithValues: ids.map { ($0, TestPicture.small) })
        photos = PhotosModel(service: service, store: store, loadsAtOnce: 2)
        photos.start(for: owner)
        let loads = Dictionary(uniqueKeysWithValues: ids.map { id in (id, Task { await photos.picture(id, .small) }) })
        await until { service.calls.count == 2 }
        for _ in 0..<50 { await Task.yield() }
        // Which two are first isn't certain.
        let rest = ids.filter { !service.calls.contains(.picture($0, .small)) }
        guard rest.count == 3 else {
            gate.open()
            return XCTFail("\(5 - rest.count) at once")
        }
        // Two views show the second one of the rest, and only one of them goes.
        let other = Task { await photos.picture(rest[1], .small) }
        for _ in 0..<50 { await Task.yield() }
        loads[rest[0]]?.cancel()
        loads[rest[1]]?.cancel()
        // The one that nobody waits for any more is given up before there is a place for it.
        var isGivenUp = false
        Task { isGivenUp = await loads[rest[0]]?.value == nil }
        await until { isGivenUp }
        XCTAssertEqual(service.calls.count, 2)
        gate.open()
        let shown = await other.value, last = await loads[rest[2]]?.value
        XCTAssertNotNil(shown)
        XCTAssertNotNil(last ?? nil)
        XCTAssertEqual(service.mostLoadsAtOnce, 2)
        XCTAssertFalse(service.calls.contains(.picture(rest[0], .small)))
        // It can be loaded again.
        let again = await photos.picture(rest[0], .small)
        XCTAssertNotNil(again)
    }

    func testAPictureThatFailedIsTriedAgainWhileItShows() async {
        let id = UUID()
        service.pictureError = APIError.later(nil)
        photos.start(for: owner)
        let loading = Task { await photos.picture(id, .small, waits: [.milliseconds(20), .milliseconds(20)]) }
        await until { service.calls.count == 1 }
        service.pictures = [id: TestPicture.small]
        service.pictureError = nil
        let picture = await loading.value
        XCTAssertNotNil(picture)
    }

    func testThoseSeenLongestAgoMakeRoom() async throws {
        let ids = (0..<3).map { _ in UUID() }
        service.pictures = Dictionary(uniqueKeysWithValues: ids.map { ($0, TestPicture.small) })
        photos = model(seenLimit: TestPicture.small.count * 2)
        photos.start(for: owner)
        for id in ids {
            _ = await photos.picture(id, .full)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(files, ids[1...].map { "Seen/\($0).jpg" }.sorted())
    }

    func testPhotosThatSomeoneDeletedGoFromThePhone() async throws {
        let ids = [UUID(), UUID()]
        service.pictures = Dictionary(uniqueKeysWithValues: ids.map { ($0, TestPicture.small) })
        photos.start(for: owner)
        for id in ids { _ = await photos.picture(id, .small) }
        await photos.keepOnly([ids[0]])
        XCTAssertEqual(files, ["Seen/\(ids[0])-small.jpg"])
    }
}

@MainActor
final class CoverTests: XCTestCase {
    private let service = FakeRecipeService()
    private lazy var recipes = RecipesModel(service: service)
    private lazy var photos = PhotosModel(service: FakePhotoService(), store: PhoneStore(folder: .temporaryDirectory.appending(path: "covers-\(UUID().uuidString)")))
    private let cover = UUID(), own = UUID(), step = UUID()

    /// "Original" shows the recipe's photo, "No eggs" its own, which is also on a step of it.
    private func loaded() async -> Recipe {
        var recipe = FakeRecipeService.recipe("Soup"), variant = FakeRecipeService.variant("No eggs")
        recipe.coverPhoto = cover
        variant.coverPhoto = own
        variant.current.photos = [StepPhoto(id: own, step: 1), StepPhoto(id: step, step: nil)]
        recipe.variants.append(variant)
        service.saved = [recipe]
        await recipes.load()
        return recipe
    }

    func testAVariantShowsItsOwnElseTheRecipes() async {
        let recipe = await loaded()
        XCTAssertEqual(photos.cover(of: recipe, recipe.variants[0]), cover)
        XCTAssertEqual(photos.cover(of: recipe, recipe.variants[1]), own)
        XCTAssertEqual(CoverTarget(recipe, recipe.variants[1], photos).shownPlace, .variant(recipe.variants[1].id, of: recipe.id))
        XCTAssertFalse(CoverTarget(recipe, recipe.variants[1], photos).isChoice)
        XCTAssertTrue(CoverTarget(recipe, recipe.variants[0], photos).isChoice)
    }

    /// What someone changes while the camera is open isn't what this person saw.
    func testATargetRemembersWhatWasThere() async {
        let recipe = await loaded(), variant = recipe.variants[1]
        let target = CoverTarget(recipe, variant, photos)
        XCTAssertEqual(target.seen(at: .recipe(recipe.id)), SeenCover(replaces: cover))
        XCTAssertEqual(target.seen(at: target.variantPlace), SeenCover(replaces: own))
    }

    func testARecipeOrVariantThatIsThere() async {
        let recipe = await loaded()
        XCTAssertTrue(recipes.has(.recipe(recipe.id)))
        XCTAssertTrue(recipes.has(.variant(recipe.variants[1].id, of: recipe.id)))
        XCTAssertFalse(recipes.has(.variant(UUID(), of: recipe.id)))
        XCTAssertFalse(recipes.has(.recipe(UUID())))
    }

    /// Turning the phone or a call makes the screen another size.
    func testTheSamePartStaysInTheFrame() {
        let view = CropView(aspect: 4 / 3)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        view.show(TestPicture.draw(800, 600))
        view.layoutIfNeeded()
        view.zoomScale = view.minimumZoomScale * 2
        view.contentOffset = CGPoint(x: view.contentOffset.x + 40, y: view.contentOffset.y + 30)
        let before = view.crop
        XCTAssertEqual(before.width, 0.5, accuracy: 0.01)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        view.layoutIfNeeded()
        for (now, was) in [(view.crop.minX, before.minX), (view.crop.minY, before.minY), (view.crop.width, before.width)] {
            XCTAssertEqual(now, was, accuracy: 0.01)
        }
    }

    func testItSaysWhenAPhotoIsDeletedOnceReplaced() async {
        let recipe = await loaded(), variant = CoverPlace.variant(recipe.variants[1].id, of: recipe.id)
        XCTAssertNotNil(CoverText.replacing(at: .recipe(recipe.id), in: recipes))
        XCTAssertNil(CoverText.replacing(at: variant, in: recipes), "It is on a step too")
        XCTAssertNil(CoverText.replacing(at: .variant(recipe.variants[0].id, of: recipe.id), in: recipes), "It has none of its own")
    }

    func testPhotosThatGoWithAVariant() async {
        var recipe = await loaded()
        XCTAssertEqual(recipes.photosOnly(in: recipe.variants[1], of: recipe.id), 2)
        XCTAssertEqual(recipes.photosOnly(in: recipe.variants[0], of: recipe.id), 0)
        recipe.variants[0].current.photos = [StepPhoto(id: step, step: 1)]
        recipe.coverPhoto = own
        service.saved = [recipe]
        await recipes.load()
        XCTAssertEqual(recipes.photosOnly(in: recipe.variants[1], of: recipe.id), 0)
    }

    func testANewCoverShowsBeforeTheListIsReadAgain() async {
        let recipe = await loaded(), new = UUID(), variant = CoverPlace.variant(recipe.variants[1].id, of: recipe.id)
        recipes.show(coverPhoto: new, at: .recipe(recipe.id))
        recipes.show(coverPhoto: nil, at: variant)
        XCTAssertEqual(recipes.coverPhoto(at: .recipe(recipe.id)), new)
        XCTAssertNil(recipes.coverPhoto(at: variant))
        XCTAssertEqual(recipes.photos, [new, own, step])
    }
}

@MainActor
final class StepPhotoTests: XCTestCase {
    private let service = FakeRecipeService(), photoService = FakePhotoService()
    private lazy var recipes = RecipesModel(service: service)
    private lazy var photos = PhotosModel(service: photoService, store: PhoneStore(folder: .temporaryDirectory.appending(path: "steps-\(UUID().uuidString)")))
    private let one = UUID(), two = UUID()

    /// "Original" and "No eggs" show the same photo on their first step.
    private func loaded(_ steps: [String] = ["Mix.", "Bake."]) async -> Recipe {
        var recipe = FakeRecipeService.recipe("Pie")
        recipe.variants = ["Original", "No eggs"].map { name in
            var variant = FakeRecipeService.variant(name)
            variant.current = version(steps, [StepPhoto(id: one, step: 1)])
            return variant
        }
        service.saved = [recipe]
        await recipes.load()
        return recipe
    }

    private func version(_ steps: [String], _ photos: [StepPhoto], number: Int = 1) -> RecipeVersion {
        let content = RecipeContent(servings: 2, totalMinutes: 50, ingredients: [], steps: steps)
        var version = RecipeVersion(id: UUID(), number: number, content: content, createdBy: nil, createdAt: Date())
        version.photos = photos
        return version
    }

    func testAWaitingPhotoFollowsItsStep() async {
        let recipe = await loaded(), place = StepPlace(2, of: recipe.variants[0], in: recipe.id)
        XCTAssertEqual(place.step(in: recipe.variants[0].current), 2)
        XCTAssertEqual(place.step(in: version(["Bake.", "Mix."], [])), 1)
        XCTAssertNil(place.step(in: version(["Mix.", "Fry."], [])))
        XCTAssertNil(place.step(in: version(["Bake.", "Bake."], [])), "Nobody can say which")
    }

    private func cook(_ recipe: Recipe, variant: Int = 0) -> Cooking {
        let version = recipe.variants[variant].current
        return Cooking(
            user: UUID(), household: UUID(), recipe: recipe.id, variant: recipe.variants[variant].id, version: version.id, title: recipe.title,
            content: version.content, times: nil, servings: 2, now: Date())
    }

    func testCookingShowsThePhotosOfItsStep() async throws {
        let recipe = await loaded(), cooking = cook(recipe)
        XCTAssertEqual(CookingPhotos(cooking, step: 0, recipes)?.items(photos).map(\.id), [one])
        let second = try XCTUnwrap(CookingPhotos(cooking, step: 1, recipes))
        XCTAssertTrue(second.items(photos).isEmpty)
        XCTAssertEqual(second.free(photos), StepPlace(2, of: recipe.variants[0], in: recipe.id))
        XCTAssertNil(CookingPhotos(cooking, step: 2, recipes))
    }

    func testCookingShowsThePhotosOfItsVariant() async {
        var recipe = await loaded()
        recipe.variants[1].current = version(["Mix.", "Bake."], [StepPhoto(id: two, step: 1)])
        service.saved = [recipe]
        await recipes.load()
        XCTAssertEqual(CookingPhotos(cook(recipe, variant: 1), step: 0, recipes)?.items(photos).map(\.id), [two])
    }

    /// Someone changes the recipe while it is being cooked.
    func testCookingFindsItsStepInANewerVersion() async throws {
        var recipe = await loaded()
        let cooking = cook(recipe)
        recipe.variants[0].current = version(["Heat.", "Mix."], [StepPhoto(id: two, step: 1), StepPhoto(id: one, step: 2)], number: 2)
        service.saved = [recipe]
        await recipes.load()
        let mix = try XCTUnwrap(CookingPhotos(cooking, step: 0, recipes))
        XCTAssertEqual(mix.items(photos).map(\.id), [one])
        // The server follows the step from the version that is being cooked.
        XCTAssertEqual(mix.free(photos)?.version, cooking.version)
        XCTAssertEqual(mix.free(photos)?.step, 1)
        XCTAssertNil(CookingPhotos(cooking, step: 1, recipes), "Nobody bakes any more")

        // One taken now shows at that step at once.
        photoService.sending = [URLError(.notConnectedToInternet)]
        photos.start(for: PhotosModel.Owner(user: UUID(), household: UUID()))
        try await photos.add(TestPicture.small, to: mix.place)
        await photos.waitForSending()
        XCTAssertEqual(mix.items(photos).count, 2)

        recipe.variants.removeFirst()
        service.saved = [recipe]
        await recipes.load()
        XCTAssertNil(CookingPhotos(cooking, step: 0, recipes), "The variant was deleted")
    }

    func testAFullStepHasNoCameraInCookingMode() async throws {
        var recipe = await loaded()
        let cooking = cook(recipe)
        recipe.variants[0].current.photos = (0..<5).map { _ in StepPhoto(id: UUID(), step: 1) }
        service.saved = [recipe]
        await recipes.load()
        let full = try XCTUnwrap(CookingPhotos(cooking, step: 0, recipes))
        XCTAssertEqual(full.items(photos).count, 5)
        XCTAssertNil(full.free(photos))
        XCTAssertNotNil(CookingPhotos(cooking, step: 1, recipes)?.free(photos))
    }

    /// Ana's question is open, and Mihai deletes or moves that photo.
    func testAQuestionStaysAboutItsPhoto() {
        var viewing = PhotoViewing(shown: one)
        viewing.ask(.delete)
        XCTAssertTrue(viewing.changed(from: [one, two], to: [one]), "Another one")
        XCTAssertEqual(viewing.question?.photo, one)
        XCTAssertTrue(viewing.changed(from: [one, two], to: [two]))
        XCTAssertEqual(viewing.shown, two)
        XCTAssertNil(viewing.question, "Her tap would delete the next one")
        viewing.ask(.caption)
        viewing.shown = one
        XCTAssertEqual(viewing.question?.photo, two)
        XCTAssertFalse(viewing.changed(from: [two], to: []))
        XCTAssertNil(viewing.question)
    }

    /// The recipe changes while the camera is open.
    func testAPhotoGoesToTheStepTheCameraWasOpenedFor() async throws {
        var recipe = await loaded()
        photoService.sending = [URLError(.notConnectedToInternet)]
        photos.start(for: PhotosModel.Owner(user: UUID(), household: UUID()))
        let taking = StepTaking(source: .camera, place: StepPlace(2, of: recipe.variants[0], in: recipe.id)), before = recipe.variants[0].current.id
        recipe.variants[0].current = version(["Heat.", "Mix.", "Bake."], [], number: 2)
        let problem = await photos.addStepPhoto(TestPicture.small, to: taking.place)
        XCTAssertNil(problem)
        XCTAssertEqual(photos.waiting.first?.step?.version, before)
        XCTAssertEqual(RecipePhotos(recipe, recipe.variants[0]).items(on: 3, photos).count, 1)
        XCTAssertTrue(RecipePhotos(recipe, recipe.variants[0]).items(on: 2, photos).isEmpty)
        await photos.waitForSending()
    }

    func testTheCoverQuestionSaysWithWhichAnswerAPhotoGoes() async {
        let recipe = await loaded()
        recipes.show(coverPhoto: two, at: .recipe(recipe.id))
        let both = CoverText.replacing(CoverTarget(recipes.recipes[0], recipes.recipes[0].variants[0], photos), in: recipes)
        XCTAssertNotNil(both)
        // Its own goes whatever is answered.
        recipes.show(coverPhoto: UUID(), at: .variant(recipe.variants[0].id, of: recipe.id))
        let own = CoverText.replacing(CoverTarget(recipes.recipes[0], recipes.recipes[0].variants[0], photos), in: recipes)
        XCTAssertNotNil(own)
        XCTAssertNotEqual(own, both)
    }

    func testAStepTakesFivePhotosAndAVariantSixtyWithThoseThatWait() async throws {
        var recipe = await loaded()
        photoService.sending = [URLError(.notConnectedToInternet)]
        photos.start(for: PhotosModel.Owner(user: UUID(), household: UUID()))
        recipe.variants[0].current.photos = (0..<4).map { _ in StepPhoto(id: UUID(), step: 1) }
        XCTAssertTrue(RecipePhotos(recipe, recipe.variants[0]).hasRoom(on: 1, photos))
        try await photos.add(TestPicture.small, to: StepPlace(1, of: recipe.variants[0], in: recipe.id))
        await photos.waitForSending()
        let all = RecipePhotos(recipe, recipe.variants[0])
        XCTAssertEqual(all.items(on: 1, photos).count, 5)
        XCTAssertFalse(all.hasRoom(on: 1, photos))
        XCTAssertTrue(all.hasRoom(on: 2, photos))
        recipe.variants[0].current.photos = (0..<59).map { _ in StepPhoto(id: UUID(), step: nil) }
        XCTAssertFalse(RecipePhotos(recipe, recipe.variants[0]).hasRoom(on: 2, photos))
        XCTAssertTrue(RecipePhotos(recipe, recipe.variants[0], inHistory: recipe.variants[0].current).items(on: 1, photos).isEmpty, "The history has only what was there")
    }

    func testTheAnswerForAnOlderVersionIsntShownOnTheNewOne() async {
        let recipe = await loaded(), variant = recipe.variants[0]
        XCTAssertFalse(recipes.show(VariantPhotos(version: UUID(), photos: [], cover: nil), on: variant.id))
        XCTAssertEqual(recipes.recipes[0].variants[0].current.photos.map(\.id), [one])
        XCTAssertTrue(recipes.show(VariantPhotos(version: variant.current.id, photos: [StepPhoto(id: two, step: 2)], cover: two), on: variant.id))
        XCTAssertEqual(recipes.recipes[0].variants[0].current.photos.map(\.id), [two])
        XCTAssertEqual(recipes.recipes[0].variants[0].coverPhoto, two)
        XCTAssertEqual(recipes.recipes[0].variants[1].current.photos.map(\.id), [one])
    }

    func testADeletedPhotoGoesEverywhereAndACaptionToo() async {
        let recipe = await loaded()
        recipes.show(coverPhoto: one, at: .recipe(recipe.id))
        recipes.show(caption: "This brown", of: one)
        XCTAssertEqual(recipes.recipes[0].variants.map(\.current.photos[0].caption), ["This brown", "This brown"])
        recipes.forget(photo: one)
        XCTAssertTrue(recipes.photos.isEmpty)
    }

    func testTheQuestionSaysWhereElseItIs() async {
        let recipe = await loaded(), all = RecipePhotos(recipe, recipe.variants[1])
        XCTAssertEqual(StepPhotoText.elsewhere(one, all, recipes), ["Original"])
        XCTAssertTrue(StepPhotoText.deleting(one, all, recipes).contains("Original"))
        recipes.show(coverPhoto: one, at: .recipe(recipe.id))
        XCTAssertEqual(StepPhotoText.elsewhere(one, all, recipes).count, 2)
        // Its own cover goes with it, so that isn't elsewhere, but it is said.
        _ = recipes.show(VariantPhotos(version: recipe.variants[1].current.id, photos: [StepPhoto(id: two, step: 1)], cover: two), on: recipe.variants[1].id)
        XCTAssertTrue(StepPhotoText.elsewhere(two, all, recipes).isEmpty)
        XCTAssertNotEqual(StepPhotoText.deleting(two, all, recipes), StepPhotoText.deleting(UUID(), all, recipes))
    }

    func testItSaysHowManyPhotosLostTheirStep() async throws {
        let recipe = await loaded(), variant = recipe.variants[0]
        let after = version(["Fry."], [StepPhoto(id: one, step: nil), StepPhoto(id: two, step: nil)], number: 2)
        service.edits = [.success(RecipeEditResult(version: after, highlights: RecipeHighlights(ingredients: [], steps: [0]), eaters: [], checks: []))]
        recipes.change(recipe.id, variant, text: "in a pan")
        await recipes.waitForJobs()
        let now = recipes.recipes[0].variants[0]
        XCTAssertEqual(now.current.id, after.id)
        XCTAssertEqual(recipes.photosWithoutStep(in: now, of: recipe.id), 1, "The other one had none before")
        XCTAssertEqual(recipes.photosWithoutStep(in: recipe.variants[1], of: recipe.id), 0)
    }
}

final class PhotoServiceTests: XCTestCase {
    private let server = FakeServer()
    private var service: APIPhotoService { APIPhotoService(client: server.client) }
    private let id = UUID(uuidString: "0A000000-0000-4000-8000-000000000001")!

    func testAPhotoIsSentAsItIs() async throws {
        server.replies = [.json(200, #"{"id": "\#(id)", "kind": "recipe", "width": 40, "height": 30}"#)]
        try await service.send(TestPicture.small, id: id)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.line, "POST /v1/photos")
        XCTAssertEqual(request.query, "id=0a000000-0000-4000-8000-000000000001&kind=recipe")
        XCTAssertEqual(request.body, TestPicture.small)
        XCTAssertGreaterThan(request.wait, 120, "The server gives it 2 minutes")
    }

    func testTheSizeOfAPicture() async throws {
        server.replies = [.json(200, "small", ["Content-Type": "image/jpeg"]), .json(200, "full", ["Content-Type": "image/jpeg"]), .json(200, "sign in", ["Content-Type": "text/html"])]
        let small = try await service.photo(id, .small), full = try await service.photo(id, .full)
        XCTAssertEqual([small, full].map { String(decoding: $0, as: UTF8.self) }, ["small", "full"])
        XCTAssertEqual(server.requests.map(\.query), ["size=small", nil])
        let error = await thrown { _ = try await self.service.photo(self.id, .full) }
        XCTAssertEqual(error as? APIError, .unreadable, "From a hotel's network")
    }

    /// Null says that nobody had a cover there, or that there shall be none.
    func testNullsAreSent() async throws {
        server.replies = [.json(200, #"{"id": "\#(id)", "cover_photo_id": null}"#)]
        try await service.setCover(id, at: .recipe(id), replaces: nil)
        try await service.setCover(nil, at: .variant(id, of: UUID()), replaces: id)
        XCTAssertEqual(server.requests.map(\.line), ["PATCH /v1/recipes/\(id)", "PATCH /v1/variants/\(id)"])
        XCTAssertEqual(server.requests[0].json, ["cover_photo_id": id.uuidString, "replaces": NSNull()])
        XCTAssertEqual(server.requests[1].json, ["cover_photo_id": NSNull(), "replaces": id.uuidString])
    }

    func testRecipesComeWithTheirPhotos() async throws {
        let own = UUID(), step = UUID()
        server.replies = [.json(200, """
            {"recipes": [{"id": "\(UUID())", "title": "Soup", "cover_colour": 2, "cover_photo_id": "\(id)", "variants": [
              {"id": "\(UUID())", "name": "Original", "is_favourite": false, "cover_photo_id": null, "current": \(Self.version("null"))},
              {"id": "\(UUID())", "name": "No eggs", "is_favourite": false, "cover_photo_id": "\(own)", "current": \(Self.version("""
                [{"id": "\(step)", "step": 1, "caption": "This brown", "width": 40, "height": 30, "created_by": null, "created_at": "2026-12-31T10:00:00Z"},
                 {"id": "\(own)", "step": null, "caption": null, "width": 40, "height": 30, "created_by": null, "created_at": "2026-12-31T10:00:00Z"}]
                """))}]}]}
            """)]
        let recipe = try await APIRecipeService(client: server.client).recipes()[0]
        XCTAssertEqual(recipe.coverPhoto, id)
        XCTAssertEqual(recipe.variants.map(\.coverPhoto), [nil, own])
        let photos = recipe.variants.map(\.current.photos)
        XCTAssertEqual(photos.map { $0.map(\.id) }, [[], [step, own]])
        XCTAssertEqual(photos[1].map(\.step), [1, nil])
        XCTAssertEqual(photos[1].map(\.caption), ["This brown", nil])
        XCTAssertNotNil(photos[1][0].createdAt)
    }

    /// Null is Other photos, and no caption: left out, the server refuses it.
    func testStepPhotos() async throws {
        let variant = FakeRecipeService.variant("No eggs"), place = StepPlace(1, of: variant, in: UUID())
        let answer = FakeServer.Reply.json(200, """
            {"version_id": "\(variant.current.id)", "cover_photo_id": null, "photos": [
              {"id": "\(id)", "step": 1, "caption": null, "width": 40, "height": 30, "created_by": null, "created_at": "2026-12-31T10:00:00Z"}]}
            """)
        server.replies = [answer, answer, answer, .json(200, #"{"id": "\#(id)", "caption": null}"#), .json(204, "")]
        let photos = try await service.add(id, to: place, caption: "This brown")
        XCTAssertEqual(photos.version, variant.current.id)
        XCTAssertEqual(photos.photos.map(\.step), [1])
        _ = try await service.move(id, in: variant.id, version: place.version, to: nil)
        _ = try await service.takeOff(id, from: variant.id)
        try await service.setCaption(nil, of: id)
        try await service.delete(id)
        XCTAssertEqual(server.requests.map(\.line), [
            "POST /v1/variants/\(variant.id)/photos", "POST /v1/variants/\(variant.id)/photos/move", "POST /v1/variants/\(variant.id)/photos/remove",
            "PATCH /v1/photos/\(id)", "DELETE /v1/photos/\(id)",
        ])
        XCTAssertEqual(server.requests[0].json, ["photo_id": id.uuidString, "version_id": place.version.uuidString, "step": 1, "caption": "This brown"])
        XCTAssertEqual(server.requests[1].json, ["photo_id": id.uuidString, "version_id": place.version.uuidString, "step": NSNull()])
        XCTAssertEqual(server.requests[2].json, ["photo_id": id.uuidString])
        XCTAssertEqual(server.requests[3].json, ["caption": NSNull()])
    }

    private static func version(_ photos: String) -> String {
        """
        {"id": "\(UUID())", "number": 1, "content": {"servings": 2, "total_minutes": 10, "ingredients": [], "steps": ["Stir."]},
         "created_by": null, "created_at": "2026-12-31T10:00:00Z", "checks": [], "photos": \(photos)}
        """
    }

    func testNoRoomIsForLater() async {
        server.replies = [.problem(507, "no_space")]
        let error = await thrown { try await self.service.send(TestPicture.small, id: self.id) }
        XCTAssertEqual(error as? APIError, .later(.noSpace))
    }
}
