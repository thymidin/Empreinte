//
//  OnboardingView.swift
//  Empreinte
//
//  The first launch, one thing at a time. The print fills in as it goes.
//

import SwiftUI

struct OnboardingView: View {
    @Bindable var model: AppModel

    enum Step: Int, CaseIterable {
        case welcome, accessibility, password, finger, finish
    }

    @State private var step = Step.welcome

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            FingerprintGlyphView(size: 104, progress: Double(step.rawValue) / 4, showsCheckmark: step == .finish, fillDuration: 0.7)
                .padding(.bottom, 26)
            Text(title)
                .font(.title.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.bottom, 10)
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            controls
                .frame(maxWidth: 360)
                .frame(height: 132)
            Spacer(minLength: 0)
            footer
        }
        .padding(28)
        .frame(width: 520, height: 540)
        .id(step)
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        .animation(.easeInOut(duration: 0.3), value: step)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $model.isSheetShown, onDismiss: { model.sheetDidClose() }) { FingerSheet(model: model) }
    }

    private var title: String {
        switch step {
        case .welcome: return L("Bienvenue dans Empreinte", "Welcome to Empreinte")
        case .accessibility: return L("Laisse Empreinte écrire", "Let Empreinte type")
        case .password: return L("Le mot de passe de ton Mac", "Your Mac password")
        case .finger: return L("Ajoute un doigt", "Add a finger")
        case .finish: return L("C'est prêt", "All set")
        }
    }

    private var text: String {
        switch step {
        case .welcome:
            return L("Ton doigt remplacera le mot de passe sur l'écran verrouillé et dans les fenêtres de macOS. Trois réglages, deux minutes.",
                     "Your finger will replace the password on the lock screen and in macOS windows. Three settings, two minutes.")
        case .accessibility:
            return L("Quand ton doigt est reconnu, Empreinte saisit le mot de passe à ta place. macOS te demande de l'autoriser.",
                     "When it recognizes your finger, Empreinte types the password for you. macOS asks you to allow it.")
        case .password:
            return L("Il reste dans le trousseau de ce Mac et n'en sort jamais.",
                     "It stays in the keychain of this Mac and never leaves it.")
        case .finger:
            return L("Celui que tu poses le plus naturellement. Tu pourras en ajouter d'autres.",
                     "The one that feels most natural. You can add others later.")
        case .finish:
            return L("Verrouille ton Mac avec ⌃⌘Q et pose ton doigt. Le mot de passe reste demandé après un redémarrage.",
                     "Lock your Mac with ⌃⌘Q and touch the reader. The password is still needed after a restart.")
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch step {
        case .welcome:
            Label(readerText, systemImage: readerIcon)
                .foregroundStyle(model.hasLookedForReader && model.readerName == nil ? Color.orange : Color.secondary)
                .multilineTextAlignment(.leading)
        case .accessibility:
            if model.hasAccessibility {
                doneLabel(L("Autorisé", "Allowed"))
            } else {
                VStack(spacing: 10) {
                    Button(L("Ouvrir les réglages…", "Open Settings…")) { model.requestAccessibility() }.controlSize(.large)
                    Text(L("Active Empreinte dans la liste, puis reviens ici.", "Turn Empreinte on in the list, then come back here."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        case .password:
            if model.hasPassword {
                doneLabel(L("Enregistré", "Saved"))
            } else {
                VStack(spacing: 8) {
                    HStack {
                        SecureField(L("Mot de passe", "Password"), text: $model.passwordInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.savePassword() }
                        Button(L("Enregistrer", "Save")) { model.savePassword() }
                            .disabled(model.passwordInput.isEmpty || model.isCheckingPassword)
                    }
                    if let error = model.passwordError { Text(error).font(.callout).foregroundStyle(.red) }
                }
            }
        case .finger:
            VStack(spacing: 12) {
                if let finger = model.fingers.first { doneLabel(finger.name) }
                Button(model.fingers.isEmpty ? L("Commencer…", "Start…") : L("Ajouter un autre doigt…", "Add another finger…")) {
                    model.beginEnrollment()
                }
                .controlSize(.large)
            }
        case .finish:
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                    Text(L("Ouvrir Empreinte au démarrage", "Open Empreinte at login"))
                }
                SudoToggle(model: model)
            }
        }
    }

    private func doneLabel(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    }

    private var readerText: String {
        if let name = model.readerName { return name }
        return model.hasLookedForReader
            ? L("Aucun lecteur d'empreintes pris en charge n'a été trouvé.", "No supported fingerprint reader was found.")
            : L("Recherche du lecteur…", "Looking for the reader…")
    }

    private var readerIcon: String {
        model.hasLookedForReader && model.readerName == nil ? "exclamationmark.triangle" : model.readerName == nil ? "magnifyingglass" : "checkmark.circle"
    }

    private var canContinue: Bool {
        switch step {
        case .welcome, .finish: return true
        case .accessibility: return model.hasAccessibility
        case .password: return model.hasPassword
        case .finger: return !model.fingers.isEmpty
        }
    }

    private var footer: some View {
        HStack {
            Button(step == .welcome || step == .finish ? "" : L("Plus tard", "Later")) { model.endOnboarding() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(step == .welcome || step == .finish)
                .frame(width: 110, alignment: .leading)
            Spacer()
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { other in
                    Circle()
                        .fill(other == step ? FingerprintGlyphView.ridgeColor : Color.gray.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            Spacer()
            Button(step == .finish ? L("Terminer", "Finish") : L("Continuer", "Continue")) {
                if let next = Step(rawValue: step.rawValue + 1) { step = next } else { model.endOnboarding() }
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.large)
            .disabled(!canContinue)
            .frame(width: 110, alignment: .trailing)
        }
    }
}

/// Turning it on or off takes an administrator: macOS asks for it.
struct SudoToggle: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack {
            Toggle(isOn: Binding(
                get: { model.sudo != .off },
                set: { model.changeSudo($0 ? .install : .uninstall) }
            )) {
                Text(L("La commande sudo du Terminal", "The sudo command in Terminal"))
                if let error = model.sudoError { Text(error) }
            }
            .disabled(model.isChangingSudo || model.fingers.isEmpty && model.sudo == .off)
        }
    }
}
