//
//  EnrollView.swift
//  Empreinte
//
//  The sheet that asks who you are, then adds a finger: the print fills in where the reader has seen the finger, next to a
//  drawing of the next place to put it.
//

import SwiftUI

/// One of the parts of the finger asked for in turn. A tiny sensor would otherwise only ever see the middle.
enum FingerZone: Int, CaseIterable {
    case centre, tip, left, right, usual

    /// The zone asked for after `step` touches out of `total`.
    static func asked(step: Int, total: Int) -> FingerZone {
        FingerZone(rawValue: min(step * allCases.count / max(total, 1), allCases.count - 1)) ?? .usual
    }

    /// How much of this zone is done, 0...1.
    func progress(step: Int, total: Int) -> Double {
        let perZone = Double(max(total, 1)) / Double(Self.allCases.count)
        return min(max((Double(step) - Double(rawValue) * perZone) / perZone, 0), 1)
    }

    /// Where it is on the drawn print, in a unit square, and how large.
    var spot: (x: Double, y: Double, radius: Double) {
        switch self {
        case .centre: return (0.50, 0.50, 0.27)
        case .tip: return (0.50, 0.14, 0.38)
        case .left: return (0.16, 0.60, 0.40)
        case .right: return (0.84, 0.60, 0.40)
        case .usual: return (0.50, 0.55, 0.90)
        }
    }

    /// How far the finger has to move so that the reader is under this zone, as a part of its width, and how much to roll it.
    var fingerMove: (x: Double, y: Double, angle: Double) {
        switch self {
        case .centre, .usual: return (0, 0, 0)
        case .tip: return (0, 0.42, 0)
        case .left: return (0.30, 0, 9)
        case .right: return (-0.30, 0, -9)
        }
    }

    var hint: String {
        switch self {
        case .centre: return L("Pose le milieu du doigt, puis relève-le.", "Touch with the middle of your finger, then lift it.")
        case .tip: return L("Maintenant, plutôt le bout du doigt.", "Now closer to the tip.")
        case .left: return L("Maintenant, le côté gauche du doigt.", "Now the left side of the finger.")
        case .right: return L("Maintenant, le côté droit du doigt.", "Now the right side of the finger.")
        case .usual: return L("Pour finir, comme tu le poses d'habitude.", "Finally, the way you usually place it.")
        }
    }
}

/// The print, colored where the finger has already been seen. The reader does not tell where it was really touched: these are
/// the zones that were asked for.
private struct ZonedGlyph: View {
    let size: CGFloat
    let step: Int
    let total: Int
    let isDone: Bool

    var body: some View {
        ZStack {
            FingerprintGlyphView(size: size, progress: 0, showsCheckmark: isDone)
            FingerprintGlyphView(size: size, progress: 1, trackColor: .clear)
                .mask {
                    ZStack {
                        ForEach(FingerZone.allCases, id: \.self) { zone in
                            let radius = size * zone.spot.radius
                            Circle()
                                .frame(width: radius * 2, height: radius * 2)
                                .scaleEffect(max(zone.progress(step: step, total: total), 0.001))
                                .position(x: size * zone.spot.x, y: size * zone.spot.y)
                        }
                    }
                }
                .opacity(isDone ? 0 : 1)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.35), value: step)
    }
}

/// A fingertip above the reader, moved to the place asked for.
private struct FingerGuide: View {
    let zone: FingerZone
    let size: CGFloat

    var body: some View {
        let width = size * 0.56
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.07, style: .continuous)
                .fill(Color.primary.opacity(0.10))
            RoundedRectangle(cornerRadius: size * 0.07, style: .continuous)
                .strokeBorder(FingerprintGlyphView.ridgeColor, lineWidth: 2)
        }
        .frame(width: size * 0.30, height: size * 0.34)
        .overlay {
            Fingertip()
                .fill(Color.primary.opacity(0.13))
                .overlay { Fingertip().stroke(Color.primary.opacity(0.35), lineWidth: 1.5) }
                .frame(width: width, height: size * 1.05)
                .rotationEffect(.degrees(zone.fingerMove.angle))
                .offset(x: width * zone.fingerMove.x, y: size * 0.20 + width * zone.fingerMove.y)
                .animation(.spring(response: 0.5, dampingFraction: 0.75), value: zone)
        }
        .frame(width: size, height: size)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// Seen from above: a rounded tip and straight sides that leave the drawing at the bottom.
