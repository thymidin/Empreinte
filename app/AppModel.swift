//
//  AppModel.swift
//  Empreinte
//
//  What the window shows and does.
//

import AppKit
import Foundation
import Observation

@Observable
final class AppModel {
    let lockScreen: LockScreenCoordinator
    let prompts: PromptCoordinator
    let actions: FingerActions

    private(set) var hasAccessibility = KeystrokeInjector.isAccessibilityTrusted()
    private(set) var hasPassword = PasswordVault.hasPassword()
    private(set) var isVaultReady = PasswordVault.isReady
    /// macOS is asking for access to the keychain, or is about to.
    private(set) var isOpeningVault = false
    @ObservationIgnored private var isVaultPostponed = false
    /// Shows the window when the owner has something to answer.
    @ObservationIgnored var onAttention: (() -> Void)?
    private(set) var fingers = FingerReader.shared.fingers()
    private var reader: ConnectedReader?
    var readerName: String? { reader?.product }
    private(set) var hasLookedForReader = false
    private(set) var isReaderStuck = false
    private(set) var isCheckingReader = false
    private(set) var sudo = SudoSupport.state()
    private(set) var opensAtLogin = LaunchAtLogin.isEnabled
    private(set) var isGlanceRunning = OtherApps.isGlanceRunning
    private(set) var blockMessage = FingerprintPolicy.shared.blockMessage

    // Password
    var passwordInput = ""
    var isChangingPassword = false
    private(set) var isCheckingPassword = false
    private(set) var passwordError: String?

    // Enrollment
    enum Enrollment: Equatable {
        case choosing
        case reading
        case done
        case failed(String)
    }
    private(set) var isEnrolling = false
    var fingerName = AppModel.fingerNames[0]
    private(set) var enrollment: Enrollment = .choosing
    /// The finger that gets a few more touches, nil for a new finger.
    private(set) var improving: Finger?
    private(set) var enrollStep = 0
    private(set) var enrollTotal = 20
    private(set) var enrollSlides = false
    private(set) var enrollWasUnclear = false

    // Who is asking
    private(set) var isAuthorizing = false
    private(set) var isCheckingAuthorization = false
    private(set) var authorizationMessage = ""
    var authorizationInput = ""
    /// Not asked again for a while.
    @ObservationIgnored private var authorizedUntil = Date.distantPast
    @ObservationIgnored private var afterAuthorization: (() -> Void)?

    // Window
    private(set) var isOnboarding = false
    var showsAdvanced = false
    private(set) var shortcuts: [String] = []
    private static let onboardingKey = "hasBeenSetUp"

    // Test
    private(set) var isTesting = false
    private(set) var testMessage: String?

    // sudo
    private(set) var isChangingSudo = false
    private(set) var sudoError: String?

    private var refreshTask: Task<Void, Never>?

    static let fingerNames = [
        L("Index droit", "Right index"), L("Pouce droit", "Right thumb"), L("Majeur droit", "Right middle"),
        L("Annulaire droit", "Right ring"), L("Auriculaire droit", "Right little"),
        L("Index gauche", "Left index"), L("Pouce gauche", "Left thumb"), L("Majeur gauche", "Left middle"),
        L("Annulaire gauche", "Left ring"), L("Auriculaire gauche", "Left little"),
    ]

    init() {
        let lockScreen = LockScreenCoordinator()
        self.lockScreen = lockScreen
        let prompts = PromptCoordinator(lockScreen: lockScreen)
        self.prompts = prompts
        let actions = FingerActions(lockScreen: lockScreen, prompts: prompts)
        self.actions = actions
        SudoPrompt.shared.onReaderNeeded = { [weak actions] seconds in actions?.leaveReader(for: seconds) }

        let defaults = UserDefaults.standard
        if hasAccessibility, hasPassword, !fingers.isEmpty { defaults.set(true, forKey: Self.onboardingKey) }
        isOnboarding = !defaults.bool(forKey: Self.onboardingKey)

        lockScreen.onUnlock = { [weak self] in
            guard let self else { return }
            // The finger that has just unlocked the Mac may still be on the reader.
            self.actions.leaveReader(for: 2)
            // The lock screen only had room for a few words about it.
            if FingerReader.shared.isStuck { self.checkReader() }
            if self.isVaultPostponed { self.openVault() }
        }
    }

    var isSetUp: Bool { hasAccessibility && hasPassword && isVaultReady && !fingers.isEmpty }
    var isPaused: Bool { blockMessage != nil || isReaderStuck || isGlanceRunning }

    // MARK: - Menu bar

    enum Health {
        case ready, paused, needsAttention
    }

