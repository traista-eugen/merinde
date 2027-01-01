import Foundation

/// Small files with what the app needs without internet. They are the person's own data: iOS keeps them
/// encrypted until the phone is first unlocked, they stay out of backups, and signing out erases them.
struct PhoneStore: Sendable {
    let folder: URL

    /// `name` keeps sample data apart from real data.
    init(name: String = "Offline") {
        folder = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    init(folder: URL) { self.folder = folder }

    /// Nil when there is nothing, or when a newer version of the app wrote it.
    func read<Value: Decodable>(_ type: Value.Type, from file: String) -> Value? {
        data(in: file).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func write(_ value: some Encodable, to file: String) {
        do {
            try save(JSONEncoder().encode(value), as: file)
        } catch {
            // The app works on without it, only not offline.
            assertionFailure("Couldn't write \(file): \(error)")
        }
    }

    func data(in file: String) -> Data? { try? Data(contentsOf: folder.appending(path: file)) }

    func save(_ data: Data, as file: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        try data.write(to: folder.appending(path: file), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: file).path) }

    /// Keeps a file under another name, unless there is one already.
    func setAside(_ file: String, as other: String) {
        try? FileManager.default.moveItem(at: folder.appending(path: file), to: folder.appending(path: other))
    }

    func erase(_ file: String) { try? FileManager.default.removeItem(at: folder.appending(path: file)) }
}
