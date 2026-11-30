import SwiftUI
import UIKit
import AVFoundation
import Combine

/// Translate Live : maquette iPhone paysage validée (FR en haut, HE en bas).
@available(iOS 16.2, *)
public struct LiveTranslationView: View {
    @ObservedObject private var session = LiveTranslationSession.shared
    @ObservedObject private var watch = SarahWatchBridge.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showSettings = false
    @State private var showKeyboardNotice = false
    private enum AudioChoice { case watch, headphones }
    @State private var choice: AudioChoice?
    @State private var showTranscript = false
    @State private var watchRequested = false
    @State private var watchRequestTime: Date?
    @State private var textOnly = false
    @State private var headphonesMode = false
    private let devicePoll = Timer.publish(every: 0.6, on: .main, in: .common).autoconnect()

    public init() {}

    private var items: [LiveTranscriptItem] { session.items.filter { $0.isSpeech } }
    private var french: String {
        items.map(\.translatedText).filter { !$0.isEmpty }.joined(separator: " ")
    }
    private var hebrew: String {
        items.map(\.originalText).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            if showTranscript || session.isActive {
            VStack(spacing: 0) {
                header.frame(height: landscape ? 42 : 58)
                VStack(spacing: 0) {
                    panel(label: "🇫🇷  FRANÇAIS", content: french,
                          placeholder: "La traduction s'affichera ici",
                          color: Color(red: 0.008, green: 0.02, blue: 0.075),
                          direction: .leftToRight)
                    Rectangle().fill(Color.cyan).frame(height: 1)
                    panel(label: "🇮🇱  HÉBREU", content: hebrew,
                          placeholder: "הטקסט יופיע כאן",
                          color: Color(red: 0.015, green: 0.21, blue: 0.63),
                          direction: .rightToLeft)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                footer.frame(height: landscape ? 54 : 74)
            }
            .padding(.horizontal, landscape ? 9 : 12)
            .background(Color.black.ignoresSafeArea())
            } else {
                deviceMenu(height: geometry.size.height)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            SarahTranslationOrientation.setLive(true)
            if session.isActive { showTranscript = true }
        }
        .onReceive(devicePoll) { _ in
            if !showTranscript { checkDevices() }
            if headphonesMode && session.isActive && session.languagePair.isVoiceEnabled && !LiveTranslationSession.headphonesConnected {
                session.toggleVoice()
                session.setWatchError("Écouteurs déconnectés : texte uniquement.")
            }
        }
        .onChange(of: session.isActive) { active in
            if active { showTranscript = true }
        }
        .onDisappear {
            if session.microphoneSource != .watch { session.stop() }
            SarahTranslationOrientation.setLive(false)
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                Form {
                    LabeledContent("Microphone", value: session.microphoneSource.rawValue)
                    LabeledContent("Apple Watch", value: watch.isWatchInstalled
                                   ? (watch.isWatchReachable ? "Connectée" : "Non joignable")
                                   : "Non détectée")
                    LabeledContent("Reconnaissance", value: session.recognitionModeLabel)
                    if !textOnly {
                    Toggle("Lire le français", isOn: Binding(
                        get: { session.languagePair.isVoiceEnabled },
                        set: { _ in session.toggleVoice() }))
                    }
                    Button("Inverser les langues") { session.swapLanguages() }
                    Button("Effacer la transcription") { session.clearTranscript() }
                }
                .navigationTitle("Translate Live")
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { showSettings = false }
                }}
            }
            .presentationDetents([.medium])
        }
        .alert("Clavier", isPresented: $showKeyboardNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("La saisie clavier arrive dans une prochaine version.")
        }
    }


    private func checkDevices() {
        guard !session.isActive else { showTranscript = true; return }
        switch choice {
        case .watch:
            if let time = watchRequestTime, Date().timeIntervalSince(time) > 15 {
                watchRequested = false
                watchRequestTime = nil
            }
            if watch.isWatchInstalled && watch.isWatchReachable && !watchRequested {
                watchRequested = SarahWatchBridge.shared.requestStart()
                watchRequestTime = watchRequested ? Date() : nil
            }
        case .headphones:
            if LiveTranslationSession.headphonesConnected {
                headphonesMode = true
                showTranscript = true
                session.startPhone(voiceEnabled: true, headphonesOnly: true)
            }
        case nil: break
        }
    }

    private func startTextOnly() {
        choice = nil
        if watchRequested { SarahWatchBridge.shared.requestStop() }
        watchRequested = false
        watchRequestTime = nil
        textOnly = true
        headphonesMode = false
        showTranscript = true
        session.startPhone(voiceEnabled: false)
    }

    private func deviceMenu(height: CGFloat) -> some View {
        let compact = height < 350
        return VStack(spacing: compact ? 7 : 12) {
            HStack(spacing: 9) {
                Button {
                    if watchRequested { SarahWatchBridge.shared.requestStop() }
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 36)
                }
                Spacer()
                Image(systemName: "waveform").foregroundStyle(.cyan)
                Text("Sarah").font(.system(size: 24, weight: .bold))
                Text("Translate Live").font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.cyan).padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().strokeBorder(.blue.opacity(0.7)))
                Spacer()
                Color.clear.frame(width: 44, height: 1)
            }
            Text("Comment voulez-vous écouter la traduction ?")
                .font(.system(size: compact ? 20 : 25, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.65)
            if let choice {
                VStack(spacing: 8) {
                    deviceIllustration(choice).frame(height: compact ? 70 : 94)
                    ProgressView().tint(.cyan)
                    Text(choice == .watch ? "Recherche de votre Apple Watch…" : "Recherche de vos écouteurs…")
                        .font(.headline)
                    Text(choice == .watch ? "Ouvrez Sarah sur la montre." : "Connectez vos écouteurs dans les réglages Bluetooth.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Changer d’appareil") {
                        if watchRequested { SarahWatchBridge.shared.requestStop() }
                        self.choice = nil
                        watchRequested = false
                        watchRequestTime = nil
                    }.buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 18) {
                    deviceCard(.watch, title: "Apple Watch", subtitle: "Micro et contrôle depuis la montre")
                    Image(systemName: "waveform").font(.system(size: 24, weight: .bold)).foregroundStyle(.cyan)
                    deviceCard(.headphones, title: "Écouteurs", subtitle: "Écouter la traduction dans vos écouteurs")
                }.frame(maxHeight: .infinity)
            }
            Button(action: startTextOnly) {
                Label("Plus tard", systemImage: "clock")
                    .font(.system(size: 19, weight: .bold))
                    .frame(maxWidth: 350, minHeight: 44)
                    .background(Capsule().fill(LinearGradient(colors: [.blue.opacity(0.7), .indigo], startPoint: .leading, endPoint: .trailing)))
                    .overlay(Capsule().strokeBorder(.purple.opacity(0.8), lineWidth: 1.5))
            }.buttonStyle(.plain)
            .accessibilityHint("Traduction en texte uniquement, sans voix")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .foregroundStyle(.white)
        .background {
            RadialGradient(colors: [Color(red: 0.06, green: 0.15, blue: 0.36), Color(red: 0.01, green: 0.025, blue: 0.07)], center: .bottom, startRadius: 0, endRadius: 450)
                .ignoresSafeArea()
        }
    }

    private func deviceCard(_ device: AudioChoice, title: String, subtitle: String) -> some View {
        Button {
            HapticService.shared.buttonTap()
            choice = device
            watchRequested = false
            watchRequestTime = nil
            checkDevices()
        } label: {
            VStack(spacing: 5) {
                deviceIllustration(device).frame(maxHeight: 108)
                Text(title).font(.system(size: 22, weight: .bold))
                Text(subtitle).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 22).fill(LinearGradient(colors: [Color(red: 0.02, green: 0.07, blue: 0.16), Color(red: 0.04, green: 0.14, blue: 0.33)], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2))
        }.buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    // Native SwiftUI vector illustrations, no raster images or screenshots.
    private func deviceIllustration(_ device: AudioChoice) -> some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / 140, geo.size.height / 115)
            ZStack {
                if device == .watch {
                    RoundedRectangle(cornerRadius: 13).fill(LinearGradient(colors: [.indigo, .gray.opacity(0.6), .indigo], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 43, height: 112)
                    RoundedRectangle(cornerRadius: 22).fill(LinearGradient(colors: [.white, .gray, .white.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 74, height: 83)
                    RoundedRectangle(cornerRadius: 19).fill(.black).frame(width: 66, height: 75)
                    VStack(spacing: 6) {
                        Text("10:15").font(.system(size: 19, weight: .medium, design: .rounded))
                        Image(systemName: "waveform").font(.system(size: 24)).foregroundStyle(.cyan).shadow(color: .blue, radius: 5)
                    }
                    Capsule().fill(.gray).frame(width: 7, height: 18).offset(x: 39, y: -16)
                } else {
                    RoundedRectangle(cornerRadius: 25).fill(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 115, height: 50).offset(y: -24)
                    RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.78)).frame(width: 106, height: 41).offset(y: -24)
                    ForEach(0..<2) { index in
                        ZStack {
                            Capsule().fill(.white).frame(width: 13, height: 43).offset(y: 13)
                            Ellipse().fill(LinearGradient(colors: [.white, Color(white: 0.83)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 36, height: 28)
                            Capsule().fill(.black).frame(width: 12, height: 4).offset(x: index == 0 ? 5 : -5, y: -5)
                        }.rotationEffect(.degrees(index == 0 ? -25 : 25))
                            .offset(x: index == 0 ? -25 : 25, y: -13)
                    }
                    RoundedRectangle(cornerRadius: 25).fill(LinearGradient(colors: [.white, Color(white: 0.88), Color(white: 0.73)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 118, height: 55).offset(y: 23)
                    Circle().fill(.green).frame(width: 3, height: 3).offset(y: 20)
                }
            }
            .frame(width: 140, height: 115)
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }.accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                session.stop()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            Image(systemName: "infinity")
                .font(.title2.weight(.bold))
                .foregroundStyle(LinearGradient(colors: [.blue, .purple],
                                                startPoint: .leading, endPoint: .trailing))
            Text("Sarahia").font(.headline).lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("LIVE").font(.system(size: 14, weight: .bold))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Color.red.opacity(0.13)))
            .overlay(Capsule().stroke(Color.red.opacity(0.65)))
            Spacer(minLength: 4)
            Image(systemName: "waveform").foregroundStyle(.blue)
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
        }
        .foregroundStyle(.white)
    }

    private func panel(label: String, content: String, placeholder: String,
                       color: Color, direction: LayoutDirection) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.75))
                .padding(.leading, 12).padding(.top, 7)
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    VStack {
                        Text(content.isEmpty ? placeholder : content)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(content.isEmpty ? .white.opacity(0.45) : .white)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 12)
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: .infinity)
                }
                .environment(\.layoutDirection, direction)
                .onChange(of: content) { _ in
                    withAnimation(.easeOut(duration: 0.12)) {
                        reader.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color)
    }

    private var footer: some View {
        HStack {
            // Bouton clavier retiré tant que la saisie au clavier n'existe pas :
            // un bouton sans fonction est refusé par la vérification App Store (2.1).
            Color.clear.frame(width: 38, height: 38)
            Spacer()
            Button { session.toggleMute() } label: {
                Image(systemName: session.isMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 24))
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(.black))
                    .overlay(Circle().stroke(
                        LinearGradient(colors: [.blue, .purple],
                                       startPoint: .leading, endPoint: .trailing), lineWidth: 3))
                    .shadow(color: .blue.opacity(0.7), radius: 8)
            }
            Spacer()
            Button { if !textOnly { session.toggleVoice() } } label: {
                Image(systemName: session.languagePair.isVoiceEnabled
                      ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.white.opacity(0.12)))
            }
            .disabled(textOnly)
            .opacity(textOnly ? 0.45 : 1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .overlay(alignment: .top) {
            if let error = session.lastError {
                Button {
                    session.stop()
                    showTranscript = false
                    choice = nil
                    watchRequested = false
                    watchRequestTime = nil
                } label: {
                    Text(error + " · Réessayer").font(.system(size: 10))
                }
                    .foregroundStyle(.orange)
                    .lineLimit(2).offset(y: -22)
            }
        }
    }
}

enum SarahTranslationOrientation {
    static var isLive = false
    static func setLive(_ value: Bool) {
        isLive = value
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let mask: UIInterfaceOrientationMask = value ? .landscape : .portrait
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            print("[Translate Live] Rotation : \(error.localizedDescription)")
        }
        scene.windows.first?.rootViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}
