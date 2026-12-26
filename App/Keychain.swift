import Foundation
import Security

/// Mail passwords live only in the iPhone's Keychain, never in a file or a backup to another device.
enum Keychain {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.mailtasks.mail", kSecAttrAccount as String: id.uuidString]
    }

    static func save(_ password: String, for id: UUID) throws {
        SecItemDelete(query(id) as CFDictionary)
        var q = query(id)
        q[kSecValueData as String] = Data(password.utf8)
        // Readable after the first unlock, so that background checks work while the phone is locked.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func password(for id: UUID) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "The iPhone could not store the password safely (code \(status)), so the account was not added." }
}
