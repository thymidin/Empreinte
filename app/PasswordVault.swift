//
//  PasswordVault.swift
//  Empreinte
//
//  The Mac password, kept only in the login keychain. macOS lets no other app read it without asking.
//

import Foundation
import OpenDirectory
import Security

nonisolated enum PasswordVault {
    nonisolated enum VaultError: LocalizedError {
        case notFound
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .notFound:
                return L("Aucun mot de passe enregistré.", "No password stored.")
            case .keychain(let status):
                let text = SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
                return L("Trousseau : \(text)", "Keychain: \(text)")
            }
        }
    }

    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.github.thymidin.empreinte",
        kSecAttrAccount as String: "mac-password",
    ]

    /// Asks for no secret, so it never shows a keychain window.
    static func hasPassword() -> Bool {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func read() throws -> Data {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw VaultError.notFound }
        guard status == errSecSuccess, let data = result as? Data else { throw VaultError.keychain(status) }
        return data
    }

    /// Replaces the item instead of updating it: a new item belongs to the running version of the app, which macOS then
    /// lets in without asking.
    static func save(_ password: String) throws {
        delete()
        var query = item
        query[kSecValueData as String] = Data(password.utf8)
        query[kSecAttrLabel as String] = "Empreinte"
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    static func delete() {
        SecItemDelete(item as CFDictionary)
    }

    /// Whether this is the password of the current account; nil if macOS could not tell. Catches a typing mistake before it
    /// is typed into the lock screen.
    static func isCorrect(_ password: String) -> Bool? {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil) else {
            return nil
        }
        do {
            try record.verifyPassword(password)
            return true
        } catch {
            return false
        }
    }
}
