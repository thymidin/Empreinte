//
//  Updater.swift
//  Empreinte
//
//  Updates from the project's GitHub releases: looks for the latest one, checks what it downloads, then lets
//  `resources/update.sh`, compiled into the app, swap the app and open it again.
//

import AppKit
import CryptoKit
import Foundation
import Observation
import UserNotifications

/// What to do about a new version.
nonisolated enum UpdateMode: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case notify
    case manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return L("L'installer automatiquement", "Install it automatically")
        case .notify: return L("Me prévenir", "Notify me")
        case .manual: return L("Ne rien faire", "Do nothing")
        }
    }
}

nonisolated struct Release: Sendable {
    let version: String
    let archive: URL
    let checksum: URL

    /// Compares "1.2.3" versions by number.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}

nonisolated enum UpdateError: LocalizedError {
    case network(String)
    case incompleteRelease
    case damaged
    case notReplaceable

    var errorDescription: String? {
        switch self {
        case .network(let reason):
            return L("GitHub ne répond pas : \(reason)", "Could not reach GitHub: \(reason)")
        case .incompleteRelease:
            return L("La dernière version publiée est incomplète.", "The latest release is incomplete.")
        case .damaged:
            return L("Le téléchargement est abîmé : rien n'a été installé.", "The download is damaged: nothing was installed.")
        case .notReplaceable:
            return L("Mets Empreinte dans Applications pour pouvoir la mettre à jour.",
                     "Move Empreinte to Applications to be able to update it.")
        }
    }
}

@Observable
final class Updater {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    private nonisolated static let latestRelease = "https://api.github.com/repos/thymidin/Empreinte/releases/latest"
    private nonisolated static let identifier = "io.github.thymidin.empreinte"
    private static let lastVersionKey = "Updater.lastVersion"
    private static let announcedVersionKey = "Updater.announcedVersion"

    private(set) var state: State = .idle
    /// Whether the app may restart by itself right now without getting in the way.
    @ObservationIgnored var canRestart: () -> Bool = { true }
    @ObservationIgnored private var latest: Release?
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored private var dailyTask: Task<Void, Never>?

    private init() {}

    // MARK: - Every day

    func start() {
        guard dailyTask == nil else { return }
        announceInstalledVersion()
        dailyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await self?.dailyCheck()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func dailyCheck() async {
        guard Preferences.shared.updateMode != .manual, Date().timeIntervalSince(lastCheck) > 23.5 * 3600 else { return }
        // Offline: try again in an hour.
        guard await check() else { return }
        lastCheck = Date()
        guard case .available(let version) = state else { return }
        switch Preferences.shared.updateMode {
        case .automatic:
            await install(whenIdle: true)
        case .notify:
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: Self.announcedVersionKey) != version else { return }
            defaults.set(version, forKey: Self.announcedVersionKey)
            notify(L("Empreinte \(version) est disponible", "Empreinte \(version) is available"),
                   L("Ouvre ses réglages pour l'installer.", "Open its settings to install it."))
        case .manual:
            break
        }
    }

    private func announceInstalledVersion() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.lastVersionKey)
        defaults.set(EmpreinteApp.version, forKey: Self.lastVersionKey)
        guard let previous, Release.isNewer(EmpreinteApp.version, than: previous) else { return }
        EventLog.write("updated from \(previous)")
        notify(L("Empreinte est à jour", "Empreinte was updated"),
               L("Version \(EmpreinteApp.version).", "Version \(EmpreinteApp.version)."))
    }

    /// macOS asks for the permission the first time there is something to say.
    private func notify(_ title: String, _ body: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
        }
    }

    // MARK: - Looking for a version

    /// False if GitHub could not be asked.
    @discardableResult
    func check() async -> Bool {
        if state == .checking { return false }
        if case .installing = state { return false }
        state = .checking
        do {
            let release = try await Self.fetchLatest()
            latest = release
            state = Release.isNewer(release.version, than: EmpreinteApp.version) ? .available(release.version) : .upToDate
            return true
        } catch {
            EventLog.write("update check: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            return false
        }
    }

    private nonisolated static func data(from address: URL) async throws -> Data {
        var request = URLRequest(url: address)
        request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw UpdateError.network("HTTP \(status)") }
            return data
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    private nonisolated struct Answer: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let assets: [Asset]
    }

    private nonisolated static func fetchLatest() async throws -> Release {
        guard let address = URL(string: latestRelease),
              let answer = try? JSONDecoder().decode(Answer.self, from: try await data(from: address)) else {
            throw UpdateError.incompleteRelease
        }
        func asset(_ name: String) -> URL? { answer.assets.first { $0.name == name }?.browser_download_url }
        guard let archive = asset("Empreinte.zip"), let checksum = asset("Empreinte.zip.sha256") else {
            throw UpdateError.incompleteRelease
        }
        let tag = answer.tag_name
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, archive: archive, checksum: checksum)
    }

    // MARK: - Installing

    func install(whenIdle: Bool = false) async {
        guard let release = latest else { return }
        if case .installing = state { return }
        state = .installing(release.version)
        do {
            let app = Bundle.main.bundleURL
            guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
                throw UpdateError.notReplaceable
            }
            let newApp = try await Self.download(release)
            while whenIdle, !canRestart() { try await Task.sleep(for: .seconds(20)) }
            if whenIdle, Preferences.shared.updateMode != .automatic {
                state = .available(release.version)
                return
            }
            EventLog.write("updating to \(release.version)")
            try Self.replace(app, with: newApp)
            NSApp.terminate(nil)
        } catch {
            EventLog.write("update: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    /// Returns the new app, checked, in a temporary folder.
    private nonisolated static func download(_ release: Release) async throws -> URL {
        let archive = try await data(from: release.archive)
        let published = String(decoding: try await data(from: release.checksum), as: UTF8.self).prefix(64).lowercased()
        let actual = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard actual == published else { throw UpdateError.damaged }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Empreinte-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Empreinte.zip")
        try archive.write(to: file)
        let app = folder.appendingPathComponent("Empreinte.app")
        let isSound = await Task.detached {
            run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path])
                && run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        }.value
        let information = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard isSound,
              information?["CFBundleIdentifier"] as? String == identifier,
              information?["CFBundleShortVersionString"] as? String == release.version else { throw UpdateError.damaged }
        return app
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Hands over to a script that waits for the app to quit. It gives the password to the new version through a pipe,
    /// otherwise macOS would ask for access to the keychain after every update.
    private static func replace(_ app: URL, with newApp: URL) throws {
        let password = try? PasswordVault.password()
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", Embedded.update, "empreinte-update", "\(ProcessInfo.processInfo.processIdentifier)", app.path, newApp.path,
            password == nil ? "" : "password",
        ]
        let input = Pipe()
        helper.standardInput = input
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        if let password {
            try? input.fileHandleForWriting.write(contentsOf: password)
        }
        try? input.fileHandleForWriting.close()
    }
}
