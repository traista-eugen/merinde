import Foundation
import Security

/// Keeps the account in the Keychain: on this iPhone only, and not in backups.
struct KeychainAccountStore: AccountStore {
    struct Failure: Error { let status: OSStatus }

    var service = "app.merinde.session"

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "account"]
    }

    func read() throws -> Account? {
        var query = item
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        switch status {
        case errSecSuccess: return (found as? Data).flatMap { try? JSONDecoder().decode(Account.self, from: $0) }
        // The phone hasn't been unlocked since it was switched on.
        case errSecInteractionNotAllowed: throw Failure(status: status)
        default: return nil
        }
    }

    func write(_ account: Account?) {
        SecItemDelete(item as CFDictionary)
        guard let account, let data = try? JSONEncoder().encode(account) else { return }
        var new = item
        new[kSecValueData] = data
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(new as CFDictionary, nil)
        // The person is signed in until the app is closed, and has to sign in again after that.
        if status != errSecSuccess { NSLog("Couldn't keep the session: %d", status) }
    }
}