private struct Fingertip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = rect.width / 2
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius * 1.15))
        path.addCurve(
            to: CGPoint(x: rect.midX, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + radius * 0.45),
            control2: CGPoint(x: rect.midX - radius * 0.62, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius * 1.15),
            control1: CGPoint(x: rect.midX + radius * 0.62, y: rect.minY),
            control2: CGPoint(x: rect.maxX, y: rect.minY + radius * 0.45))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

struct EnrollView: View {
    @Bindable var model: AppModel

    private var isReading: Bool { model.enrollment == .reading }

    var body: some View {
        VStack(spacing: 18) {
            Text(title).font(.title3.weight(.semibold))
            HStack(spacing: 34) {
                ZonedGlyph(size: 132, step: model.enrollment == .choosing ? 0 : model.enrollStep, total: model.enrollTotal,
                           isDone: model.enrollment == .done)
                if isReading, !model.enrollSlides {
                    FingerGuide(zone: .asked(step: model.enrollStep, total: model.enrollTotal), size: 132)
                        .transition(.opacity)
                }
            }
            .frame(height: 140)
            .animation(.easeInOut(duration: 0.25), value: isReading)

            VStack(spacing: 6) {
                Text(message)
                    .foregroundStyle(model.enrollWasUnclear && isReading ? Color.orange : Color.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if isReading {
                    Text("\(model.enrollStep) / \(model.enrollTotal)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 58, alignment: .top)

            if model.enrollment == .choosing, model.improving == nil {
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
        .frame(width: 420)
    }

    private var title: String {
        switch model.enrollment {
        case .choosing where model.improving != nil: return model.fingerName
        case .choosing: return L("Ajouter un doigt", "Add a finger")
        case .reading: return model.fingerName
        case .failed: return L("Enregistrement interrompu", "Enrollment stopped")
        case .done: return model.improving == nil ? L("Doigt enregistré", "Finger added") : L("Doigt amélioré", "Finger improved")
        }
    }

    private var message: String {
        switch model.enrollment {
        case .choosing where model.improving != nil:
            return L("Dix touchers de plus, avec ta peau telle qu'elle est aujourd'hui. Ce que l'app connaît déjà est gardé.",
                     "Ten more touches, with your skin as it is today. What the app already knows is kept.")
        case .choosing:
            return L("Tu présenteras ce doigt plusieurs fois. Suis les indications : elles disent comment le placer.",
                     "You will use this finger several times. Follow the directions: they say how to place it.")
        case .reading where model.enrollSlides:
            return model.enrollWasUnclear
                ? L("Mal lu. Glisse un peu plus lentement, sans appuyer.", "Not read clearly. Slide a little slower, without pressing.")
                : L("Fais glisser le doigt lentement sur le lecteur, de la première phalange vers le bout.",
                    "Slide your finger slowly over the reader, from the first joint to the tip.")
        case .reading:
            if model.enrollWasUnclear { return L("Mal lu. Repose le doigt bien à plat.", "Not read clearly. Place your finger flat.") }
            return FingerZone.asked(step: model.enrollStep, total: model.enrollTotal).hint
        case .failed(let reason):
            return reason
        case .done:
            return L("Il est prêt à être utilisé.", "It is ready to use.")
        }
    }
}

/// Anyone passing by an unlocked Mac could otherwise add their own finger.
struct AuthorizeView: View {
    @Bindable var model: AppModel
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 16) {
            FingerprintGlyphView(size: 72, progress: model.canAuthorizeWithFinger ? 1 : 0)
            Text(L("C'est bien toi ?", "Is it you?")).font(.title3.weight(.semibold))
            Text(model.authorizationMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(height: 36, alignment: .top)
            SecureField(L("Mot de passe du Mac", "Mac password"), text: $model.authorizationInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($isTyping)
                .onSubmit { model.authorizeWithPassword() }
            HStack {
                Button(L("Annuler", "Cancel")) { model.endAuthorization() }.keyboardShortcut(.cancelAction)
                Button(L("Continuer", "Continue")) { model.authorizeWithPassword() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.authorizationInput.isEmpty || model.isCheckingAuthorization)
            }
        }
        .padding(28)
        .frame(width: 420)
        .onAppear { isTyping = true }
    }
}

/// One sheet for both, so that one follows the other without closing.
struct FingerSheet: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.isAuthorizing { AuthorizeView(model: model) } else { EnrollView(model: model) }
    }
}
