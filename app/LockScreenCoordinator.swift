//
//  LockScreenCoordinator.swift
//  Empreinte
//
//  Listens to the reader while the Mac is locked and types the password when an enrolled finger is recognised.
//

import AppKit
import CoreGraphics
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation

@Observable
final class LockScreenCoordinator {
    @ObservationIgnored private let lockMonitor = LockMonitor()
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Set while the password is being typed: the wake events it causes must not restart the listening.
    @ObservationIgnored private var isUnlocking = false
    @ObservationIgnored private var isListening = false
    @ObservationIgnored private var lastArmedAt: ContinuousClock.Instant?
    /// True while the window is enrolling or testing a finger, which needs the reader for itself.
    private(set) var isPaused = false
    /// Called each time the session has just been unlocked.
    @ObservationIgnored var onUnlock: (() -> Void)?

    /// On battery only, after a lock or a wake.
    private static let batteryLimit: Duration = .seconds(10 * 60)

    init() {
        _ = FingerprintPolicy.shared // records the login that started this session
        observeLockEvents()
        evaluate()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused { stop() } else { evaluate() }
    }

    func preferencesChanged() {
        if Preferences.shared.unlocksScreen { evaluate() } else { stop() }
    }

    private static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == "Battery Power"
    }

    private func observeLockEvents() {
        withObservationTracking {
            _ = lockMonitor.eventCount
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLockEvents()
                // The session's own lock state follows the notification by a moment, in either direction.
                try? await Task.sleep(for: .milliseconds(120))
                let isLocked = LockMonitor.isScreenActuallyLocked()
                let event = self.lockMonitor.lastEvent
                if !isLocked, event == .screenLocked || event == .wake {
                    try? await Task.sleep(for: .milliseconds(200))
                } else if isLocked, event == .screenUnlocked {
                    try? await Task.sleep(for: .milliseconds(400))
                }
                self.recordPasswordIfNeeded()
                self.evaluate()
                if self.lockMonitor.lastEvent == .screenUnlocked, !LockMonitor.isScreenActuallyLocked() { self.onUnlock?() }
            }
        }
    }

    /// Any unlock that Empreinte did not type itself is the owner entering the password. The notification can be forged, so
    /// the session has to agree that the screen is unlocked.
    private func recordPasswordIfNeeded() {
        guard lockMonitor.lastEvent == .screenUnlocked,
              !PasswordTyper.shared.didTypeRecently,
              !LockMonitor.isScreenActuallyLocked() else { return }
        FingerprintPolicy.shared.recordPassword()
    }

    private var canListen: Bool {
        Preferences.shared.unlocksScreen
            && !isPaused
            && !lockMonitor.isSleeping
            && LockMonitor.isScreenActuallyLocked()
    }

    private func evaluate() {
        if isUnlocking { return }
        guard canListen, !OtherApps.isGlanceRunning, PasswordVault.isReady,
              !FingerReader.shared.fingers().isEmpty else {
            stop()
            return
        }
        let continuous = FingerReader.shared.listensContinuously
        if isListening && continuous {
            // A wake can rebuild the lock screen above the indicator.
            FingerprintIndicator.shared.show(.lockScreen)
            return
        }
        // Lock and wake events come in bursts.
        if !continuous, let lastArmedAt, ContinuousClock.now - lastArmedAt < .seconds(2) { return }
        start()
    }

    private func stop() {
        if isListening {
            generation &+= 1
            listenTask?.cancel()
            listenTask = nil
            isListening = false
            FingerReader.shared.cancel()
        }
        FingerprintIndicator.shared.hide(.lockScreen)
    }

    private func start() {
        listenTask?.cancel()
        generation &+= 1
        let current = generation
        lastArmedAt = .now
        isListening = true
        FingerprintIndicator.shared.show(.lockScreen)
        FingerprintIndicator.shared.update(FingerprintPolicy.shared.blockReason == nil ? .waiting : .passwordRequired)

        listenTask = Task { [weak self] in
            guard let self else { return }
            // Without this, macOS may slow a background app down while the display is off.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Waiting for a fingerprint")
            await self.listen(current)
            ProcessInfo.processInfo.endActivity(activity)
            if self.generation == current {
                self.isListening = false
                FingerprintIndicator.shared.stopWaiting()
            }
        }
    }

    private func isCurrent(_ value: Int) -> Bool {
        value == generation && !Task.isCancelled && canListen
    }

    private func listen(_ current: Int) async {
        let continuous = FingerReader.shared.listensContinuously
        let startedAt = ContinuousClock.now
        var scans = 0
        var readerErrors = 0
        var failedUnlocks = 0
        let sinceLock = Date().timeIntervalSince(FingerActions.lastLock)
        if sinceLock < 2 { try? await Task.sleep(for: .seconds(2 - sinceLock)) }
        EventLog.write("lock screen: listening")

        while isCurrent(current) {
            if FingerprintPolicy.shared.blockReason != nil {
                EventLog.write("lock screen: password required")
                if scans > 0 {
                    // Let the last wrong finger be seen first.
                    try? await Task.sleep(for: .milliseconds(900))
                    guard isCurrent(current) else { return }
                }
                FingerprintIndicator.shared.update(.passwordRequired)
                return
            }
            if continuous, Self.isOnBattery(), ContinuousClock.now - startedAt > Self.batteryLimit { return }

            var onAttempt: (@Sendable (FingerResult) -> Void)?
            if continuous {
                onAttempt = { [weak self] attempt in
                    Task { @MainActor [weak self] in self?.failed(attempt, current) }
                }
            }
            let result = await FingerReader.shared.verify(timeoutSeconds: continuous ? 110 : 25, onAttempt: onAttempt)
            guard isCurrent(current) else { return }
            if FingerprintPolicy.shared.blockReason != nil {
                scans += 1
                continue
            }

            switch result {
            case .matched:
                EventLog.write("lock screen: recognised")
                FingerprintPolicy.shared.recordMatch()
                FingerprintIndicator.shared.update(.matched)
                if await unlock(current) {
                    EventLog.write("lock screen: unlocked")
                    FingerprintIndicator.shared.finish()
                    return
                }
                EventLog.write("lock screen: password not accepted")
                failedUnlocks += 1
                FingerprintIndicator.shared.update(.passwordRequired)
                // The finger is right but the password is not accepted: stop instead of locking the account.
                if !continuous || failedUnlocks >= 2 { return }
                try? await Task.sleep(for: .seconds(3))
                if isCurrent(current) { FingerprintIndicator.shared.update(.waiting) }

            case .noMatch, .badRead:
                failed(result, current)
                scans += 1
                if !continuous && scans >= 3 { return }
                try? await Task.sleep(for: .milliseconds(continuous ? 150 : 350))

            case .timeout:
                if !continuous { return }
                readerErrors = 0
                if FingerprintIndicator.shared.phase == .readerStuck { FingerprintIndicator.shared.update(.waiting) }

            case .unavailable(let message):
                EventLog.write("lock screen: reader: \(message)")
                readerErrors += 1
                if FingerReader.shared.isStuck { FingerprintIndicator.shared.update(.readerStuck) }
                if !continuous || readerErrors >= 5 { return }
                try? await Task.sleep(for: .seconds(readerErrors))
            }
        }
    }

    private func failed(_ attempt: FingerResult, _ current: Int) {
        guard isCurrent(current) else { return }
        if case .noMatch = attempt {
            EventLog.write("lock screen: not recognised")
            FingerprintPolicy.shared.recordFailure()
            FingerprintIndicator.shared.update(.wrongFinger)
            if FingerprintPolicy.shared.blockReason != nil { FingerReader.shared.cancel() }
        } else {
            EventLog.write("lock screen: not read clearly")
            FingerprintIndicator.shared.update(.unclear)
        }
    }

    /// Wakes the display if needed and types the password. Returns whether the Mac is unlocked.
    private func unlock(_ current: Int) async -> Bool {
        isUnlocking = true
        defer { isUnlocking = false }

        let displayWasAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if displayWasAsleep {
            var assertion = IOPMAssertionID(0)
            IOPMAssertionDeclareUserActivity("Empreinte" as CFString, kIOPMUserActiveLocal, &assertion)
            // loginwindow needs a moment before its password field takes keys.
            try? await Task.sleep(for: .milliseconds(900))
        }

        // One retry, only for a display that was still waking up when the first keys were sent.
        for attempt in 1...(displayWasAsleep ? 2 : 1) {
            if attempt > 1 {
                try? await Task.sleep(for: .milliseconds(3100))
                guard isCurrent(current) else { return !LockMonitor.isScreenActuallyLocked() }
            }
            guard await PasswordTyper.shared.typeIntoLockScreen() else { break }
            for _ in 0..<50 {
                if !LockMonitor.isScreenActuallyLocked() { return true }
                // Not cancellable on purpose: the unlock itself cancels the listening task.
                await Task.detached { try? await Task.sleep(for: .milliseconds(40)) }.value
            }
        }
        return !LockMonitor.isScreenActuallyLocked()
    }
}
