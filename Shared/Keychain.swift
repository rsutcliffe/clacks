import Foundation
import Security

/// Small secrets, kept on this device only: not in backups that move to another device, and not in iCloud.
enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "The Keychain refused. \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")" }
    }

    /// `shared` items are also read by the Files extension, through the app group.
    private static func query(_ account: String, _ shared: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "farside", kSecAttrAccount: account]
        if shared {
            query[kSecAttrService] = "farside.shared"
            query[kSecAttrAccessGroup] = "group.com.richardsutcliffe.farside"
        }
        return query
    }

    /// `nil` when there is no such item. A refusal throws, so it is never mistaken for nothing saved.
    static func read(_ account: String, shared: Bool = false) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(account, shared).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return result as? Data
    }

    /// `nil` removes the item.
    static func write(_ data: Data?, _ account: String, shared: Bool = false) throws {
        guard let data else { SecItemDelete(query(account, shared) as CFDictionary); return }
        let attributes: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query(account, shared) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(account, shared).merging(attributes) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
