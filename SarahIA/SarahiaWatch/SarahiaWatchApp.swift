import Security
import SwiftUI
import WatchKit
import AVFoundation
import WatchConnectivity
import UserNotifications

// Sarahia Watch 1.0.0 - SwiftUI companion, watchOS 10+.
// Le micro est sur la montre : aucun audio n'est capté par l'iPhone
// tant qu'une session de traduction Watch est sélectionnée.
@main
struct SarahiaWatchApp: App {
    @StateObject private var link = SarahiaWatchLink()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            WatchHomeView()
                .environmentObject(link)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { link.didEnterBackground() }
                    else if phase == .active { link.didBecomeActive() }
                }
        }
    }
}

private enum WatchPalette {
    static let violet = Color(red: 0.57, green: 0.25, blue: 0.98)
    static let blue = Color(red: 0.09, green: 0.47, blue: 1.0)
    static let panel = Color(red: 0.12, green: 0.10, blue: 0.23)
}

struct WatchHomeView: View {
    @EnvironmentObject private var link: SarahiaWatchLink

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 9) {
                    HStack(spacing: 5) {
                        Image(systemName: "infinity")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(WatchPalette.violet)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Sarahia").font(.headline)
                            Text("Local Agent LLM").font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 7)

                    NavigationLink {
                        WatchListeningView(mode: .voice)
                    } label: {
                        WatchMenuRow(icon: "mic", title: "Parler avec Sarahia", prominent: true)
                    }.buttonStyle(.plain)

                    NavigationLink {
                        WatchListeningView(mode: .translate)
                    } label: {
                        WatchMenuRow(icon: "character.book.closed", title: "Translate Live")
                    }.buttonStyle(.plain)

                    NavigationLink {
                        WatchPianoView()
                    } label: {
                        WatchMenuRow(icon: "pianokeys", title: "Piano Live")
                    }.buttonStyle(.plain)

                    NavigationLink {
                        WatchAgentsView()
                    } label: {
                        WatchMenuRow(icon: "ellipsis", title: "Autres agents")
                    }.buttonStyle(.plain)

                    if !link.reachable {
                        Label("Ouvre Sarahia sur l’iPhone", systemImage: "iphone.slash")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 4)
            }
            .navigationBarHidden(true)
            .background(.black)
        }
        .tint(.white)
    }
}

private struct WatchMenuRow: View {
    let icon: String
    let title: String
    var prominent = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .frame(width: 27)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.82)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 59)
        .background(
            RoundedRectangle(cornerRadius: 15)
                .fill(prominent
                      ? LinearGradient(colors: [WatchPalette.blue.opacity(0.8), WatchPalette.violet.opacity(0.65)],
                                       startPoint: .leading, endPoint: .trailing)
                      : LinearGradient(colors: [WatchPalette.panel, WatchPalette.panel],
                                       startPoint: .leading, endPoint: .trailing))
        )
        .accessibilityElement(children: .combine)
    }
}

private enum ListeningMode: String {
    case voice
    case translate
}

private struct WatchListeningView: View {
    @EnvironmentObject private var link: SarahiaWatchLink
    let mode: ListeningMode
    @State private var started = false

