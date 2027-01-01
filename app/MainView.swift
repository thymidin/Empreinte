//
//  MainView.swift
//  Empreinte
//
//  The window once everything is set up: fingers and what they are used for. The rest is under Advanced.
//

import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.isOnboarding { OnboardingView(model: model) } else { MainView(model: model) }
    }
}

struct MainView: View {
    @Bindable var model: AppModel
    @Bindable var preferences = Preferences.shared
    private let updater = Updater.shared
    @State private var hasCopiedDiagnostic = false

    var body: some View {
        Form {
            header
            if model.isGlanceRunning { glanceWarning }
            if model.isReaderStuck { readerWarning }
            if !model.hasAccessibility { accessibility }
            if !model.hasPassword || !model.isVaultReady || model.isChangingPassword { password }
            if case .available(let version) = updater.state { newVersion(version) }
            if preferences.suggestsImproving, model.canImprove { improve }
            fingers
            uses
            advanced
        }
        .formStyle(.grouped)
        .frame(width: 500, height: model.showsAdvanced ? 680 : 520)
        .sheet(isPresented: $model.isSheetShown, onDismiss: { model.sheetDidClose() }) { FingerSheet(model: model) }
    }

    // MARK: - Status

    private var header: some View {
        Section {
            HStack(spacing: 16) {
                FingerprintGlyphView(size: 54, progress: model.isSetUp ? (model.isPaused ? 0 : 1) : 0.35)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
    }

    private var title: String {
        if model.isSetUp, model.health == .needsAttention { return model.healthText }
        if model.isSetUp { return model.isPaused ? L("En pause", "Paused") : L("Tout est prêt", "Ready") }
        return L("Encore quelques réglages", "A few things to set up")
    }

    private var subtitle: String {
        if model.isSetUp, let message = model.blockMessage { return message }
        if let name = model.readerName { return name }
        return model.hasLookedForReader
            ? L("Aucun lecteur d'empreintes trouvé.", "No fingerprint reader found.")
            : L("Recherche du lecteur…", "Looking for the reader…")
    }

    private var glanceWarning: some View {
        Section {
            LabeledContent {
                Button(L("Quitter Glance", "Quit Glance")) { model.quitGlance() }
            } label: {
                Text(L("Glance est ouvert", "Glance is running"))
                Text(L("Les deux apps se gêneraient : Empreinte attend que Glance soit fermé.",
                       "The two apps would conflict: Empreinte waits until Glance is closed."))
            }
        }
    }

    private var readerWarning: some View {
        Section {
            LabeledContent {
                if model.isCheckingReader {
                    ProgressView().controlSize(.small)
                } else {
                    Button(L("Réessayer", "Try Again")) { model.checkReader() }
                }
            } label: {
                Text(L("Le lecteur ne répond plus", "The reader does not answer"))
                Text(L("Éteins le Mac (un redémarrage ne suffit pas), attends dix secondes, puis rallume-le. Un lecteur externe : débranche-le et rebranche-le.",
                       "Shut the Mac down (a restart is not enough), wait ten seconds, then turn it on again. An external reader: unplug it and plug it in again."))
            }
        }
    }

    private func newVersion(_ version: String) -> some View {
        Section {
            LabeledContent {
                Button(L("Installer", "Install")) { Task { await updater.install() } }
            } label: {
                Text(L("La version \(version) est disponible", "Version \(version) is available"))
            }
        }
    }

    // MARK: - Permission and password

    private var accessibility: some View {
        Section {
            LabeledContent {
                Button(L("Autoriser…", "Allow…")) { model.requestAccessibility() }
            } label: {
                Text(L("Accessibilité", "Accessibility"))
                Text(L("Pour saisir le mot de passe à ta place.", "To type the password for you."))
            }
        }
    }

    @ViewBuilder
    private var password: some View {
        Section {
            if model.hasPassword && !model.isChangingPassword {
                LabeledContent {
                    if model.isOpeningVault {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(L("Autoriser…", "Allow…")) { model.openVault() }
                    }
                } label: {
                    Text(L("Accès au trousseau", "Access to the keychain"))
                    Text(model.isOpeningVault
                        ? L("macOS te demande l'accès au trousseau : choisis « Toujours autoriser ».",
                            "macOS asks for access to the keychain: choose “Always Allow”.")
                        : L("Empreinte n'a pas accès au trousseau et ne peut rien déverrouiller.",
                            "Empreinte has no access to the keychain and can't unlock anything."))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Mot de passe du Mac", "Mac password"))
                    HStack {
                        SecureField(L("Mot de passe", "Password"), text: $model.passwordInput)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.savePassword() }
                        Button(L("Enregistrer", "Save")) { model.savePassword() }
                            .disabled(model.passwordInput.isEmpty || model.isCheckingPassword)
                        if model.isChangingPassword {
                            Button(L("Annuler", "Cancel")) {
                                model.passwordInput = ""
                                model.isChangingPassword = false
                            }
                        }
                    }
                    if let error = model.passwordError {
                        Text(error).font(.callout).foregroundStyle(.red)
                    } else {
                        Text(L("Gardé dans ton trousseau, sur ce Mac uniquement.", "Kept in your keychain, on this Mac only."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Fingers

    private var improve: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Ton doigt passe mal ?", "Trouble with your finger?"))
                Text(L("Il a été refusé plusieurs fois, puis ton mot de passe était bon. La peau change avec le froid ou une coupure : dix touchers suffisent pour que l'app s'y fasse.",
                       "It was refused several times, then your password was right. Skin changes with cold weather or a cut: ten touches are enough for the app to get used to it."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if model.fingers.count == 1 {
                        Button(L("Améliorer…", "Improve…")) { model.beginImproving(model.fingers[0]) }
                    } else {
                        Menu(L("Améliorer…", "Improve…")) {
                            ForEach(model.fingers) { finger in Button(finger.name) { model.beginImproving(finger) } }
                        }
                        .fixedSize()
                    }
                    Button(L("Ignorer", "Dismiss")) { preferences.suggestsImproving = false }
                }
                .disabled(model.isTesting)
            }
        }
    }

    private var fingers: some View {
        Section(L("Doigts", "Fingers")) {
            ForEach(model.fingers) { finger in
                HStack(spacing: 12) {
                    FingerprintGlyphView(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(finger.name)
                        if let action = preferences.fingerActions[finger.id] {
                            Text(action.label).font(.callout).foregroundStyle(.secondary)
                        }
                        if model.hasToBeAddedAgain(finger) {
                            Text(L("Ton lecteur est mieux géré qu'avant : ajoute ce doigt à nouveau, puis supprime celui-ci.",
                                   "Your reader is better supported now: add this finger again, then delete this one."))
                                .font(.callout)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    fingerMenu(finger)
                }
                .disabled(model.isTesting)
            }
            HStack {
                Button(model.fingers.isEmpty ? L("Ajouter un doigt…", "Add a finger…") : L("Ajouter…", "Add…")) {
                    model.beginEnrollment()
                }
                .disabled(model.isTesting)
                if !model.fingers.isEmpty {
                    Button(model.isTesting ? L("Arrêter", "Stop") : L("Tester", "Test")) { model.test() }
                }
                Spacer()
                if let message = model.testMessage {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func fingerMenu(_ finger: Finger) -> some View {
        Menu {
            if model.canImprove {
                Button(L("Améliorer ce doigt…", "Improve this finger…")) { model.beginImproving(finger) }
            }
            if model.canUseActions {
                Section(L("Quand le Mac est déverrouillé, ce doigt…", "While the Mac is unlocked, this finger…")) {
                    actionButton(L("Ne fait rien", "Does nothing"), nil, finger)
                    actionButton(L("Verrouille l'écran", "Locks the screen"), .lockScreen, finger)
                    Menu(L("Lance un raccourci", "Runs a Shortcut")) {
                        ForEach(model.shortcuts, id: \.self) { actionButton($0, .shortcut($0), finger) }
                        if model.shortcuts.isEmpty { Text(L("Aucun raccourci", "No Shortcut")) }
                    }
                    Button(L("Ouvre une app…", "Opens an app…")) { chooseApp(for: finger) }
                }
            }
            Button(L("Supprimer ce doigt…", "Delete this finger…"), role: .destructive) { model.delete(finger) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("Options", "Options"))
    }

    private func actionButton(_ title: String, _ action: FingerAction?, _ finger: Finger) -> some View {
        Button {
            model.setAction(action, for: finger)
        } label: {
            if preferences.fingerActions[finger.id] == action {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func chooseApp(for finger: Finger) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        if panel.runModal() == .OK, let url = panel.url { model.setAction(.app(url.path), for: finger) }
    }

    // MARK: - Uses

    private var uses: some View {
        Section(L("Utiliser le doigt pour", "Use a finger for")) {
            Toggle(isOn: $preferences.unlocksScreen) {
                Text(L("Déverrouiller l'écran", "Unlocking the screen"))
            }
            .onChange(of: preferences.unlocksScreen) { model.lockScreen.preferencesChanged() }

            Toggle(isOn: $preferences.answersPrompts) {
                Text(L("Les fenêtres de mot de passe de macOS", "macOS password windows"))
                Text(L("Réglages, installations, mots de passe des navigateurs.", "Settings, installers, browser passwords."))
            }
            .onChange(of: preferences.answersPrompts) { model.prompts.preferencesChanged() }

            SudoToggle(model: model)
            if model.sudo == .otherFingers || model.sudo == .oldProgram {
                LabeledContent {
                    Button(L("Mettre à jour…", "Update…")) {
                        model.changeSudo(model.sudo == .oldProgram ? .updateProgram : .install)
                    }
                    .disabled(model.isChangingSudo)
                } label: {
                    Text(model.sudo == .otherFingers
                        ? L("Tes doigts ont changé : mets sudo à jour pour que le Terminal suive.",
                            "Your fingers changed: update sudo so that Terminal follows.")
                        : L("L'app a changé : mets sudo à jour pour que le Terminal suive.",
                            "The app changed: update sudo so that Terminal follows."))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: - Advanced

    private var advanced: some View {
        Section {
            Button {
                withAnimation { model.showsAdvanced.toggle() }
            } label: {
                HStack {
                    Text(L("Avancé", "Advanced"))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(model.showsAdvanced ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if model.showsAdvanced { advancedRows }
        }
    }

    @ViewBuilder
    private var advancedRows: some View {
        Group {
            Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                Text(L("Ouvrir Empreinte au démarrage", "Open Empreinte at login"))
            }
            Toggle(isOn: $preferences.showsIndicator) {
                Text(L("Afficher l'empreinte pendant l'attente", "Show the fingerprint while waiting"))
            }
            Toggle(isOn: $preferences.playsSound) {
                Text(L("Jouer un son quand le doigt est reconnu", "Play a sound when a finger is recognized"))
            }
            LabeledContent {
                Button(L("Changer…", "Change…")) { model.isChangingPassword = true }
                    .disabled(!model.hasPassword || model.isChangingPassword)
            } label: {
                Text(L("Mot de passe du Mac", "Mac password"))
                Text(L("Gardé dans ton trousseau.", "Kept in your keychain."))
            }
            updates
            help
        }
    }

    @ViewBuilder
    private var updates: some View {
        Picker(L("Quand une nouvelle version sort", "When a new version is out"), selection: $preferences.updateMode) {
            ForEach(UpdateMode.allCases) { Text($0.label).tag($0) }
        }
        LabeledContent {
            switch updater.state {
            case .checking, .installing:
                ProgressView().controlSize(.small)
            case .available:
                Button(L("Installer", "Install")) { Task { await updater.install() } }
            case .idle, .upToDate, .failed:
                Button(L("Rechercher", "Check Now")) { Task { await updater.check() } }
            }
        } label: {
            Text(L("Empreinte \(EmpreinteApp.version) bêta", "Empreinte \(EmpreinteApp.version) beta"))
            if let updateStatus { Text(updateStatus) }
        }
    }

    private var updateStatus: String? {
        switch updater.state {
        case .idle: return nil
        case .checking: return L("Recherche…", "Checking…")
        case .upToDate: return L("C'est la dernière version.", "This is the latest version.")
        case .available(let version): return L("La version \(version) est disponible.", "Version \(version) is available.")
        case .installing(let version): return L("Installation de la version \(version)…", "Installing version \(version)…")
        case .failed(let reason): return reason
        }
    }

    private var help: some View {
        LabeledContent {
            Button(hasCopiedDiagnostic ? L("Copié", "Copied") : L("Copier", "Copy")) { copyDiagnostic() }
            Button(L("Signaler…", "Report…")) {
                if let page = URL(string: "https://github.com/thymidin/Empreinte/issues/new/choose") { NSWorkspace.shared.open(page) }
            }
        } label: {
            Text(L("Diagnostic", "Diagnostic"))
            Text(L("Lecteur, appareils USB et journal. Ni mot de passe ni empreinte.",
                   "Reader, USB devices and log. No password, no fingerprint."))
        }
    }

    private func copyDiagnostic() {
        let settings = "Accessibility \(model.hasAccessibility), password \(model.hasPassword), keychain \(model.isVaultReady), "
            + "fingers \(model.fingers.count), actions \(preferences.fingerActions.count), sudo \(model.sudo), "
            + "reader stuck \(model.isReaderStuck)"
        Task {
            let text = await Task.detached { Diagnostic.text(settings: settings) }.value
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            hasCopiedDiagnostic = true
            try? await Task.sleep(for: .seconds(3))
            hasCopiedDiagnostic = false
        }
    }
}
