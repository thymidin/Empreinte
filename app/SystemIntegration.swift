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
        /// The fingers or the app changed since they were copied.
        case outdated
    }

    static func state() -> State {
        guard let rules = try? String(contentsOfFile: "/etc/pam.d/sudo_local", encoding: .utf8),
              rules.split(separator: "\n").contains(where: { line in
                  !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && line.contains("pam_empreinte.so")
              }) else { return .off }
        // Only the identifiers of the copied fingers, readable by everyone; the copies themselves are not.
        let copied = (try? String(contentsOfFile: "/usr/local/libexec/empreinte/fingers.txt", encoding: .utf8)) ?? ""
        let current = FingerReader.shared.fingers().map(\.id).sorted()
        guard copied.split(separator: "\n").map(String.init).sorted() == current else { return .outdated }
        let bundled = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let isCurrent = ["sudo/pam_empreinte.so", "reader/fp_tool"].allSatisfy { path in
            let file = bundled.appendingPathComponent(path)
            return FileManager.default.contentsEqual(
                atPath: file.path, andPath: "/usr/local/libexec/empreinte/\(file.lastPathComponent)")
        }
        return isCurrent ? .on : .outdated
    }

    /// Asks for an administrator through macOS's own window. Returns nil on success, else the reason.
    static func run(install: Bool) async -> String? {
        let folder = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("sudo")
        let script = folder.appendingPathComponent(install ? "install.sh" : "uninstall.sh").path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let command = "do shell script \"/bin/bash \" & quoted form of \"\(script)\" with administrator privileges"
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", command]
                let errors = Pipe()
                process.standardOutput = FileHandle.nullDevice
                process.standardError = errors
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                    return
                }
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let text = String(decoding: data, as: UTF8.self)
                if process.terminationStatus == 0 {
                    continuation.resume(returning: nil)
                } else if text.contains("-128") {
                    continuation.resume(returning: L("Annulé.", "Cancelled."))
                } else {
                    continuation.resume(returning: text)
                }
            }
        }
    }
}