    var body: some View {
        if mode == .translate {
            translatePanel
        } else {
        ScrollView {
            VStack(spacing: 12) {
                Text(mode == .translate ? "Translate Live" : "Conversation vocale")
                    .font(.system(size: 14, weight: .bold))
                ZStack {
                    Circle().strokeBorder(
                        AngularGradient(colors: [WatchPalette.blue, WatchPalette.violet, WatchPalette.blue],
                                        center: .center), lineWidth: 4)
                    Circle().fill(WatchPalette.violet.opacity(0.12)).padding(5)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 39))
                        .foregroundStyle(.white)
                }
                .frame(width: 100, height: 100)
                .accessibilityLabel("Microphone de l’Apple Watch")

                Text(link.isRecording ? "J’écoute…" : "Micro arrêté")
                    .font(.headline)
                Image(systemName: "waveform")
                    .foregroundStyle(WatchPalette.blue)
                    .font(.title2)
                if link.isRecording {
                    ProgressView(value: link.inputLevel)
                        .tint(WatchPalette.violet)
                        .accessibilityLabel("Niveau du microphone")
                }
                Text(link.message)
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(link.reachable ? Color.secondary : Color.orange)
                if !link.recognizedText.isEmpty {
                    Text(link.recognizedText)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                }
                if mode == .translate, !link.frenchText.isEmpty {
                    Text(link.frenchText)
                        .font(.system(size: 13, weight: .medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }

                Button {
                    if link.isRecording { link.stop() }
                    else { link.start(mode: mode.rawValue) }
                } label: {
                    Label(link.isRecording ? "Arrêter" : "Démarrer",
                          systemImage: link.isRecording ? "stop.fill" : "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(link.isRecording ? .red : WatchPalette.violet)
            }
            .padding(.horizontal, 8)
        }
        .onAppear {
            guard !started else { return }
            started = true
            link.start(mode: mode.rawValue)
        }
        .onDisappear { if link.activeMode == "voice" { link.stop() } }
        }
    }

    @State private var showTranscript = false

    private var translatePanel: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 170 || geo.size.height < 210
            let diameter = min(92.0, max(54.0, min(geo.size.width * 0.46, geo.size.height * 0.37)))
            ScrollView {
                VStack(spacing: compact ? 4 : 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "globe").foregroundStyle(.cyan)
                        Text("Translate").foregroundColor(.white) + Text(" Live").foregroundColor(.cyan)
                    }
                    .font(.system(size: compact ? 14 : 16, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    HStack(spacing: 4) {
                        languagePill("🇮🇱", "Hébreu")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.cyan)
                        languagePill("🇫🇷", "Français")
                    }
                    ReactiveListeningOrb(level: link.inputLevel,
                                         listening: link.isRecording && link.activeMode == "translate")
                        .frame(width: diameter, height: diameter)
                        .padding(.vertical, 3)
                    HStack(spacing: 4) {
                        Image(systemName: "waveform").foregroundStyle(.cyan)
                        Text(link.isStarting ? "Connexion iPhone…" : (!link.reachable ? "iPhone indisponible" : (link.isRecording ? "J’écoute…" : "Prêt à écouter")))
                            .foregroundStyle(link.reachable ? Color.white : Color.orange)
                        Image(systemName: "waveform").foregroundStyle(.cyan)
                    }
                    .font(.system(size: compact ? 10 : 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    VStack(spacing: 4) {
                        Text(link.frenchText.isEmpty ? "La traduction apparaît ici" : link.frenchText)
                            .font(.system(size: compact ? 12 : 14, weight: .semibold))
                            .foregroundStyle(link.frenchText.isEmpty ? Color.secondary : Color.white)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity)
                        if !link.recognizedText.isEmpty {
                            Divider().overlay(Color.cyan.opacity(0.25))
                            Text(link.recognizedText)
                                .font(.system(size: compact ? 11 : 13))
                                .foregroundStyle(.cyan)
                                .lineLimit(2)
                                .environment(\.layoutDirection, .rightToLeft)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(6)
                    .background {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.16, blue: 0.34), Color(red: 0.02, green: 0.04, blue: 0.12)], startPoint: .top, endPoint: .bottom))
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cyan.opacity(0.45), lineWidth: 0.8) }
                    }
                    if !link.isRecording && link.message != "Prêt à écouter" && link.message != "Micro arrêté" {
                        Text(link.message).font(.system(size: 10)).foregroundStyle(.orange).multilineTextAlignment(.center)
                    }
                    HStack(spacing: 2) {
                        Button { showTranscript = true } label: {
                            Image(systemName: "text.alignleft").font(.system(size: 15, weight: .medium))
                                .frame(width: 34, height: 34)
                                .background(Color(red: 0.06, green: 0.12, blue: 0.25), in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Afficher la traduction complète")
                        Spacer(minLength: 0)
                        Button {
                            if link.isRecording || link.isStarting { link.stop() }
                            else { link.start(mode: "translate") }
                        } label: {
                            VStack(spacing: 1) {
                                Image(systemName: (link.isRecording || link.isStarting) ? "stop.fill" : "mic.fill")
                                    .font(.system(size: link.isRecording ? 18 : 15, weight: .semibold))
                                if !link.isRecording {
                                    Text("LIVE").font(.system(size: 8, weight: .bold))
                                }
                            }
                                .frame(width: 46, height: 46)
                                .background {
                                    Circle().fill(LinearGradient(colors: link.isRecording ? [.red, Color(red: 0.62, green: 0.02, blue: 0.1)] : [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5) }
                                        .shadow(color: .cyan.opacity(0.6), radius: 5)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(link.isRecording ? "STOP" : "LIVE : démarrer le micro")
                        Spacer(minLength: 0)
                        Button { link.togglePhoneVoice() } label: {
                            Image(systemName: link.phoneVoiceEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 34, height: 34)
                                .background(Color(red: 0.06, green: 0.12, blue: 0.25), in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!link.reachable)
                        .accessibilityLabel(link.phoneVoiceEnabled ? "Couper la voix sur iPhone" : "Activer la voix sur iPhone")
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 3)
            }
        }
        .background(.black)
        .sheet(isPresented: $showTranscript) {
            ScrollView {
                VStack(spacing: 8) {
                    Text("Traduction").font(.headline)
                    Text(link.frenchText.isEmpty ? "Aucune traduction" : link.frenchText)
                    if !link.recognizedText.isEmpty {
                        Divider()
                        Text(link.recognizedText).foregroundStyle(.cyan)
                            .environment(\.layoutDirection, .rightToLeft)
                    }
                }.frame(maxWidth: .infinity).padding(5)
            }
        }
    }

    private func languagePill(_ flag: String, _ language: String) -> some View {
        HStack(spacing: 2) {
            Text(flag).font(.system(size: 11))
            Text(language).font(.system(size: 11, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 5).padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.06, green: 0.12, blue: 0.25), in: Capsule())
    }
}

/// Native vector rendering, scaled from actual microphone RMS. No prerecorded animation.
private struct ReactiveListeningOrb: View {
    let level: Double
    let listening: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !listening || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 120)
            let energy = listening ? max(0, min(1, level)) : 0
            ZStack {
                Circle().fill(Color.blue.opacity(listening ? 0.35 : 0.12))
                    .scaleEffect(CGFloat(1.13 + energy * 0.16))
                    .blur(radius: 7)
                Circle().fill(RadialGradient(colors: [Color(red: 0.11, green: 0.13, blue: 0.35), Color(red: 0.015, green: 0.02, blue: 0.1)], center: .topLeading, startRadius: 1, endRadius: 85))
                Canvas { context, size in
                    let w = size.width, h = size.height
                    let phase = listening && !reduceMotion ? t * 2.3 : 0
                    let amplitude = h * CGFloat(0.09 + 0.15 * energy)
                    for i in 0..<3 {
                        var wave = Path()
                        wave.move(to: CGPoint(x: 0, y: h))
                        for step in 0...48 {
                            let x = CGFloat(step) / 48
                            let y = h * (0.48 + CGFloat(i) * 0.08) + amplitude * CGFloat(sin(Double(x) * 6.28 + phase + Double(i) * 1.9))
                            wave.addLine(to: CGPoint(x: x * w, y: y))
                        }
                        wave.addLine(to: CGPoint(x: w, y: h))
                        wave.closeSubpath()
                        let colors: [Color] = i == 0 ? [.blue.opacity(0.8), .purple.opacity(0.8)] : (i == 1 ? [.cyan.opacity(0.85), .pink.opacity(0.75)] : [.blue.opacity(0.65), .cyan.opacity(0.65)])
                        context.fill(wave, with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: w, y: h * 0.75)))
                    }
                }
                .clipShape(Circle())
                Circle().strokeBorder(AngularGradient(colors: [.cyan, .blue, .purple, .pink, .cyan], center: .center), lineWidth: 2.5)
                    .shadow(color: .cyan.opacity(listening ? 0.8 : 0.3), radius: 4)
                Circle().strokeBorder(.white.opacity(0.55), lineWidth: 0.65).padding(1)
                if !listening {
                    Image(systemName: "mic.fill").font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
                }
            }
            .scaleEffect(CGFloat(1 + energy * 0.035))
            .opacity(listening ? 1 : 0.72)
        }
        .accessibilityHidden(true)
    }
}

