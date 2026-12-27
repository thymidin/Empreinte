//
//  PasswordTyper.swift
//  Empreinte
//
//  Types the stored password into the lock screen or into a macOS password window, and never two at a time.
//

import Foundation

final class PasswordTyper {
    static let shared = PasswordTyper()

    private var isTyping = false
    private var lastTypedAt: ContinuousClock.Instant?
    /// The session can still read "locked" for a moment after an unlock: a second round then would type into the desktop.
    private static let cooldown: Duration = .seconds(3)

    /// True right after Empreinte typed the password, so the unlock that follows is not the owner entering it.
    var didTypeRecently: Bool {
        guard let lastTypedAt else { return isTyping }
        return isTyping || ContinuousClock.now - lastTypedAt < .seconds(10)
    }

    func typeIntoLockScreen() async -> Bool {
        guard LockMonitor.isScreenActuallyLocked() else { return false }
        // Taken before anything else, so that an unlock in the meantime also counts.
        let lockGuard = LockScreenGuard.begin()
        return await typePassword(into: nil) { lockGuard.isStillLocked() }
    }

    /// The owner of the window is checked again here, and before every key the window must still have the keyboard.
    func typeIntoPrompt(_ pid: pid_t) async -> Bool {
        await typePassword(into: pid) {
            SystemPromptIdentity.secureInputPID() == pid && !LockMonitor.isScreenActuallyLocked()
        }
    }

    private func typePassword(into prompt: pid_t?, while canContinue: @escaping @Sendable () -> Bool) async -> Bool {
        guard KeystrokeInjector.isAccessibilityTrusted(), !isTyping else { return false }
        if let lastTypedAt, ContinuousClock.now - lastTypedAt < Self.cooldown { return false }

        isTyping = true
        defer {
            isTyping = false
            lastTypedAt = .now
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                if let prompt {
                    guard case .eligible = SystemPromptIdentity.evaluate(prompt) else {
                        throw KeystrokeError.lockScreenDismissed
                    }
                }
                var bytes = try PasswordVault.password()
                defer { bytes.resetBytes(in: 0..<bytes.count) }
                let start = ContinuousClock.now
                try KeystrokeInjector.typeAndReturn(bytes, promptPID: prompt, canContinue: canContinue)
                EventLog.write("password typed in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
            }.value
            return true
        } catch {
            EventLog.write("password not typed: \(error.localizedDescription)")
            return false
        }
    }
}
