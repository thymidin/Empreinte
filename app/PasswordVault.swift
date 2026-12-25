//
//  PasswordVault.swift
//  Empreinte
//
//  The Mac password, stored in the login keychain. macOS lets no other app read it without asking.
//
//  It is read once, while the session is unlocked, and then kept in this process: the keychain may ask for permission after
//  an update, and that window must never appear on the lock screen, where nobody can answer it.
//

import Foundation
import OpenDirectory
import Security
import os

nonisolated enum PasswordVault {
    nonisolated enum VaultError: LocalizedError {
        case notReady
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .notReady:
                return L("Mot de passe non disponible.", "Password not available.")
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

    private static let memory = OSAllocatedUnfairLock<Data?>(initialState: nil)

    /// Whether the password can be typed right now, without the keychain.
    static var isReady: Bool { memory.withLock { $0 != nil } }

    static func password() throws -> Data {
        guard let password = memory.withLock({ $0 }) else { throw VaultError.notReady }
        return password
    }

    /// Reads the keychain only if macOS lets this version of the app in without asking.
    static func openSilently() -> Bool {
        _ = SecKeychainSetUserInteractionAllowed(false)
        defer { _ = SecKeychainSetUserInteractionAllowed(true) }
        return open()
    }

    /// May show macOS's keychain window, and waits for the answer. Never call it while the screen is locked.
    static func openAsking() -> Bool { open() }

    private static func open() -> Bool {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let password = result as? Data else {
            EventLog.write("keychain: \(status)")
            return false
        }
        memory.withLock { $0 = password }
        return true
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
        let bytes = Data(password.utf8)
        memory.withLock { $0 = bytes }
    }

    /// After an update: keeps the password that the previous version sends on the standard input. False if macOS refused.
    static func adopt() -> Bool {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty, let password = String(data: data, encoding: .utf8) else { return true }
        _ = SecKeychainSetUserInteractionAllowed(false)
        return (try? save(password)) != nil
    }

    /// Before an update: the next version could not delete it. The password stays in the memory of the running app only.
    static func forget() -> Bool {
        _ = SecKeychainSetUserInteractionAllowed(false)
        let status = SecItemDelete(item as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func delete() {
        memory.withLock { $0 = nil }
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