private struct WatchPianoView: View {
    @State private var index = 0
    private let notes: [(String, String, Int)] = [
        ("Do (C)", "Do : à gauche des 2 touches noires", 0),
        ("Ré (D)", "Ré : entre les 2 touches noires", 1),
        ("Mi (E)", "Mi : à droite des 2 touches noires", 2)
    ]
    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                Text("∞ Sarahia  ·  Piano Live")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(WatchPalette.violet)
                Text("Note actuelle").font(.caption2).foregroundStyle(.secondary)
                Text(notes[index].0)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(6)
                    .background(WatchPalette.panel, in: RoundedRectangle(cornerRadius: 13))
                HStack(spacing: 3) {
                    ForEach(0..<3) { n in
                        Text(["Do", "Ré", "Mi"][n])
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(n == index ? .black : .black.opacity(0.7))
                            .frame(maxWidth: .infinity)
                            .frame(height: 69)
                            .background(n == index ? Color.red : Color.white,
                                        in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                Text(notes[index].1)
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                Text("Aperçu : MIDI non connecté")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Button("Note suivante") { index = (index + 1) % notes.count }
                    .tint(WatchPalette.violet)
            }
            .padding(.horizontal, 6)
        }
    }
}

private struct WatchAgentsView: View {
    var body: some View {
        List {
            Text("Sarah · conversation")
            Text("Yohan · traduction")
            Text("Tom · vision")
            Text("Raphaël · code")
            Text("Connexion avec l’iPhone requise pour les agents.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .navigationTitle("Autres agents")
    }
}

/// WatchConnectivity transporte les blocs PCM mono 16 kHz en temps réel.
/// La capture est indépendante de l'écran; le transport peut être suspendu par watchOS.
final class SarahiaWatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var reachable = false
    @Published private(set) var isRecording = false
    @Published private(set) var inputLevel = 0.0
    @Published private(set) var phoneVoiceEnabled = true
    @Published var message = "Prêt à écouter"
    @Published var recognizedText = ""
    @Published var frenchText = ""

    private let audioEngine = AVAudioEngine()
    private var audioConverter: AVAudioConverter?
    private let sendQueue = DispatchQueue(label: "sarahia.watch.audio", qos: .userInitiated)
    private var mode = "translate"
    var activeMode: String { mode }
    private var tapInstalled = false
    private var sessionStartedAt = Date.distantPast
    private let pendingAudio = DispatchSemaphore(value: 4)
    private var pendingStartMode: String?
    @Published private(set) var isStarting = false
    private var startEpoch = 0
    private var retryStart: DispatchWorkItem?
    private var startDeadline = Date.distantPast
    private var queuedStartNotice = false
    private let outstandingPackets = DispatchSemaphore(value: 3)
    private var lastLevelUpdate = ProcessInfo.processInfo.systemUptime

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        reachable = s.isReachable
    }

