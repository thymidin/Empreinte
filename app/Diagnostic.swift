//
//  Diagnostic.swift
//  Empreinte
//
//  A text to paste in a bug report. Never a password, never a fingerprint, no serial numbers, and the account's name is
//  left out.
//

import Foundation
import IOKit

nonisolated enum Diagnostic {
    /// Takes a moment: call it off the main thread.
    static func text(settings: String) -> String {
        let report = """
        Empreinte \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(system("hw.model")), \(system("machdep.cpu.brand_string"))
        \(settings)

        \(FingerReader.shared.scanReport())
        USB devices:
        \(usbDevices().joined(separator: "\n"))

        Log:
        \(lastLogLines(60))
        """
        return report
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: "/\(NSUserName())", with: "/<user>")
    }

    private static func system(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// A reader without a driver is only visible here.
    private static func usbDevices() -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var lines: [String] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            let vendor = (property("idVendor") as? NSNumber)?.intValue ?? 0
            let product = (property("idProduct") as? NSNumber)?.intValue ?? 0
            lines.append(String(format: "%04x:%04x ", vendor, product) + (property("USB Product Name") as? String ?? "?"))
        }
        return lines
    }

    private static func lastLogLines(_ count: Int) -> String {
        let url = EventLog.directory.appendingPathComponent("events.log")
        guard let data = try? Data(contentsOf: url) else { return "(empty)" }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(count).joined(separator: "\n")
    }
}
