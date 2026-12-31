//
//  Notifications.swift
//  Empreinte
//

import Foundation
import UserNotifications

enum Notifications {
    /// macOS asks for the permission the first time there is something to say. A click opens the window.
    static func show(_ identifier: String, _ title: String, _ body: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }
}
