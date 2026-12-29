import Foundation

/// Who is signed in on this phone, and the token that proves it.
struct Account: Codable, Equatable, Sendable {
    let token: String
    let userID: UUID
    let email: String?

    var user: AuthUser { AuthUser(id: userID, email: email) }
}

/// Where the account is kept between starts.
protocol AccountStore: Sendable {
    /// Nil when nobody is signed in. Throws when it can't be told yet.
    func read() throws -> Account?
    func write(_ account: Account?)
}

/// The signed-in session. It begins with a sign-in, and ends with a sign-out or when the server says it is over.
final class Session: @unchecked Sendable {
    private let store: any AccountStore
    private let lock = NSLock()
    private var account: Account?
    /// False until the stored account could be read.
    private var isKnown = false
    /// Called when the server says that this person is in no household any more.
    var onNoHousehold: (@Sendable () -> Void)? {
        get { lock.withLock { noHousehold } }
        set { lock.withLock { noHousehold = newValue } }
    }
    private var noHousehold: (@Sendable () -> Void)?
    private var listeners: [UUID: AsyncStream<AuthUser?>.Continuation] = [:]

    init(store: any AccountStore) {
        self.store = store
        restore()
    }

    var token: String? { lock.withLock { account?.token } }
    var userID: UUID? { lock.withLock { account?.userID } }

    /// The signed-in person first (nil for nobody), then every change.
    func users() -> AsyncStream<AuthUser?> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.withLock { _ = self.listeners.removeValue(forKey: id) }
            }
            let isKnown = lock.withLock {
                listeners[id] = continuation
                if self.isKnown { continuation.yield(account?.user) }
                return self.isKnown
            }
            if !isKnown { Task { await self.waitForStore() } }
        }
    }

    func begin(_ new: Account) { change(to: new) }

    /// The person signs out. Returns the token, so the server can be told.
    @discardableResult
    func end() -> String? {
        let token = token
        change(to: nil)
        return token
    }

    /// The server says that this token's session is over. One for an older token changes nothing.
    func end(token: String) {
        lock.withLock {
            guard account?.token == token else { return }
            set(nil)
        }
    }

    private func change(to new: Account?) { lock.withLock { set(new) } }

    /// Only with the lock.
    private func set(_ new: Account?) {
        isKnown = true
        account = new
        store.write(new)
        listeners.values.forEach { $0.yield(new?.user) }
    }

    /// False when the store can't tell yet.
    @discardableResult
    private func restore() -> Bool {
        lock.withLock {
            guard !isKnown else { return true }
            do { account = try store.read() } catch { return false }
            isKnown = true
            listeners.values.forEach { $0.yield(account?.user) }
            return true
        }
    }

    /// iOS can start the app before the phone was unlocked for the first time, when the Keychain is closed.
    private func waitForStore() async {
        while !restore(), !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
    }
}
