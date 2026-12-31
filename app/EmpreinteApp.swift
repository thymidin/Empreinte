//
//  EmpreinteApp.swift
//  Empreinte
//
//  A menu bar item and one window.
//

import AppKit
import SwiftUI

@main
enum EmpreinteApp {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    // NSApplication only keeps a weak reference to its delegate.
    private static let delegate = AppDelegate()

    static func main() {
        // build.sh runs this to make sure that the signed app starts.
        if CommandLine.arguments.contains("--version") {
            print(version)
            return
        }
        // Run by update.sh.
        if CommandLine.arguments.contains("--forget-password") { exit(PasswordVault.forget() ? 0 : 1) }
        if CommandLine.arguments.contains("--adopt-password") { exit(PasswordVault.adopt() ? 0 : 1) }
        // Run by scripts/test-update.sh.
        if CommandLine.arguments.contains("--has-password-access") { exit(PasswordVault.openSilently() ? 0 : 1) }
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var model: AppModel?
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var healthTask: Task<Void, Never>?
    private var shownHealth: AppModel.Health?
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel()
        self.model = model
        NSApp.mainMenu = makeMainMenu()
        makeStatusItem()
        EventLog.write("started \(EmpreinteApp.version)")
        model.onAttention = { [weak self] in self?.showWindow() }
        model.openVault()
        model.checkReader()
        SudoPrompt.shared.start()
        Updater.shared.canRestart = { [weak self] in
            self?.window?.isVisible != true && !model.isOpeningVault
                && FingerprintIndicator.shared.place == nil && !LockMonitor.isScreenActuallyLocked()
        }
        Updater.shared.start()
        followHealth()
        let isComplete = model.hasAccessibility && model.hasPassword && !model.fingers.isEmpty
        // Changed fingers only reach sudo with an administrator's agreement: easy to miss in the menu bar.
        if !isComplete || OtherApps.isGlanceRunning || model.sudo == .otherFingers { showWindow() }
        openTestScreen()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        FingerReader.shared.cancel()
    }

    // MARK: - Window

    @objc private func showWindow() {
        guard let model else { return }
        if window == nil {
            let controller = NSHostingController(rootView: RootView(model: model))
            // The first launch and the settings have their own sizes.
            controller.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: controller)
            window.title = "Empreinte"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        model.windowDidOpen()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func checkForUpdates() {
        showWindow()
        Task { await Updater.shared.check() }
    }

    func windowWillClose(_ notification: Notification) {
        model?.windowDidClose()
    }

    /// For the pictures taken by tests/mac.sh. Goes through the same questions as a click.
    private func openTestScreen() {
        guard let screen = UserDefaults.standard.string(forKey: "testScreen"), let model else { return }
        showWindow()
        if screen == "advanced" { model.showsAdvanced = true }
        guard screen == "enroll" || screen == "authorize" || screen == "improve" else { return }
        Task {
            if screen == "improve", let finger = model.fingers.first { model.beginImproving(finger) } else { model.beginEnrollment() }
            for _ in 0..<40 where !model.isEnrolling { try? await Task.sleep(for: .milliseconds(200)) }
            if model.isEnrolling, screen != "improve" { model.startReading() }
        }
    }

    // MARK: - Menus

    private func followHealth() {
        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.showHealth()
                try? await Task.sleep(for: .seconds(4), tolerance: .seconds(1))
            }
        }
    }

    private func showHealth() {
        guard let model, let button = statusItem?.button else { return }
        model.refreshHealth()
        let health = model.health
        statusLine.title = model.healthText
        button.setAccessibilityLabel("Empreinte: \(model.healthText)")
        button.toolTip = "Empreinte: \(model.healthText)"
        guard health != shownHealth else { return }
        shownHealth = health
        button.image = Self.menuBarImage(needsAttention: health == .needsAttention)
        button.appearsDisabled = health == .paused
    }

    func menuNeedsUpdate(_ menu: NSMenu) { showHealth() }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuBarImage(needsAttention: false)
        item.button?.setAccessibilityLabel("Empreinte")
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        let open = NSMenuItem(title: L("Réglages…", "Settings…"), action: #selector(showWindow), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        let update = NSMenuItem(
            title: L("Rechercher les mises à jour…", "Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(
            title: L("Quitter Empreinte", "Quit Empreinte"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    /// Never drawn for a menu bar app, but its shortcuts work: without it, ⌘V and ⌘W do nothing in the window.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(NSMenuItem(title: L("Fermer", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        app.addItem(NSMenuItem(title: L("Quitter", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let edit = NSMenu(title: L("Édition", "Edit"))
        edit.addItem(NSMenuItem(title: L("Couper", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: L("Copier", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: L("Coller", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: L("Tout sélectionner", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// With a dot at the bottom right when something has to be done.
    private static func menuBarImage(needsAttention: Bool) -> NSImage {
        let side: CGFloat = 18
        let strokes = FingerprintGlyph.strokes
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            NSColor.black.set()
            for stroke in strokes {
                let path = NSBezierPath()
                for (index, point) in stroke.enumerated() {
                    let place = NSPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
                    if index == 0 { path.move(to: place) } else { path.line(to: place) }
                }
                path.lineWidth = 1.05
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
            if needsAttention {
                let dot = NSRect(x: rect.maxX - 7, y: rect.maxY - 7, width: 6, height: 6)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
