//
//  SudoPrompt.swift
//  Empreinte
//
//  Shows a window while sudo waits for a finger in a terminal.
//
//  The sudo module, which runs as root, reads the finger and decides on its own. It only announces what happens through
//  Darwin notifications, which any program could imitate: they may draw a window, never approve anything.
//

import AppKit

final class SudoPrompt {
    static let shared = SudoPrompt()

    /// Followed by the event. Same names as in pam_empreinte.c.
    private nonisolated static let prefix = "io.github.thymidin.empreinte.sudo.\(getuid())."
    private static let events = ["opening", "waiting", "wrong", "unclear", "accepted", "ended"]

    private var hasStarted = false
    /// Told when sudo needs the reader.
    var onReaderNeeded: ((TimeInterval) -> Void)?
    private var silenceTask: Task<Void, Never>?
    /// The module may announce itself once more before it notices the button.
    private var dismissal = Date.distantPast

    private init() {}

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        for event in Self.events {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                { _, _, name, _, _ in
                    guard let name else { return }
                    let text = name.rawValue as String
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { SudoPrompt.shared.received(text) }
                    }
                },
                (Self.prefix + event) as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    /// The button in the window: sudo then asks for the password in the terminal.
    func usePassword() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName((Self.prefix + "password") as CFString), nil, nil, true)
        dismissal = Date()
        FingerprintIndicator.shared.hide(.sudo)
    }

    func received(_ name: String) {
        let indicator = FingerprintIndicator.shared
        switch name.dropFirst(Self.prefix.count) {
        case "opening":
            onReaderNeeded?(4)
        case "waiting":
            onReaderNeeded?(3)
            // The lock screen and password windows come first.
            guard indicator.isEnabled, indicator.place == nil || indicator.place == .sudo,
                  !LockMonitor.isScreenActuallyLocked(), Date().timeIntervalSince(dismissal) > 1 else { return }
            if indicator.place == nil {
                EventLog.write("sudo: waiting")
                indicator.show(.sudo)
            }
            hideAfterSilence()
        case "wrong":
            guard indicator.place == .sudo else { return }
            EventLog.write("sudo: not recognised")
            indicator.update(.wrongFinger)
        case "unclear":
            guard indicator.place == .sudo else { return }
            indicator.update(.unclear)
        case "accepted":
            silenceTask?.cancel()
            guard indicator.place == .sudo else { return }
            EventLog.write("sudo: accepted")
            indicator.update(.matched)
            indicator.finish()
        case "ended":
            silenceTask?.cancel()
            guard indicator.place == .sudo else { return }
            // Let the last refusal be seen.
            if indicator.phase == .wrongFinger { indicator.finish() } else { indicator.hide(.sudo) }
        default:
            break
        }
    }

    /// sudo announces itself every second, so silence means that it was interrupted.
    private func hideAfterSilence() {
        silenceTask?.cancel()
        silenceTask = Task {
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            FingerprintIndicator.shared.hide(.sudo)
        }
    }
}
