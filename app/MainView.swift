//
//  MainView.swift
//  Empreinte
//

import SwiftUI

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
            setup
            fingers
            options
            updates
            help
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .frame(minHeight: 420, idealHeight: 680)
        .sheet(isPresented: $model.isEnrolling, onDismiss: { model.endEnrollment() }) {
            EnrollView(model: model)
        }
    }

    // MARK: - Status

    private var header: some View {
        Section {
            HStack(spacing: 16) {
                FingerprintGlyphView(size: 54, progress: model.isSetUp ? 1 : 0.35)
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
        if model.blockMessage != nil || model.isReaderStuck, model.isSetUp { return L("En pause", "Paused") }
        return model.isSetUp
            ? L("Tout est prêt", "Ready")
            : L("Encore quelques réglages", "A few things to set up")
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

    // MARK: - Setup

    private var setup: some View {
        Section(L("Autorisation et mot de passe", "Permission and password")) {
            LabeledContent {
                if model.hasAccessibility {
                    done
                } else {
                    Button(L("Autoriser…", "Allow…")) { model.requestAccessibility() }
                }
            } label: {
                Text(L("Accessibilité", "Accessibility"))
                Text(L("Pour saisir le mot de passe à ta place.", "To type the password for you."))
            }

            if model.hasPassword && !model.isChangingPassword {
                LabeledContent {
                    HStack(spacing: 10) {
                        if model.isVaultReady {
                            done
                        } else if model.isOpeningVault {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(L("Autoriser…", "Allow…")) { model.openVault() }
                        }
                        Button(L("Changer…", "Change…")) { model.isChangingPassword = true }
                    }
                } label: {
                    Text(L("Mot de passe du Mac", "Mac password"))
                    Text(passwordStatus)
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

    private var passwordStatus: String {
        if model.isVaultReady { return L("Gardé dans ton trousseau.", "Kept in your keychain.") }
        return model.isOpeningVault
            ? L("macOS te demande l'accès au trousseau : choisis « Toujours autoriser ».",
                "macOS asks for access to the keychain: choose “Always Allow”.")
            : L("Empreinte n'a pas accès au trousseau et ne peut rien déverrouiller.",
                "Empreinte has no access to the keychain and can't unlock anything.")
    }

    private var done: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityLabel(L("Fait", "Done"))
    }

    // MARK: - Fingers

    private var fingers: some View {
        Section(L("Doigts", "Fingers")) {
            ForEach(model.fingers) { finger in
                LabeledContent(finger.name) {
                    Button(L("Supprimer", "Delete"), role: .destructive) { model.delete(finger) }
                        .disabled(model.isTesting)
                }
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

    // MARK: - Options

    private var options: some View {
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

            LabeledContent {
                HStack(spacing: 10) {
                    if model.isChangingSudo { ProgressView().controlSize(.small) }
                    switch model.sudo {
                    case .off:
                        Button(L("Activer…", "Turn on…")) { model.changeSudo(.install) }
                    case .on:
                        Button(L("Désactiver…", "Turn off…")) { model.changeSudo(.uninstall) }
                    case .otherFingers, .oldProgram:
                        Button(L("Mettre à jour…", "Update…")) {
                            model.changeSudo(model.sudo == .oldProgram ? .updateProgram : .install)
                        }
                        Button(L("Désactiver…", "Turn off…")) { model.changeSudo(.uninstall) }
                    }
                }
                .disabled(model.isChangingSudo || model.fingers.isEmpty && model.sudo == .off)
            } label: {
                Text(L("La commande sudo du Terminal", "The sudo command in Terminal"))
                Text(sudoStatus)
            }

            Toggle(isOn: $preferences.showsIndicator) {
                Text(L("Afficher l'empreinte pendant l'attente", "Show the fingerprint while waiting"))
            }
            Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                Text(L("Ouvrir Empreinte au démarrage", "Open Empreinte at login"))
            }
        }
    }

    private var sudoStatus: String {
        if let error = model.sudoError { return error }
        switch model.sudo {
        case .off: return L("Désactivé.", "Off.")
        case .on: return L("Activé.", "On.")
        case .otherFingers: return L("Tes doigts ont changé : clique sur Mettre à jour pour que le Terminal suive.",
                                      "Your fingers changed: click Update so Terminal follows.")
        case .oldProgram: return L("L'app a changé : clique sur Mettre à jour pour que le Terminal suive.",
                                    "The app changed: click Update so Terminal follows.")
        }
    }
}

// MARK: - Help

private extension MainView {
    var help: some View {
        Section(L("Un problème ?", "Something wrong?")) {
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
    }

    func copyDiagnostic() {
        let settings = "Accessibility \(model.hasAccessibility), password \(model.hasPassword), keychain \(model.isVaultReady), "
            + "fingers \(model.fingers.count), sudo \(model.sudo), reader stuck \(model.isReaderStuck)"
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

// MARK: - Updates

private extension MainView {
    var updates: some View {
        Section(L("Mises à jour", "Updates")) {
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
    }

    var updateStatus: String? {
        switch updater.state {
        case .idle: return nil
        case .checking: return L("Recherche…", "Checking…")
        case .upToDate: return L("C'est la dernière version.", "This is the latest version.")
        case .available(let version): return L("La version \(version) est disponible.", "Version \(version) is available.")
        case .installing(let version): return L("Installation de la version \(version)…", "Installing version \(version)…")
        case .failed(let reason): return reason
        }
    }
}

// MARK: - Enrollment

private struct EnrollView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Text(title).font(.title3.weight(.semibold))
            FingerprintGlyphView(size: 120, progress: progress, showsCheckmark: model.enrollment == .done)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(height: 52, alignment: .top)

            if model.enrollment == .choosing {
                Picker(L("Doigt", "Finger"), selection: $model.fingerName) {
                    ForEach(AppModel.fingerNames, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 240)
            }

            HStack {
                switch model.enrollment {
                case .choosing:
                    Button(L("Annuler", "Cancel")) { model.endEnrollment() }.keyboardShortcut(.cancelAction)
                    Button(L("Commencer", "Start")) { model.startReading() }.keyboardShortcut(.defaultAction)
                case .reading:
                    Button(L("Annuler", "Cancel")) { model.endEnrollment() }.keyboardShortcut(.cancelAction)
                case .failed:
                    Button(L("Fermer", "Close")) { model.endEnrollment() }.keyboardShortcut(.cancelAction)
                    Button(L("Recommencer", "Try again")) { model.startReading() }.keyboardShortcut(.defaultAction)
                case .done:
                    Button(L("Terminé", "Done")) { model.endEnrollment() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28)
        .frame(width: 380)
    }

    private var progress: Double {
        switch model.enrollment {
        case .choosing: return 0
        case .reading, .failed: return Double(model.enrollStep) / Double(max(model.enrollTotal, 1))
        case .done: return 1
        }
    }

    private var title: String {
        switch model.enrollment {
        case .choosing: return L("Ajouter un doigt", "Add a finger")
        case .reading: return model.fingerName
        case .failed: return L("Enregistrement interrompu", "Enrollment stopped")
        case .done: return L("Doigt enregistré", "Finger added")
        }
    }

    private var message: String {
        switch model.enrollment {
        case .choosing:
            return L("Tu poseras ce doigt une vingtaine de fois. Plus tu varies la position, mieux il sera reconnu.",
                     "You will touch the reader about twenty times. The more you vary the position, the better.")
        case .reading:
            if model.enrollWasUnclear { return L("Mal lu. Repose le doigt bien à plat.", "Not read clearly. Place your finger flat.") }
            if model.enrollStep == 0 { return L("Pose le doigt sur le lecteur, puis relève-le.", "Touch the reader, then lift your finger.") }
            let count = "\(model.enrollStep)/\(model.enrollTotal)"
            return hint + "\n" + count
        case .failed(let reason):
            return reason
        case .done:
            return L("Il est prêt à être utilisé.", "It is ready to use.")
        }
    }

    /// Asks for the parts of the finger that a tiny sensor would otherwise never see.
    private var hint: String {
        switch model.enrollStep * 5 / max(model.enrollTotal, 1) {
        case 0: return L("Repose-le au centre.", "Again, in the centre.")
        case 1: return L("Maintenant, plutôt le bout du doigt.", "Now closer to the tip.")
        case 2: return L("Maintenant, le côté gauche du doigt.", "Now the left side of the finger.")
        case 3: return L("Maintenant, le côté droit du doigt.", "Now the right side of the finger.")
        default: return L("Pour finir, comme tu le poses d'habitude.", "Finally, the way you usually place it.")
        }
    }
}