    /// The reader changed driver in 0.6.2, and its new driver cannot read the fingers of the old one.
    func hasToBeAddedAgain(_ finger: Finger) -> Bool { finger.driver == "elan" && reader?.driver == "elanpress" }
    private var hasNoUsableFinger: Bool { !fingers.isEmpty && fingers.allSatisfy(hasToBeAddedAgain) }

    var health: Health {
        if !isSetUp || isReaderStuck || hasNoUsableFinger { return .needsAttention }
        return isPaused ? .paused : .ready
    }

    var healthText: String {
        if isReaderStuck { return L("Le lecteur ne répond plus", "The reader does not answer") }
        if !isSetUp { return L("Encore quelques réglages", "A few things to set up") }
        if hasNoUsableFinger { return L("Ton doigt est à ajouter à nouveau", "Your finger has to be added again") }
        if isGlanceRunning { return L("En pause : Glance est ouvert", "Paused: Glance is running") }
        return blockMessage == nil ? L("Prêt", "Ready") : L("En pause : mot de passe demandé", "Paused: password needed")
    }

    /// Cheap enough to be called all day long.
    func refreshHealth() {
        hasAccessibility = KeystrokeInjector.isAccessibilityTrusted()
        isVaultReady = PasswordVault.isReady
        fingers = FingerReader.shared.fingers()
        isGlanceRunning = OtherApps.isGlanceRunning
        isReaderStuck = FingerReader.shared.isStuck
        blockMessage = FingerprintPolicy.shared.blockMessage
    }

    // MARK: - Refresh while the window is open

    func windowDidOpen() {
        guard refreshTask == nil else { return }
        lookForReader()
        Task { shortcuts = await Task.detached { FingerActions.shortcuts() }.value }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func windowDidClose() {
        refreshTask?.cancel()
        refreshTask = nil
        passwordInput = ""
        sheetDidClose()
    }

    func endOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        isOnboarding = false
    }

    private func refresh() {
        hasAccessibility = KeystrokeInjector.isAccessibilityTrusted()
        // The keychain answers nothing else while macOS asks for access to it: the window would freeze.
        if !isOpeningVault { hasPassword = PasswordVault.hasPassword() }
        isVaultReady = PasswordVault.isReady
        fingers = FingerReader.shared.fingers()
        sudo = SudoSupport.state()
        opensAtLogin = LaunchAtLogin.isEnabled
        isGlanceRunning = OtherApps.isGlanceRunning
        isReaderStuck = FingerReader.shared.isStuck
        blockMessage = FingerprintPolicy.shared.blockMessage
    }

    func lookForReader() {
        Task {
            reader = await Task.detached { FingerReader.shared.connectedReader() }.value
            hasLookedForReader = true
        }
    }

    /// Shows the window if the reader does not answer.
    func checkReader() {
        guard !isCheckingReader, !fingers.isEmpty, !isEnrolling, !isTesting, !LockMonitor.isScreenActuallyLocked() else { return }
        isCheckingReader = true
        Task {
            await Task.detached { FingerReader.shared.check() }.value
            isCheckingReader = false
            isReaderStuck = FingerReader.shared.isStuck
            if isReaderStuck { onAttention?() }
        }
    }

    // MARK: - Setup

    func requestAccessibility() {
        KeystrokeInjector.promptForAccessibility()
    }

    /// Settles access to the keychain now, so that its window can't come up later on the lock screen.
    func openVault() {
        guard PasswordVault.hasPassword(), !PasswordVault.isReady, !isOpeningVault else { return }
        isVaultPostponed = LockMonitor.isScreenActuallyLocked()
        if isVaultPostponed { return }
        isOpeningVault = true
        Task {
            var isOpen = await Task.detached { PasswordVault.openSilently() }.value
            if !isOpen {
                // Our window explains what macOS is about to ask.
                onAttention?()
                try? await Task.sleep(for: .milliseconds(1200))
                if LockMonitor.isScreenActuallyLocked() {
                    isVaultPostponed = true
                } else {
                    isOpen = await Task.detached { PasswordVault.openAsking() }.value
                }
            }
            isOpeningVault = false
            refresh()
            if isOpen { lockScreen.preferencesChanged() }
            updateSudoProgram()
        }
    }