    func start(mode: String) {
        guard !isRecording, !isStarting else { return }
        self.mode = mode
        sessionStartedAt = Date()
        recognizedText = ""
        frenchText = ""
        guard WCSession.isSupported() else {
            message = "WatchConnectivity indisponible."
            return
        }
        pendingStartMode = mode
        queuedStartNotice = false
        startEpoch &+= 1
        startDeadline = Date().addingTimeInterval(60)
        attemptPendingStart()
    }

    private func attemptPendingStart() {
        guard !isStarting, !isRecording, let mode = pendingStartMode else { return }
        retryStart?.cancel()
        retryStart = nil
        guard Date() < startDeadline else {
            pendingStartMode = nil
            message = "Ouvre Local Agent LLM sur l’iPhone puis appuie sur LIVE."
            return
        }
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            if mode == "translate", !queuedStartNotice, WCSession.default.activationState == .activated {
                queuedStartNotice = true
                let epoch = startEpoch
                let info: [String: Any] = ["type": "watch.start", "mode": mode, "voice": phoneVoiceEnabled, "requestedAt": Date().timeIntervalSince1970]
                SarahWatchPushRelay.requestStart { [weak self] accepted in
                    DispatchQueue.main.async {
                        guard let self, self.startEpoch == epoch, self.pendingStartMode != nil else { return }
                        if accepted { self.message = "Notification push demandée. Ouvre l’iPhone." }
                        else if WCSession.default.activationState == .activated { WCSession.default.transferUserInfo(info) }
                    }
                }
            }
            message = "Connexion à l’iPhone…"
            scheduleStartRetry()
            return
        }

