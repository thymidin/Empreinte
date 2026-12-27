//
//  FingerActions.swift
//  Empreinte
//
//  Outside the lock screen, a finger can do something else: lock the Mac, run a Shortcut or open an app. The reader is only
//  listened to while a finger has an action, and everything else that needs it comes first.
//

import AppKit
import CoreGraphics
import Foundation

nonisolated enum FingerAction: Codable, Hashable, Sendable {
    case lockScreen
    case shortcut(String)
    /// Path of the app.
    case app(String)

    var label: String {
        switch self {
        case .lockScreen: return L("Verrouiller l'écran", "Lock the screen")
        case .shortcut(let name): return name
        case .app(let path): return FileManager.default.displayName(atPath: path)
        }
    }
}

final class FingerActions {
    private let lockScreen: LockScreenCoordinator
    private let prompts: PromptCoordinator
    private var task: Task<Void, Never>?
    private var isListening = false
    /// sudo or an unlock has just used the reader, or is about to.
    private var quietUntil = Date.distantPast

    /// The finger that locked the Mac may still be on the reader: it must not unlock it again.
    private(set) static var lastLock = Date.distantPast

    init(lockScreen: LockScreenCoordinator, prompts: PromptCoordinator) {
        self.lockScreen = lockScreen
        self.prompts = prompts
        preferencesChanged()
    }

    func preferencesChanged() {
        if Preferences.shared.fingerActions.isEmpty {
            task?.cancel()
            task = nil
            leaveReader(for: 0)
        } else if task == nil {
            task = Task { [weak self] in await self?.run() }
        }
    }

    /// Leaves the reader to somebody else, at once.
    func leaveReader(for seconds: TimeInterval) {
        quietUntil = max(quietUntil, Date().addingTimeInterval(seconds))
        if isListening { FingerReader.shared.cancel() }
    }

    private var canListen: Bool {
        !Task.isCancelled
            && Date() > quietUntil
            && !lockScreen.isPaused
            && !prompts.isScanning
            && FingerprintIndicator.shared.place == nil
            && !OtherApps.isGlanceRunning
            && CGDisplayIsAsleep(CGMainDisplayID()) == 0
            && !LockMonitor.isScreenActuallyLocked()
    }

    private func run() async {
        while !Task.isCancelled {
            // The finger that unlocks the Mac must not start its action right after.
            if LockMonitor.isScreenActuallyLocked() { quietUntil = max(quietUntil, Date().addingTimeInterval(2.5)) }
            // libfprint's other readers can hang when they are listened to all day long.
            guard canListen, FingerReader.shared.listensContinuously, !FingerReader.shared.isStuck else {
                try? await Task.sleep(for: .milliseconds(700))
                continue
            }
            isListening = true
            let (result, finger) = await FingerReader.shared.identify(timeoutSeconds: 110) { _ in }
            isListening = false
            switch result {
            case .matched:
                guard canListen, let finger, let action = Preferences.shared.fingerActions[finger] else { continue }
                EventLog.write("action: \(Self.kind(of: action))")
                Self.perform(action)
                try? await Task.sleep(for: .seconds(1))
            case .unavailable:
                // Also when somebody else took the reader.
                try? await Task.sleep(for: .seconds(2))
            case .noMatch, .badRead, .timeout:
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Without names: the log can be pasted in a bug report.
    private static func kind(of action: FingerAction) -> String {
        switch action {
        case .lockScreen: return "lock the screen"
        case .shortcut: return "shortcut"
        case .app: return "app"
        }
    }

    static func perform(_ action: FingerAction) {
        switch action {
        case .lockScreen:
            // What the Lock Screen item of the Apple menu does. There is no public function for it.
            typealias LockScreen = @convention(c) () -> Int32
            guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
                  let symbol = dlsym(login, "SACLockScreenImmediate") else {
                EventLog.write("action: this macOS has no way to lock the screen")
                return
            }
            lastLock = Date()
            _ = unsafeBitCast(symbol, to: LockScreen.self)()
        case .shortcut(let name):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            try? process.run()
        case .app(let path):
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    /// Names of the owner's Shortcuts. Takes a moment: call it off the main thread.
    nonisolated static func shortcuts() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
    }
}