    func savePassword() {
        let password = passwordInput
        guard !password.isEmpty, !isCheckingPassword else { return }
        passwordInput = ""
        passwordError = nil
        isCheckingPassword = true
        Task {
            let problem = await Task.detached { () -> String? in
                if PasswordVault.isCorrect(password) == false {
                    return L("Ce n'est pas le mot de passe de ton Mac.", "This is not your Mac password.")
                }
                do {
                    try PasswordVault.save(password)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            isCheckingPassword = false
            passwordError = problem
            if problem == nil {
                isChangingPassword = false
                authorizedUntil = Date().addingTimeInterval(300)
            }
            refresh()
        }
    }

    func setOpensAtLogin(_ enabled: Bool) {
        LaunchAtLogin.set(enabled)
        opensAtLogin = LaunchAtLogin.isEnabled
    }

    func quitGlance() {
        OtherApps.quitGlance()
    }

    // MARK: - Fingers

    /// The sheet asks who you are if needed, then goes on with the finger.
    var isSheetShown: Bool {
        get { isAuthorizing || isEnrolling }
        set { if !newValue { sheetDidClose() } }
    }

    func sheetDidClose() {
        if isAuthorizing { endAuthorization() }
        if isEnrolling { endEnrollment() }
    }

    func beginEnrollment() {
        authorized { [weak self] in self?.showEnrollment() }
    }

    private func showEnrollment() {
        let used = Set(fingers.map(\.name))
        fingerName = Self.fingerNames.first { !used.contains($0) } ?? Self.fingerNames[0]
        improving = nil
        enrollment = .choosing
        isEnrolling = true
    }

    /// Only our own matching can add touches to a finger.
    var canImprove: Bool { FingerReader.shared.isBetterlife }

    func beginImproving(_ finger: Finger) {
        authorized { [weak self] in
            guard let self else { return }
            self.improving = finger
            self.fingerName = finger.name
            self.enrollment = .choosing
            self.isEnrolling = true
        }
    }

    func startReading() {
        enrollment = .reading
        enrollStep = 0
        enrollWasUnclear = false
        testMessage = nil
        lockScreen.setPaused(true)
        let name = fingerName
        let improving = improving
        let place = improving.flatMap { finger in fingers.firstIndex { $0.id == finger.id } }
        Task {
            let problem = await FingerReader.shared.enroll(name: name, improving: improving) { [weak self] event in
                Task { @MainActor [weak self] in self?.enrolled(event) }
            }
            if problem == nil {
                Preferences.shared.suggestsImproving = false
                fingers = FingerReader.shared.fingers()
                // Same place, new id: what the finger does follows.
                if let improving, let place, fingers.indices.contains(place), fingers[place].id != improving.id {
                    let action = Preferences.shared.fingerActions[improving.id]
                    setAction(nil, for: improving)
                    setAction(action, for: fingers[place])
                }
            }
            lockScreen.setPaused(false)
            // Closed in the meantime.
            guard isEnrolling, enrollment == .reading else { return }
            enrollment = problem.map { .failed($0) } ?? .done
            if problem == nil { enrollStep = enrollTotal }
            refresh()
        }
    }

    private func enrolled(_ event: EnrollEvent) {
        guard enrollment == .reading else { return }
        switch event {
        case .started(let touches, let slides):
            enrollStep = 0
            if touches > 0 { enrollTotal = touches }
            enrollSlides = slides
        case .step(let step, let total):
            enrollStep = step
            if total > 0 { enrollTotal = total }
            enrollWasUnclear = false
        case .retry:
            enrollWasUnclear = true
        }
    }

    func endEnrollment() {
        if enrollment == .reading { FingerReader.shared.cancel() }
        enrollment = .choosing
        isEnrolling = false
        refresh()
    }

    func delete(_ finger: Finger) {
        authorized { [weak self] in self?.reallyDelete(finger) }
    }

    private func reallyDelete(_ finger: Finger) {
        testMessage = nil
        setAction(nil, for: finger)
        Task {
            await Task.detached { FingerReader.shared.delete(finger) }.value
            refresh()
        }
    }

    /// libfprint's other readers can't be listened to all day long.
    var canUseActions: Bool { FingerReader.shared.isBetterlife }

    func setAction(_ action: FingerAction?, for finger: Finger) {
        guard Preferences.shared.fingerActions[finger.id] != action else { return }
        Preferences.shared.fingerActions[finger.id] = action
        actions.preferencesChanged()
    }

    // MARK: - Who is asking

    var canAuthorizeWithFinger: Bool { !fingers.isEmpty && blockMessage == nil && !isReaderStuck }

    /// Adding or deleting a finger takes an enrolled finger or the password: an unlocked Mac is not enough.
    private func authorized(_ action: @escaping () -> Void) {
        guard hasPassword || !fingers.isEmpty, Date() > authorizedUntil else {
            action()
            return
        }
        afterAuthorization = action
        authorizationInput = ""
        blockMessage = FingerprintPolicy.shared.blockMessage
        authorizationMessage = canAuthorizeWithFinger
            ? L("Pose un doigt déjà enregistré ou saisis ton mot de passe.", "Touch the reader with a finger you added, or type your password.")
            : L("Saisis ton mot de passe pour continuer.", "Type your password to continue.")
        isAuthorizing = true
        if canAuthorizeWithFinger { waitForAuthorizedFinger() }
    }

    private func waitForAuthorizedFinger() {
        lockScreen.setPaused(true)
        Task {
            while isAuthorizing, FingerprintPolicy.shared.blockReason == nil {
                let result = await FingerReader.shared.verify(timeoutSeconds: 60) { [weak self] attempt in
                    Task { @MainActor [weak self] in self?.authorizationRefused(attempt) }
                }
                guard isAuthorizing else { break }
                if case .matched = result {
                    FingerprintPolicy.shared.recordMatch()
                    authorizationSucceeded()
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
            lockScreen.setPaused(false)
        }
    }

    private func authorizationRefused(_ attempt: FingerResult) {
        guard isAuthorizing else { return }
        guard case .noMatch = attempt else {
            authorizationMessage = L("Mal lu. Repose le doigt bien à plat.", "Not read clearly. Place your finger flat.")
            return
        }
        FingerprintPolicy.shared.recordFailure()
        blockMessage = FingerprintPolicy.shared.blockMessage
        if blockMessage == nil {
            authorizationMessage = L("Non reconnu. Réessaie.", "Not recognised. Try again.")
        } else {
            authorizationMessage = L("Trop d'essais. Saisis ton mot de passe.", "Too many tries. Type your password.")
            FingerReader.shared.cancel()
        }
    }

    func authorizeWithPassword() {
        let input = authorizationInput
        guard isAuthorizing, !input.isEmpty, !isCheckingAuthorization else { return }
        authorizationInput = ""
        isCheckingAuthorization = true
        Task {
            let isCorrect = await Task.detached {
                // When macOS can't tell, it at least has to be the password that was saved.
                PasswordVault.isCorrect(input) ?? ((try? PasswordVault.password()) == Data(input.utf8))
            }.value
            isCheckingAuthorization = false
            guard isAuthorizing else { return }
            if isCorrect {
                FingerprintPolicy.shared.recordPassword()
                blockMessage = FingerprintPolicy.shared.blockMessage
                authorizationSucceeded()
                FingerReader.shared.cancel()
            } else {
                authorizationMessage = L("Ce n'est pas le mot de passe de ton Mac.", "This is not your Mac password.")
            }
        }
    }

    private func authorizationSucceeded() {
        authorizedUntil = Date().addingTimeInterval(60)
        let action = afterAuthorization
        afterAuthorization = nil
        // First, so that the same sheet goes on.
        action?()
        isAuthorizing = false
    }

    func endAuthorization() {
        afterAuthorization = nil
        authorizationInput = ""
        isAuthorizing = false
        FingerReader.shared.cancel()
    }

    // MARK: - Test

    func test() {
        guard !isTesting else {
            FingerReader.shared.cancel()
            return
        }
        isTesting = true
        testMessage = L("Pose un doigt sur le lecteur…", "Touch the reader…")
        lockScreen.setPaused(true)
        Task {
            let result = await FingerReader.shared.verify(timeoutSeconds: 20) { [weak self] attempt in
                Task { @MainActor [weak self] in
                    guard let self, self.isTesting else { return }
                    if case .noMatch = attempt {
                        self.testMessage = L("Non reconnu. Réessaie.", "Not recognised. Try again.")
                    } else {
                        self.testMessage = L("Mal lu. Repose le doigt bien à plat.", "Not read clearly. Place your finger flat.")
                    }
                }
            }
            isTesting = false
            lockScreen.setPaused(false)
            switch result {
            case .matched: testMessage = L("Doigt reconnu.", "Finger recognised.")
            case .noMatch, .badRead, .timeout: testMessage = L("Test terminé.", "Test finished.")
            case .unavailable(let message): testMessage = message
            }
        }
    }

    // MARK: - sudo

    func changeSudo(_ change: SudoSupport.Change) {
        guard !isChangingSudo else { return }
        isChangingSudo = true
        sudoError = nil
        Task {
            sudoError = await SudoSupport.run(change)
            isChangingSudo = false
            refresh()
        }
    }

    /// After an update of the app: sudo keeps its own copy of the module, which only root can replace.
    private func updateSudoProgram() {
        guard SudoSupport.state() == .oldProgram, !isChangingSudo else { return }
        guard let password = try? PasswordVault.password() else {
            onAttention?()
            return
        }
        isChangingSudo = true
        Task {
            let problem = await SudoSupport.run(.updateProgram, password: password)
            EventLog.write("sudo module: \(problem ?? "updated")")
            isChangingSudo = false
            refresh()
            // Not possible without asking, for example because this account is not an administrator: the button is still there.
            if sudo == .oldProgram { onAttention?() }
        }
    }
}
