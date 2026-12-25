// Prints the identifier of Empreinte's smallest or largest window. Usage: window_id smallest|largest

import CoreGraphics
import Foundation

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let windows: [(id: Int, area: Double)] = list.compactMap { window in
    guard window[kCGWindowOwnerName as String] as? String == "Empreinte",
          let id = window[kCGWindowNumber as String] as? Int,
          let bounds = window[kCGWindowBounds as String] as? [String: Double],
          let width = bounds["Width"], let height = bounds["Height"], height > 100 else { return nil }
    return (id, width * height)
}.sorted { $0.area < $1.area }
print((CommandLine.arguments.last == "smallest" ? windows.first : windows.last)?.id ?? 0)
