//
//  FingerReader.swift
//  Empreinte
//
//  Runs the bundled `fp_tool`, which owns the USB reader and compares fingers. One process at a time.
//

import Foundation

nonisolated enum FingerResult: Sendable {
    case matched
    case noMatch
    /// Not read well enough to compare; not a wrong finger.
    case badRead
    case timeout
    case unavailable(String)
}

nonisolated enum EnrollEvent: Sendable {
    /// Some readers need the finger to slide over them instead of resting on them.
    case started(touches: Int, slides: Bool)
    case step(Int, of: Int)
    case retry
}

nonisolated struct Finger: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let driver: String
}

private nonisolated struct FingerStore: Decodable {
    let profiles: [Finger]
}

nonisolated struct ConnectedReader: Decodable, Sendable {
    let product: String?
    let driver: String?
}

private nonisolated struct ReaderScan: Decodable {
    let recommended: ConnectedReader?
}

private nonisolated struct ToolResult: Sendable {
    var status: Int32
    var timedOut = false
    var comparedFinger = false
    var finger: String?
    var error: String?
}

nonisolated final class FingerReader: @unchecked Sendable {
    static let shared = FingerReader()

    private static let betterlife = "betterlife347d"
    /// These tell each new touch from the last one and can listen for as long as needed. libfprint's own readers get one
    /// short session per finger, because constant polling can make them hang.
    private static let selfDetectingDrivers: Set = [betterlife, "elanpress"]

    private let lock = NSLock()
    private var activeProcess: Process?
    /// Has already recognised a finger, and is only putting things away.
    private var finishingProcess: Process?
    private var cachedFingers: (date: Date, fingers: [Finger])?
    private var isStuckNow = false

    static var tool: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("reader/fp_tool")
    }

    static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Empreinte/fingers", isDirectory: true)
            .appendingPathComponent("\(NSUserName()).json")
    }

    // MARK: - State of the reader

    /// The reader is connected but does not answer: only cutting its power helps.
    var isStuck: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isStuckNow
    }

    private func noteState(from event: [String: Any]) {
        let isStuck: Bool
        switch event["event"] as? String {
        case "ready", "listening", "enroll_start": isStuck = false
        case "error" where event["code"] as? String == "not_responding": isStuck = true
        default: return
        }
        lock.lock()
        let hasChanged = isStuck != isStuckNow
        isStuckNow = isStuck
        lock.unlock()
        if hasChanged { EventLog.write(isStuck ? "reader: does not answer" : "reader: answers again") }
    }

    /// Asks the reader whether it answers. Takes up to a quarter of a minute when it does not.
    func check() {
        guard let output = runToEnd(["check", "--json"]) else { return }
        for line in output.split(separator: 0x0A) {
            if let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { noteState(from: event) }
        }
    }

    // MARK: - Fingers

    func fingers() -> [Finger] {
        let url = Self.storeURL
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date else { return [] }
        lock.lock()
        defer { lock.unlock() }
        if let cachedFingers, cachedFingers.date == date { return cachedFingers.fingers }
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(FingerStore.self, from: data) else { return [] }
        cachedFingers = (date, store.profiles)
        return store.profiles
    }

    var listensContinuously: Bool {
        let drivers = Set(fingers().map(\.driver))
        // Fingers of "elan" are left over when elanpress has taken their reader over.
        return !drivers.isEmpty && drivers.subtracting(["elan"]).isSubset(of: Self.selfDetectingDrivers) && drivers != ["elan"]
    }

    /// It stays silent until a finger comes, so the app can listen all day long; it also learns fingers.
    var isBetterlife: Bool {
        let fingers = fingers()
        return !fingers.isEmpty && fingers.allSatisfy { $0.driver == Self.betterlife }
    }

    func delete(_ finger: Finger) {
        _ = runToEnd(["delete", "--user", NSUserName(), "--store", Self.storeURL.path, "--id", finger.id, "--json"])
    }

    /// nil if there is none.
    func connectedReader() -> ConnectedReader? {
        guard let output = runToEnd(["scan", "--json"]),
              let scan = try? JSONDecoder().decode(ReaderScan.self, from: output) else { return nil }
        return scan.recommended
    }

    /// What the reader tool finds, for a bug report.
    func scanReport() -> String {
        runToEnd(["scan"], withErrors: true).map { String(decoding: $0, as: UTF8.self) } ?? "The reader tool did not run."
    }

    /// `withErrors` adds what the tool says when it goes wrong.
    private func runToEnd(_ arguments: [String], withErrors: Bool = false) -> Data? {
        let process = Process()
        process.executableURL = Self.tool
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = withErrors ? output : FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        var data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal {
            let problem = "reader tool: \(arguments[0]) crashed (signal \(process.terminationStatus))"
            EventLog.write(problem)
            if withErrors { data += Data("\(problem)\n".utf8) }
        }
        return data
    }

    // MARK: - Reading

    /// With `onAttempt`, up to ten fingers are compared without restarting the reader. Each unsuccessful one is reported
    /// there at once, as `.noMatch` or `.badRead`, and the result is `.timeout` if none matched.
    func verify(
        timeoutSeconds: Int,
        onAttempt: (@Sendable (FingerResult) -> Void)? = nil
    ) async -> FingerResult {
        await identify(timeoutSeconds: timeoutSeconds, onAttempt: onAttempt).0
    }

    /// Also tells which finger it was.
    func identify(
        timeoutSeconds: Int,
        onAttempt: (@Sendable (FingerResult) -> Void)?
    ) async -> (FingerResult, String?) {
        let arguments = [
            "verify", "--user", NSUserName(), "--store", Self.storeURL.path,
            "--max-attempts", onAttempt == nil ? "1" : "10",
            "--timeout", "\(max(3, min(120, timeoutSeconds)))", "--json",
        ]
        let end = await stream(arguments) { event in
            switch event["event"] as? String {
            case "no_match_scan":
                onAttempt?(.noMatch)
            case "retry":
                // "no_match" only repeats the scan reported above.
                if event["code"] as? String != "no_match" { onAttempt?(.badRead) }
            default:
                break
            }
        }
        switch end.status {
        case 0:
            return (.matched, end.finger)
        case 1:
            if onAttempt != nil || end.timedOut { return (.timeout, nil) }
            return (end.comparedFinger ? .noMatch : .badRead, nil)
        default:
            return (.unavailable(end.error ?? L("Lecteur indisponible.", "Reader unavailable.")), nil)
        }
    }

    /// Returns nil on success, else the reason.
    /// With `improving`, adds a few touches to that finger, which then gets a new id.
    func enroll(name: String, improving: Finger? = nil, onEvent: @escaping @Sendable (EnrollEvent) -> Void) async -> String? {
        cancel()
        let folder = Self.storeURL.deletingLastPathComponent()
        for directory in [folder.deletingLastPathComponent(), folder] {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        var arguments = [
            "enroll", "--user", NSUserName(), "--store", Self.storeURL.path, "--name", name, "--timeout", "180", "--json",
        ]
        if let improving { arguments += ["--id", improving.id] }
        let end = await stream(arguments) { event in
            switch event["event"] as? String {
            case "enroll_start":
                onEvent(.started(touches: event["total"] as? Int ?? 0, slides: event["scanType"] as? String == "swipe"))
                EventLog.write("adding a finger: \(event["driver"] ?? "?")")
            case "enroll_progress":
                onEvent(.step(event["stage"] as? Int ?? 0, of: event["total"] as? Int ?? 0))
            case "retry":
                onEvent(.retry)
            default:
                break
            }
        }
        if end.status == 0 { return nil }
        EventLog.write("adding a finger: \(end.error ?? "stopped (\(end.status))")")
        return end.error ?? L("Enregistrement interrompu.", "Enrollment stopped.")
    }

    /// Frees the reader. The interrupted call returns within a moment.
    func cancel() {
        lock.lock()
        let process = activeProcess === finishingProcess ? nil : activeProcess
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    /// Runs the tool and hands over its JSON lines as they come: a failed finger has to be shown while the reader is still
    /// listening for the next one.
    private func stream(_ arguments: [String], onEvent: @escaping @Sendable ([String: Any]) -> Void) async -> ToolResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let process = Process()
                process.executableURL = Self.tool
                process.arguments = arguments
                let output = Pipe()
                process.standardOutput = output
                process.standardError = output

                lock.lock()
                let previous = activeProcess
                activeProcess = process
                let isFinishing = previous != nil && previous === finishingProcess
                lock.unlock()
                if let previous, previous.isRunning {
                    if !isFinishing { previous.terminate() }
                    previous.waitUntilExit()
                }

                do {
                    try process.run()
                } catch {
                    lock.lock()
                    if activeProcess === process { activeProcess = nil }
                    lock.unlock()
                    continuation.resume(returning: ToolResult(status: 2, error: error.localizedDescription))
                    return
                }

                var end = ToolResult(status: 2)
                var hasAnswered = false
                var pending = Data()
                while true {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let newline = pending.firstIndex(of: 0x0A) {
                        let line = Data(pending[pending.startIndex..<newline])
                        pending = Data(pending[pending.index(after: newline)...])
                        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                        switch event["event"] as? String {
                        case "no_match": end.timedOut = event["timedOut"] as? Bool ?? false
                        case "no_match_scan": end.comparedFinger = true
                        case "match":
                            // The answer does not have to wait until the reader is closed.
                            lock.lock()
                            finishingProcess = process
                            lock.unlock()
                            hasAnswered = true
                            continuation.resume(returning: ToolResult(
                                status: 0, comparedFinger: true, finger: event["id"] as? String))
                        case "touch":
                            let (points, places, turn) = (event["points"] ?? 0, event["places"] ?? 0, event["turn"] ?? 0)
                            EventLog.write("touch: \(points) points, \(places) in place, turned by \(turn)°, "
                                + "closest: finger \(event["finger"] ?? 0), touch \(event["sample"] ?? 0)"
                                + (event["contrast"].map { ", contrast \($0)" } ?? ""))
                        case "error": end.error = event["message"] as? String
                        default: break
                        }
                        self.noteState(from: event)
                        onEvent(event)
                    }
                }
                process.waitUntilExit()
                end.status = process.terminationStatus
                // The app itself stops it with SIGTERM.
                if process.terminationReason == .uncaughtSignal, end.status != SIGTERM {
                    EventLog.write("reader tool: \(arguments[0]) crashed (signal \(end.status))")
                    end.status = 2
                }
                lock.lock()
                if activeProcess === process { activeProcess = nil }
                if finishingProcess === process { finishingProcess = nil }
                lock.unlock()
                if !hasAnswered { continuation.resume(returning: end) }
            }
        }
    }
}
