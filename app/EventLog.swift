//
//  EventLog.swift
//  Empreinte
//
//  ~/Library/Logs/Empreinte/events.log: what happened and when. Never a password, never a fingerprint.
//

import Foundation

nonisolated enum EventLog {
    private static let queue = DispatchQueue(label: "io.github.thymidin.empreinte.log")

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Empreinte")
    }

    static func write(_ line: String) {
        let date = Date()
        queue.async {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
            let data = Data("\(formatter.string(from: date)) \(line)\n".utf8)
            let url = directory.appendingPathComponent("events.log")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let handle = try? FileHandle(forWritingTo: url) else {
                try? data.write(to: url)
                return
            }
            defer { try? handle.close() }
            if let size = try? handle.seekToEnd(), size > 300_000 { try? handle.truncate(atOffset: 0) }
            try? handle.write(contentsOf: data)
        }
    }
}
