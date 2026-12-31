//
//  Preferences.swift
//  Empreinte
//

import Foundation
import Observation

nonisolated enum Language {
    /// Follows the system language: some of these sentences sit next to macOS's own windows.
    static let isFrench = Locale.preferredLanguages.first?.hasPrefix("fr") ?? false
}

/// The French or the English version, by system language.
nonisolated func L(_ french: String, _ english: String) -> String {
    Language.isFrench ? french : english
}

@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    var unlocksScreen: Bool { didSet { defaults.set(unlocksScreen, forKey: "unlocksScreen") } }
    var answersPrompts: Bool { didSet { defaults.set(answersPrompts, forKey: "answersPrompts") } }
    var showsIndicator: Bool { didSet { defaults.set(showsIndicator, forKey: "showsIndicator") } }
    var playsSound: Bool { didSet { defaults.set(playsSound, forKey: "playsSound") } }
    /// By finger. Fingers without an action are not in it.
    var fingerActions: [String: FingerAction] {
        didSet { defaults.set(try? JSONEncoder().encode(fingerActions), forKey: "fingerActions") }
    }
    /// Fingers were refused several times, then the password was right.
    var suggestsImproving: Bool { didSet { defaults.set(suggestsImproving, forKey: "suggestsImproving") } }
    var updateMode: UpdateMode { didSet { defaults.set(updateMode.rawValue, forKey: "updateMode") } }

    private init() {
        func value(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        unlocksScreen = value("unlocksScreen")
        answersPrompts = value("answersPrompts")
        showsIndicator = value("showsIndicator")
        playsSound = UserDefaults.standard.bool(forKey: "playsSound")
        suggestsImproving = UserDefaults.standard.bool(forKey: "suggestsImproving")
        fingerActions = UserDefaults.standard.data(forKey: "fingerActions")
            .flatMap { try? JSONDecoder().decode([String: FingerAction].self, from: $0) } ?? [:]
        // Up to 0.4.0 updates were automatic unless changed: that stays so where the app was already used. Written down at
        // once, because a new installation looks like an old one from the second launch on.
        let wasUsedBefore = UserDefaults.standard.string(forKey: Updater.lastVersionKey) != nil
        let mode = UserDefaults.standard.string(forKey: "updateMode").flatMap(UpdateMode.init) ?? (wasUsedBefore ? .automatic : .notify)
        updateMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "updateMode")
    }
}
