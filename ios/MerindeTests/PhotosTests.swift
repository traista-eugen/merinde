import ImageIO
import XCTest
@testable import Merinde

/// Scripted stand-in for the server's photos.
final class FakePhotoService: PhotoService, @unchecked Sendable {
    enum Call: Equatable {
        case send(UUID)
        case cover(UUID?, CoverPlace, replaces: UUID?)
        case picture(UUID, PhotoSize)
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
        XCTAssertEqual(photos.waiting.map(\.place), [.recipe(recipe), .variant(UUID(uuidString: "0A000000-0000-4000-8000-000000000005")!, of: recipe)])
        XCTAssertEqual(photos.waiting[0], WaitingPhoto(id: picture, place: .recipe(recipe), replaces: before, isSent: true, problem: .otherChosen))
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
        XCTAssertEqual(recipe.variants.map(\.current.photos), [[], [StepPhoto(id: step, step: 1), StepPhoto(id: own, step: nil)]])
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
