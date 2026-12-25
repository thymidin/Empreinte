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
    var updateMode: UpdateMode { didSet { defaults.set(updateMode.rawValue, forKey: "updateMode") } }

    private init() {
        func value(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        unlocksScreen = value("unlocksScreen")
        answersPrompts = value("answersPrompts")
        showsIndicator = value("showsIndicator")
        // Up to 0.4.0 updates were automatic unless changed: that stays so where the app was already used. Written down at
        // once, because a new installation looks like an old one from the second launch on.
        let wasUsedBefore = UserDefaults.standard.string(forKey: Updater.lastVersionKey) != nil
        let mode = UserDefaults.standard.string(forKey: "updateMode").flatMap(UpdateMode.init) ?? (wasUsedBefore ? .automatic : .notify)
        updateMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "updateMode")
    }
}
