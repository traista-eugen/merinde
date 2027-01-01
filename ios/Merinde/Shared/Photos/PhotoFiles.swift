import CoreGraphics
import Foundation

/// The pictures on the phone: those that wait to be sent, and those seen before, for when there is no internet. In the
/// app's own folder, as iOS may empty the cache any time.
actor PhotoFiles {
    static let waitingFolder = "Waiting"
    private let waiting: PhoneStore
    private let seen: PhoneStore
    /// What the seen ones may take together.
    private let limit: Int

    init(_ store: PhoneStore, limit: Int = 200_000_000) {
        waiting = PhoneStore(folder: store.folder.appending(path: Self.waitingFolder, directoryHint: .isDirectory))
        seen = PhoneStore(folder: store.folder.appending(path: "Seen", directoryHint: .isDirectory))
        self.limit = limit
    }

    func keepWaiting(_ jpeg: Data, _ id: UUID) throws { try waiting.save(jpeg, as: Self.name(id, .full)) }
    func waiting(_ id: UUID) -> Data? { waiting.data(in: Self.name(id, .full)) }
    func eraseWaiting(_ id: UUID) { waiting.erase(Self.name(id, .full)) }

    /// Erases what no list names.
    func eraseWaiting(except ids: Set<UUID>) {
        let names = Set(ids.map { Self.name($0, .full) })
        let files = (try? FileManager.default.contentsOfDirectory(at: waiting.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !names.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    /// It is in its place now, and needn't be loaded to be seen.
    func moveToSeen(_ id: UUID) {
        guard let jpeg = waiting(id) else { return }
        keepSeen(jpeg, id, .full)
        if let small = PhotoJPEG.picture(from: jpeg, maxSide: PhotoSize.small.maxSide).flatMap({ PhotoJPEG.data($0) }) { keepSeen(small, id, .small) }
        eraseWaiting(id)
    }

    /// A picture of this size, decoded here and not while the screen scrolls.
    func picture(_ id: UUID, _ size: PhotoSize) -> CGImage? {
        let name = Self.name(id, size)
        guard let data = waiting(id) ?? seen.data(in: name) else { return nil }
        // Seen just now, so it goes last.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: seen.folder.appending(path: name).path)
        return PhotoJPEG.picture(from: data, maxSide: size.maxSide)
    }

    /// Best effort: without it, it is loaded again.
    func keepSeen(_ jpeg: Data, _ id: UUID, _ size: PhotoSize) {
        try? seen.save(jpeg, as: Self.name(id, size))
        makeRoom()
    }

    /// Erases seen photos that no recipe has any more: someone deleted them.
    func eraseSeen(except ids: Set<UUID>) {
        let names = Set(ids.flatMap { [Self.name($0, .small), Self.name($0, .full)] })
        for file in seenFiles() where !names.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    func eraseSeen(_ id: UUID) {
        seen.erase(Self.name(id, .small))
        seen.erase(Self.name(id, .full))
    }

    func eraseAll() {
        try? FileManager.default.removeItem(at: waiting.folder)
        try? FileManager.default.removeItem(at: seen.folder)
    }

    /// Those seen longest ago go first.
    private func makeRoom() {
        let files = seenFiles().compactMap { file -> (URL, size: Int, seen: Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        for file in files.sorted(by: { $0.seen < $1.seen }) where total > limit {
            try? FileManager.default.removeItem(at: file.0)
            total -= file.size
        }
    }

    private func seenFiles() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: seen.folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
    }

    private static func name(_ id: UUID, _ size: PhotoSize) -> String { size == .small ? "\(id)-small.jpg" : "\(id).jpg" }
}
