//
//  SystemIntegration.swift
//  Empreinte
//
//  Everything outside the app itself: login item, sudo, and Glance if it is still there.
//

import AppKit
import Foundation
import ServiceManagement

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            EventLog.write("login item: \(error.localizedDescription)")
        }
    }
}

enum OtherApps {
    private static let glance = "com.sukrutmannari.glance"

    /// Both apps would fight for the reader and type the password twice.
    static var isGlanceRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: glance).isEmpty
    }

    static func quitGlance() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: glance) { app.terminate() }
    }
}

/// `sudo` never talks to this app: it uses its own copies of the reader tool and of the fingers, which belong to root.
nonisolated enum SudoSupport {
    nonisolated enum State: Equatable, Sendable {
        case off
        case on
        /// The fingers changed since they were copied.
        case otherFingers
        /// The app was updated, not the programs that sudo uses.
        case oldProgram
    }

    nonisolated enum Change: Equatable, Sendable {
        case install
        case uninstall
        /// Keeps the fingers that sudo accepts: changing those always takes an administrator's agreement.
        case updateProgram
    }

    private static let programs = ["sudo/pam_empreinte.so", "reader/fp_tool", "reader/libfprint-2.2.dylib"]
    private static var resources: URL { Bundle.main.resourceURL ?? Bundle.main.bundleURL }

    static func state() -> State {
        guard let rules = try? String(contentsOfFile: "/etc/pam.d/sudo_local", encoding: .utf8),
              rules.split(separator: "\n").contains(where: { line in
                  !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && line.contains("pam_empreinte.so")
              }) else { return .off }
        // Only the identifiers of the copied fingers, readable by everyone; the copies themselves are not.
        let copied = (try? String(contentsOfFile: "/usr/local/libexec/empreinte/fingers.txt", encoding: .utf8)) ?? ""
        let current = FingerReader.shared.fingers().map(\.id).sorted()
        guard copied.split(separator: "\n").map(String.init).sorted() == current else { return .otherFingers }
        let isCurrent = programs.allSatisfy { path in
            let file = resources.appendingPathComponent(path)
            return FileManager.default.contentsEqual(
                atPath: file.path, andPath: "/usr/local/libexec/empreinte/\(file.lastPathComponent)")
        }
        return isCurrent ? .on : .oldProgram
    }

    /// Without a password, macOS shows its own window to ask for an administrator. Returns nil on success, else the reason.
    static func run(_ change: Change, password: Data? = nil, account: String = NSUserName()) async -> String? {
        let script = change == .uninstall ? Embedded.uninstallSudo : Embedded.installSudo
        var arguments = ["/bin/bash", "-c", script, "empreinte"]
        if change != .uninstall {
            arguments += [resources.path, Embedded.checksums, change == .updateProgram ? "program" : "all"]
        }
        var command = "do shell script " + arguments.map { "quoted form of \(literal($0))" }.joined(separator: " & \" \" & ")
        if let password {
            command += " user name \(literal(account)) password \(literal(String(decoding: password, as: UTF8.self)))"
        }
        command += " with administrator privileges"
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runAppleScript(command))
            }
        }
    }

    private static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// On the standard input: arguments can be seen by every program.
    private static func runAppleScript(_ source: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let input = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            return error.localizedDescription
        }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("-128") ? L("Annulé.", "Cancelled.") : text
    }
}
