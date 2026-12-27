import Foundation
import Security

/// Holds the connection. Readable after the first unlock so background sync works, and never leaves this device in a backup.
enum Keychain {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.emmajsadams.navi", kSecAttrAccount: "connection"]

    static func load() -> Connection? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Connection.self, from: data)
    }
    static func save(_ connection: Connection) throws {
        guard clear() else { throw NaviError.rejected(stuck) }
        let item = query.merging([kSecValueData: try JSONEncoder().encode(connection), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NaviError.unexpected("keychain \(status)") }
    }
    /// False if a saved token is still there. A Mac refuses to remove one saved by an older build that was signed only for that Mac.
    static func clear() -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary)) }
    #if os(macOS)
    static let stuck = "An older token is still in this Mac's Keychain, and macOS won't let this copy of Navi remove it. In Keychain Access, delete the item named com.emmajsadams.navi."
    #else
    static let stuck = "The access token couldn't be removed from this device. Restart it and try again."
    #endif
}
