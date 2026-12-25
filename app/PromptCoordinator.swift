//
//  PromptCoordinator.swift
//  Empreinte
//
//  Lets an enrolled finger answer macOS windows that ask for the Mac password (administrator approval, saved passwords in a
//  browser, the Passwords app). The reader is used only while such a window has the keyboard.
//

import Foundation

final class PromptCoordinator {
    private let lockScreen: LockScreenCoordinator

    private static let maxWrongFingers = 3

    private var pollTask: Task<Void, Never>?
    private var lastLoggedLine = ""
    private var isScanning = false
    /// Since the current password window appeared.
    private var wrongFingers = 0
    /// Owner of the focused password field, already refused: not checked again until another field gets the keyboard.
    private var refusedPID: pid_t?

    init(lockScreen: LockScreenCoordinator) {
        self.lockScreen = lockScreen
        preferencesChanged()
    }

    func preferencesChanged() {
        if Preferences.shared.answersPrompts { start() } else { stop() }
    }

    private func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500), tolerance: .milliseconds(150))
                guard let self, !Task.isCancelled else { return }
                // Almost always nil: one cheap call per tick while no password field has the keyboard.
                guard let pid = SystemPromptIdentity.secureInputPID() else {
                    self.lastLoggedLine = ""
                    self.refusedPID = nil
                    continue
                }
                if pid != self.refusedPID { await self.handlePrompt(pid) }
            }
        }
    }

    private func stop() {
        pollTask?.cancel()
        pollTask = nil
        if isScanning { FingerReader.shared.cancel() }
    }

    private var canListen: Bool {
        Preferences.shared.answersPrompts
            && !Task.isCancelled
            && !lockScreen.isPaused
            && !LockMonitor.isScreenActuallyLocked()
            && FingerprintPolicy.shared.blockReason == nil
    }

    private var isReady: Bool {
        !OtherApps.isGlanceRunning && PasswordVault.hasPassword() && !FingerReader.shared.fingers().isEmpty
    }

    /// Handles one password window until it closes, is answered, or refuses too many fingers.
    private func handlePrompt(_ pid: pid_t) async {
        guard canListen, isReady else { return }

        let verdict = await Task.detached(priority: .userInitiated) { SystemPromptIdentity.evaluate(pid) }.value
        guard case .eligible(let owner) = verdict else {
            if case .refused(let reason) = verdict {
                log("window ignored: \(reason)")
                if reason.hasPrefix(SystemPromptIdentity.passwordsApp) {
                    // Its window may still be opening, or lock itself later.
                    try? await Task.sleep(for: .seconds(1))
                } else {
                    refusedPID = pid
                }
            }
            return
        }
        log("window: listening: \(owner)")
        let indicator = FingerprintIndicator.shared
        indicator.show(.prompt(pid))
        defer { indicator.hide(.prompt(pid)) }

        wrongFingers = 0
        while SystemPromptIdentity.secureInputPID() == pid {
            if hasReachedLimit {
                log("window: too many wrong fingers")
                try? await Task.sleep(for: .milliseconds(900)) // let the last one be seen first
                indicator.update(.passwordRequired)
                await waitUntilPromptCloses(pid)
                return
            }
            guard canListen else { return }
            let result = await verifyWhilePromptIsOpen(pid)
            guard SystemPromptIdentity.secureInputPID() == pid else { return }
            if hasReachedLimit { continue }
            guard canListen else { return }

            switch result {
            case .matched:
                FingerprintPolicy.shared.recordMatch()
                indicator.update(.matched)
                let filled = await PasswordTyper.shared.typeIntoPrompt(pid)
                log(filled ? "window: filled: \(owner)" : "window: not filled: \(owner)")
                if filled { indicator.finish() } else { indicator.update(.passwordRequired) }
                try? await Task.sleep(for: .milliseconds(1500))
                return
            case .noMatch, .badRead:
                failed(result, pid)
                try? await Task.sleep(for: .milliseconds(200))
            case .timeout:
                try? await Task.sleep(for: .milliseconds(200))
            case .unavailable(let message):
                log("window: reader: \(message)")
                try? await Task.sleep(for: .seconds(1))
                return
            }
        }
    }

    private var hasReachedLimit: Bool {
        wrongFingers >= Self.maxWrongFingers || FingerprintPolicy.shared.blockReason != nil
    }

    private func failed(_ attempt: FingerResult, _ pid: pid_t) {
        guard canListen, !hasReachedLimit, SystemPromptIdentity.secureInputPID() == pid else { return }
        if case .noMatch = attempt {
            EventLog.write("window: not recognised")
            FingerprintPolicy.shared.recordFailure()
            wrongFingers += 1
            FingerprintIndicator.shared.update(.wrongFinger)
            if hasReachedLimit, isScanning { FingerReader.shared.cancel() }
        } else {
            EventLog.write("window: not read clearly")
            FingerprintIndicator.shared.update(.unclear)
        }
    }

    /// Frees the reader as soon as the window is gone, instead of at the end of the timeout.
    private func verifyWhilePromptIsOpen(_ pid: pid_t) async -> FingerResult {
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
                if SystemPromptIdentity.secureInputPID() != pid {
                    // On the lock screen the reader already belongs to LockScreenCoordinator.
                    if !LockMonitor.isScreenActuallyLocked() { FingerReader.shared.cancel() }
                    return
                }
            }
        }
        isScanning = true
        defer {
            isScanning = false
            watcher.cancel()
        }
        guard FingerReader.shared.listensContinuously else {
            return await FingerReader.shared.verify(timeoutSeconds: 60)
        }
        return await FingerReader.shared.verify(timeoutSeconds: 60) { [weak self] attempt in
            Task { @MainActor [weak self] in self?.failed(attempt, pid) }
        }
    }

    private func waitUntilPromptCloses(_ pid: pid_t) async {
        while !Task.isCancelled, SystemPromptIdentity.secureInputPID() == pid {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func log(_ line: String) {
        guard line != lastLoggedLine else { return }
        lastLoggedLine = line
        EventLog.write(line)
    }
}