        isStarting = true
        let epoch = startEpoch
        if mode == "translate" {
            WCSession.default.sendMessage(["type": "watch.start", "mode": mode, "voice": phoneVoiceEnabled],
                replyHandler: { [weak self] reply in
                    DispatchQueue.main.async {
                        guard let self, self.startEpoch == epoch, self.pendingStartMode != nil else { return }
                        if reply["ready"] as? Bool == true {
                            self.requestCapturePermission(mode: mode, epoch: epoch)
                        } else {
                            self.isStarting = false
                            self.message = reply["text"] as? String ?? "Ouvre Local Agent LLM sur l’iPhone."
                            self.scheduleStartRetry()
                        }
                    }
                }, errorHandler: { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.startEpoch == epoch, self.pendingStartMode != nil else { return }
                        self.isStarting = false
                        self.message = "Réveil de l’iPhone…"
                        self.scheduleStartRetry()
                    }
                })
        } else {
            requestCapturePermission(mode: mode, epoch: epoch)
        }
    }

    private func scheduleStartRetry() {
        retryStart?.cancel()
        let epoch = startEpoch
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.startEpoch == epoch else { return }
            self.attemptPendingStart()
        }
        retryStart = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
    }

    private func requestCapturePermission(mode: String, epoch: Int) {
        let audioSession = AVAudioSession.sharedInstance()
        let permissionResponse: (Bool) -> Void = { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self, self.startEpoch == epoch, self.pendingStartMode != nil else { return }
                guard granted else {
                    self.stop()
                    self.message = "Autorise le microphone dans Réglages pour Sarahia sur la montre."
                    return
                }
                self.startAudioCapture(mode: mode)
            }
        }
        switch audioSession.recordPermission {
        case .granted:
            permissionResponse(true)
        case .denied:
            permissionResponse(false)
        case .undetermined:
            audioSession.requestRecordPermission(permissionResponse)
        @unknown default:
            permissionResponse(false)
        }
    }

    private func startAudioCapture(mode: String) {
        do {
            let session = AVAudioSession.sharedInstance()
            // Translate Live only records on the watch; the iPhone plays the translation.
            try session.setCategory(mode == "translate" ? .record : .playAndRecord, mode: .default)
            try session.setActive(true)

            let input = audioEngine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
                  let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                                  sampleRate: 16_000, channels: 1,
                                                  interleaved: false),
                  let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw NSError(domain: "SarahiaWatch", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Format du micro indisponible"])
            }
            sendQueue.sync { audioConverter = converter }
            if tapInstalled { input.removeTap(onBus: 0); tapInstalled = false }
            input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
                // The engine owns the tap buffer; copy before leaving its callback.
                guard let self, buffer.frameLength > 0, WCSession.default.activationState == .activated, WCSession.default.isReachable,
                      self.pendingAudio.wait(timeout: .now()) == .success else { return }
                guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format,
                                                  frameCapacity: buffer.frameLength) else {
                    self.pendingAudio.signal()
                    return
                }
                copy.frameLength = buffer.frameLength
                let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
                for i in 0..<min(source.count, destination.count) {
                    if let src = source[i].mData, let dst = destination[i].mData {
                        memcpy(dst, src, Int(min(source[i].mDataByteSize, destination[i].mDataByteSize)))
                    }
                }
                self.sendQueue.async {
                    defer { self.pendingAudio.signal() }
                    self.transmit(copy, to: outputFormat)
                }
            }
            tapInstalled = true
            audioEngine.prepare()
            try audioEngine.start()
            pendingStartMode = nil
            isStarting = false
            isRecording = true
            message = "Micro Apple Watch actif"
             if mode != "translate", WCSession.default.activationState == .activated, WCSession.default.isReachable {
                WCSession.default.sendMessage(["type": "watch.start", "mode": mode, "voice": phoneVoiceEnabled],
                    replyHandler: nil, errorHandler: { [weak self] error in
                        DispatchQueue.main.async { self?.message = error.localizedDescription }
                    })
            }
        } catch {
            pendingStartMode = nil
            isStarting = false
            isRecording = false
            inputLevel = 0
            if audioEngine.isRunning { audioEngine.stop() }
            if tapInstalled { audioEngine.inputNode.removeTap(onBus: 0); tapInstalled = false }
            sendQueue.sync { audioConverter = nil }
            try? AVAudioSession.sharedInstance().setActive(false)
            message = "Micro : \(error.localizedDescription)"
        }
    }

    private func transmit(_ source: AVAudioPCMBuffer, to format: AVAudioFormat) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable,
              let converter = audioConverter, converter.inputFormat.isEqual(source.format) else { return }
        let ratio = format.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * ratio) + 64)
        guard let dest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var used = false
        var convertError: NSError?
        let result = converter.convert(to: dest, error: &convertError) { _, inputStatus in
            if used { inputStatus.pointee = .noDataNow; return nil }
            used = true
            inputStatus.pointee = .haveData
            return source
        }
        guard convertError == nil, result != .error, dest.frameLength > 0,
              let samples = dest.int16ChannelData?[0] else { return }
        let sampleCount = Int(dest.frameLength)
        var sum: Double = 0
        for index in 0..<sampleCount {
            let sample = Double(samples[index]) / 32_768.0
            sum += sample * sample
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLevelUpdate >= 0.15 {
            lastLevelUpdate = now
            let level = min(1, sqrt(sum / Double(sampleCount)) * 10)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRecording else { return }
                self.inputLevel = self.inputLevel * 0.25 + level * 0.75
            }
        }
        var packet = Data([0x53, 0x41, 0x52, 0x31]) // "SAR1"
        packet.append(Data(bytes: samples, count: sampleCount * MemoryLayout<Int16>.size))
        guard outstandingPackets.wait(timeout: .now()) == .success else { return }
        let slots = outstandingPackets
        WCSession.default.sendMessageData(packet, replyHandler: { _ in
            slots.signal()
        }, errorHandler: { [weak self] _ in
            slots.signal()
            DispatchQueue.main.async {
                guard let self, self.isRecording else { return }
                self.message = "Transmission interrompue. Vérifie l’iPhone."
            }
        })
    }

    func stop(notifyPhone: Bool = true) {
        startEpoch &+= 1
        retryStart?.cancel()
        retryStart = nil
        pendingStartMode = nil
        isStarting = false
        if audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled { audioEngine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        sendQueue.sync { audioConverter = nil }
         isRecording = false
        inputLevel = 0
        try? AVAudioSession.sharedInstance().setActive(false)
        if notifyPhone, WCSession.isSupported(), WCSession.default.activationState == .activated {
            let session = WCSession.default
            let stopMessage: [String: Any] = ["type": "watch.stop", "mode": mode, "stoppedAt": Date().timeIntervalSince1970]
            if session.isReachable {
                session.sendMessage(stopMessage, replyHandler: nil, errorHandler: { _ in
                    session.transferUserInfo(stopMessage)
                })
            } else {
                session.transferUserInfo(stopMessage)
            }
        }
        message = "Micro arrêté"
    }

    func togglePhoneVoice() {
        guard reachable else { return }
        let enabled = !phoneVoiceEnabled
        WCSession.default.sendMessage(["type": "watch.voice", "enabled": enabled], replyHandler: { [weak self] reply in
            DispatchQueue.main.async {
                if let confirmed = reply["enabled"] as? Bool { self?.phoneVoiceEnabled = confirmed }
            }
        }, errorHandler: { [weak self] error in
            DispatchQueue.main.async { self?.message = error.localizedDescription }
        })
    }

    func didEnterBackground() {
        // Keep the active recording session independent of display state.
        // The audio background mode is declared in the watch Info.plist.
    }

    func didBecomeActive() {
        guard isRecording, !audioEngine.isRunning else { return }
        // Only recover an existing user-requested session; never start a stopped one.
        if mode == "translate" {
            startAudioCapture(mode: mode)
        } else {
            stop()
            message = "Micro interrompu. Appuie pour reprendre."
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String : Any]) {
        SarahWatchPushRelay.store(applicationContext)
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                 error: Error?) {
        DispatchQueue.main.async {
            self.reachable = state == .activated && session.isReachable
            SarahWatchPushRelay.store(session.receivedApplicationContext)
            if let error = error { self.message = "WatchConnectivity : \(error.localizedDescription)" }
            self.attemptPendingStart()
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.reachable = session.isReachable
            if !self.isRecording { self.attemptPendingStart(); return }
            guard self.isRecording else { return }
            if !session.isReachable {
                guard self.mode == "translate" else {
                    self.stop()
                    self.message = "Liaison iPhone interrompue"
                    return
                }
                // Keep the microphone session active; only live transport may be paused.
                self.message = "Liaison momentanément indisponible…"
            } else if self.mode == "translate" {
                // No stop/start cycle on a reachability change (e.g. wrist down/up).
                self.message = "Micro Apple Watch actif"
                if !self.audioEngine.isRunning { self.startAudioCapture(mode: "translate") }
            }
        }
    }

    private func applyPhoneStop(_ message: [String: Any]) {
        if let stoppedAt = message["stoppedAt"] as? Double,
           stoppedAt < sessionStartedAt.timeIntervalSince1970 { return }
        stop(notifyPhone: false)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard userInfo["type"] as? String == "iphone.stop" else { return }
        DispatchQueue.main.async { self.applyPhoneStop(userInfo) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        DispatchQueue.main.async {
            switch message["type"] as? String {
            case "iphone.start":
                self.start(mode: "translate")
            case "iphone.stop":
                self.applyPhoneStop(message)
            case "phone.transcript":
                self.recognizedText = message["he"] as? String ?? ""
                self.frenchText = message["fr"] as? String ?? ""
            case "phone.status":
                self.message = message["text"] as? String ?? ""
            default: break
            }
        }
    }
}


// Private pairing information received from the companion over WatchConnectivity.
private enum SarahWatchPushRelay {
    private static let service = "com.sarahia.watchPersonalRelay"
    static func store(_ context: [String: Any]) {
        guard let url = context["sarahPushRelayURL"] as? String, let secret = context["sarahPushRelaySecret"] as? String,
              URL(string: url)?.scheme == "https", secret.utf8.count >= 32 else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "enrollment"]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(item as CFDictionary, nil) == errSecSuccess {
            UserDefaults.standard.set(url, forKey: "sarahWatchPushRelayURL")
        }
    }
    static func requestStart(completion: @escaping (Bool) -> Void) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "enrollment",
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8),
              let base = UserDefaults.standard.string(forKey: "sarahWatchPushRelayURL"),
              let url = URL(string: base + "/v1/watch-start"), url.scheme == "https" else {
            completion(false); return
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: request) { data, response, error in
            guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                completion(false); return
            }
            completion(json["accepted"] as? Bool == true)
        }.resume()
    }
}
