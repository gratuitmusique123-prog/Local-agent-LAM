import SwiftUI
import CryptoKit
import Foundation

/// Vue racine de SarahIA orientée stabilité.
///
/// Aucune couche décorative ne doit pouvoir intercepter les touches du chat.
/// Le tiroir et le mode vocal existent uniquement lorsqu'ils sont réellement
/// visibles. L'animation de lancement est purement visuelle et non interactive.
@available(iOS 15.0, *)
public struct ContentView: View {
    @StateObject private var viewModel = ChatViewModel()
    @State private var isShowingSettings = false
    @StateObject private var engine = SarahEnginePackInstaller.shared
    @State private var showEngineInstaller = false
    @State private var isShowingStartupAnimation = true
    @State private var didScheduleStartupDismissal = false

    public init() {}

    public var body: some View {
        GeometryReader { geo in
            let sidebarWidth = min(
                CGFloat(360),
                max(CGFloat(278), geo.size.width * 0.84)
            )

            ZStack(alignment: .leading) {
                ChatScreenView(
                    viewModel: viewModel,
                    isShowingSettings: $isShowingSettings
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .zIndex(0)

                // Seuls les 18 points du bord gauche servent au geste du tiroir.
                // Le reste de l'écran reste entièrement libre pour les contrôles.
                if !viewModel.isDrawerOpen && !viewModel.isShowingVoiceOrbModal {
                    Color.clear
                        .frame(width: 18)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(edgeOpenGesture)
                        .zIndex(3)
                }

                if viewModel.isDrawerOpen {
                    drawerOverlay
                        .zIndex(30)

                    SidebarView(
                        viewModel: viewModel,
                        isShowingSettings: $isShowingSettings
                    )
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background(Color.black)
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                    .transition(.move(edge: .leading))
                    .zIndex(31)
                }

                if isShowingStartupAnimation {
                    SarahStartupAnimationView()
                        .allowsHitTesting(false)
                        .zIndex(100)
                        .transition(.opacity)
                }


            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $viewModel.isShowingVoiceOrbModal) {
            voiceSheetContent
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(viewModel: viewModel)
        }
        .sheet(isPresented: $showEngineInstaller) {
            SarahEngineInstallerView(engine: engine)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SarahEngineInstallRequested"))) { _ in
            if !engine.isInstalled && !LiveTranslationSession.shared.isActive { showEngineInstaller = true }
        }
        .onAppear {
            // Toujours repartir d'un état visuel interactif et déterministe.
            viewModel.isDrawerOpen = false
            viewModel.drawerProgress = 0
            viewModel.isShowingVoiceOrbModal = false
            isShowingSettings = false

            guard !didScheduleStartupDismissal else { return }
            didScheduleStartupDismissal = true

            // L'intro reprend l'ancien écran Sarah, mais elle n'a jamais le droit
            // de participer au hit testing. Elle disparaît rapidement après le rendu.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                withAnimation(.easeOut(duration: 0.32)) {
                    isShowingStartupAnimation = false
                }
            }

            // Prépare le modèle Whisper après le premier rendu. Le chargement reste
            // entièrement hors du thread principal afin que le premier appui sur le
            // mode vocal ouvre l'interface immédiatement.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) {
                if engine.isInstalled { WhisperService.shared.prepareModel() }
                else if !LiveTranslationSession.shared.isActive { showEngineInstaller = true }
                // Packs de traduction Google hébreu ⇄ français (~60 Mo, une seule fois) :
                // Google ne permet pas de les inclure dans l'app, Sarah les récupère dès le premier lancement.
                TranslationEngine.shared.prepareOfflinePacks(for: ["he", "fr"])
            }
        }
        // La voix continue fonctionne dans le mini-orbe tant que l'application
        // reste au premier plan. En arrière-plan on rend le micro à iOS.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if viewModel.isContinuousConversationActive {
                viewModel.stopVoiceConversation()
            }
        }
        .onChange(of: isShowingSettings) { isPresented in
            if isPresented {
                viewModel.closeDrawer()
            }
        }
        .onChange(of: viewModel.isShowingVoiceOrbModal) { isPresented in
            if isPresented {
                viewModel.activeAgent = .sarah
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSNotification.Name("SarahOpenDeepLink")
            )
        ) { notification in
            guard let host = notification.object as? String else { return }

            switch host {
            case "voice":
                viewModel.activeAgent = .sarah
                viewModel.closeDrawer()
                viewModel.isShowingVoiceOrbModal = true
            case "chat":
                viewModel.stopVoiceConversation()
                viewModel.isShowingVoiceOrbModal = false
                viewModel.closeDrawer()
            default:
                break
            }
        }
    }

    @ViewBuilder
    private var voiceSheetContent: some View {
        if #available(iOS 16.0, *) {
            VoiceSheetDetentHost(
                viewModel: viewModel,
                onOpenMenu: {
                    viewModel.isShowingVoiceOrbModal = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        viewModel.openDrawer()
                    }
                },
                onOpenSettings: {
                    viewModel.isShowingVoiceOrbModal = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        isShowingSettings = true
                    }
                }
            )
        } else {
            VoiceOrbModalView(
                viewModel: viewModel,
                onOpenMenu: {
                    viewModel.isShowingVoiceOrbModal = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        viewModel.openDrawer()
                    }
                },
                onOpenSettings: {
                    viewModel.isShowingVoiceOrbModal = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        isShowingSettings = true
                    }
                }
            )
        }
    }

    private var drawerOverlay: some View {
        Color.black
            .opacity(0.40)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.closeDrawer()
            }
    }

    private var edgeOpenGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onEnded { value in
                let horizontal = value.translation.width
                let vertical = value.translation.height

                guard horizontal > 52,
                      abs(horizontal) > abs(vertical) * 0.85 else {
                    return
                }

                viewModel.openDrawer()
            }
    }
}

/// Hôte du mode vocal moderne. La feuille reste grande ; un glissement vers le bas
/// la ferme visuellement sans couper la conversation. Le petit orbe apparaît alors
/// au-dessus du véritable composer du chat.
@available(iOS 16.0, *)
private struct VoiceSheetDetentHost: View {
    @ObservedObject var viewModel: ChatViewModel
    let onOpenMenu: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VoiceOrbModalView(
            viewModel: viewModel,
            onOpenMenu: onOpenMenu,
            onOpenSettings: onOpenSettings
        )
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// Animation d'ouverture légère inspirée de l'ancien écran "Sarah".
/// Important : cette vue est décorative uniquement et ne peut jamais bloquer
/// un Button, Menu ou TextField placé derrière elle.
@available(iOS 15.0, *)
private struct SarahStartupAnimationView: View {
    @State private var appeared = false

    var body: some View {
        ZStack {
            Color.black

            RadialGradient(
                colors: [
                    Color.cyan.opacity(appeared ? 0.20 : 0.04),
                    Color.blue.opacity(appeared ? 0.08 : 0.02),
                    Color.clear
                ],
                center: .center,
                startRadius: 4,
                endRadius: 280
            )

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color.cyan.opacity(appeared ? 0.32 : 0.06), lineWidth: 1)
                        .frame(width: 78, height: 78)
                        .scaleEffect(appeared ? 1.0 : 0.72)

                    Circle()
                        .fill(Color.cyan.opacity(appeared ? 0.09 : 0.02))
                        .frame(width: 58, height: 58)

                    Image(systemName: "sparkles")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                }

                Text("Sarah")
                    .font(.system(size: 39, weight: .semibold, design: .rounded))
                    .tracking(1.2)
                    .foregroundColor(.white)
                    .shadow(color: Color.cyan.opacity(appeared ? 0.46 : 0), radius: 18)
            }
            .scaleEffect(appeared ? 1.0 : 0.92)
            .opacity(appeared ? 1.0 : 0.08)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.52)) {
                appeared = true
            }
        }
    }
}


// Sarah Engine v0.1.1: only model data is downloaded. All native runtime code stays in the signed app.
final class SarahEnginePackInstaller: ObservableObject {
    static let shared = SarahEnginePackInstaller()
    struct Asset {
        let name: String
        let size: Int64
        let sha: String
    }
    private static let release = "https://github.com/200012Yoel/Sarah-Engine-pack/releases/download/ios-models-v0.1.1-46474537005-1/"
    static let liteChat = Asset(name: "qwen2.5-0.5b-instruct-q4_k_m.gguf", size: 491400032, sha: "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db")
    static let standardChat = Asset(name: "qwen2.5-1.5b-instruct-q4_k_m.gguf", size: 1117320736, sha: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e")
    static let liteSpeech = Asset(name: "ggml-base-q5_1.bin", size: 59707625, sha: "422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898")
    static let standardSpeech = Asset(name: "ggml-small-q5_1.bin", size: 190085487, sha: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb")
    static var memory: UInt64 { ProcessInfo.processInfo.physicalMemory }
    static var tier: String {
        if memory >= 7 * 1024 * 1024 * 1024 { return "Performance" }
        if memory >= 5 * 1024 * 1024 * 1024 { return "Compact" }
        return "Lite"
    }
    static var recommended: [Asset] {
        [tier == "Performance" ? standardChat : liteChat, tier == "Lite" ? liteSpeech : standardSpeech]
    }
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SarahEngine/ios-v0.1.1", isDirectory: true)
    }
    private static func installed(_ asset: Asset) -> URL? {
        let url = directory.appendingPathComponent(asset.name)
        let marker = directory.appendingPathComponent(asset.name + ".verified")
        guard (try? String(contentsOf: marker, encoding: .utf8)) == asset.sha,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
              size.int64Value == asset.size else { return nil }
        return url
    }
    static var chatURL: URL? { installed(recommended[0]) ?? installed(liteChat) }
    static var speechURL: URL? { installed(recommended[1]) ?? installed(liteSpeech) }
    static var ready: Bool { recommended.allSatisfy { installed($0) != nil } }
    static var downloadBytes: Int64 { recommended.filter { installed($0) == nil }.reduce(0) { $0 + $1.size } }
    @Published private(set) var isInstalled = SarahEnginePackInstaller.ready
    @Published private(set) var isInstalling = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    private var task: Task<Void, Never>?
    private init() {}
    @MainActor func install() {
        guard !isInstalling else { return }
        isInstalling = true
        error = nil
        progress = 0
        status = "Préparation…"
        task = Task {
            defer { isInstalling = false; task = nil }
            do {
                try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                var root = Self.directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? root.setResourceValues(values)
                let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
                if let free, free < Self.downloadBytes + 350_000_000 {
                    throw NSError(domain: "SarahEngine", code: 507, userInfo: [NSLocalizedDescriptionKey: "Espace libre insuffisant. Libérez du stockage puis réessayez."])
                }
                let assets = Self.recommended
                let total = Double(assets.reduce(Int64(0)) { $0 + $1.size })
                var finished: Int64 = 0
                let configuration = URLSessionConfiguration.default
                configuration.allowsCellularAccess = false
                configuration.timeoutIntervalForResource = 3600
                let network = URLSession(configuration: configuration)
                defer { network.finishTasksAndInvalidate() }
                for (index, asset) in assets.enumerated() {
                    try Task.checkCancellation()
                    if Self.installed(asset) == nil {
                        status = "Téléchargement du composant \(index + 1)/\(assets.count) sur Wi-Fi"
                        guard let url = URL(string: Self.release + asset.name) else { throw URLError(.badURL) }
                        let base = finished
                        let observer = SarahEngineDownloadProgress { [weak self] bytes in
                            Task { @MainActor in
                                guard let self, self.isInstalling else { return }
                                self.progress = max(self.progress, min(0.99, Double(base + bytes) / total))
                            }
                        }
                        let (temporary, response) = try await network.download(from: url, delegate: observer)
                        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                        let staging = Self.directory.appendingPathComponent(asset.name + ".partial")
                        try? FileManager.default.removeItem(at: staging)
                        try FileManager.default.moveItem(at: temporary, to: staging)
                        defer { try? FileManager.default.removeItem(at: staging) }
                        status = "Vérification du composant \(index + 1)/\(assets.count)"
                        try await Task.detached(priority: .utility) { try Self.verify(staging, asset: asset) }.value
                        try Task.checkCancellation()
                        let destination = Self.directory.appendingPathComponent(asset.name)
                        let marker = Self.directory.appendingPathComponent(asset.name + ".verified")
                        try? FileManager.default.removeItem(at: marker)
                        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                        try FileManager.default.moveItem(at: staging, to: destination)
                        try asset.sha.write(to: marker, atomically: true, encoding: .utf8)
                    }
                    finished += asset.size
                    progress = Double(finished) / total
                }
                isInstalled = Self.ready
                status = isInstalled ? "Sarah Engine installé" : "Installation incomplète"
                if isInstalled {
                    WhisperService.shared.prepareModel()
                    TranslationEngine.shared.prepareOfflinePacks(for: ["he", "fr"])
                }
            } catch {
                self.error = error is CancellationError ? "Téléchargement annulé. Les composants vérifiés sont conservés." : error.localizedDescription
                status = "Installation interrompue"
            }
        }
    }
    @MainActor func cancel() { task?.cancel() }
    private static func verify(_ url: URL, asset: Asset) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
            bytes += Int64(chunk.count)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard bytes == asset.size, digest == asset.sha else {
            throw NSError(domain: "SarahEngine", code: 422, userInfo: [NSLocalizedDescriptionKey: "Le composant téléchargé est incomplet ou corrompu. Réessayez."])
        }
    }
}
private final class SarahEngineDownloadProgress: NSObject, URLSessionDownloadDelegate {
    let update: (Int64) -> Void
    init(_ update: @escaping (Int64) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) { update(totalBytesWritten) }
}
private struct SarahEngineInstallerView: View {
    @ObservedObject var engine: SarahEnginePackInstaller
    @Environment(\.dismiss) private var dismiss
    @State private var more = false
    var body: some View {
        ScrollView {
            VStack(spacing: 19) {
                ZStack {
                    Circle().fill(RadialGradient(colors: [.cyan, .blue, Color(red: 0.02, green: 0.03, blue: 0.2)], center: .center, startRadius: 4, endRadius: 85))
                        .overlay(Circle().strokeBorder(LinearGradient(colors: [.cyan, .purple], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3))
                    Image(systemName: "waveform").font(.system(size: 55, weight: .medium)).foregroundStyle(.white)
                }.frame(width: 142, height: 142).shadow(color: .blue.opacity(0.6), radius: 18)
                Text("Sarah Engine").font(.largeTitle.bold())
                Text("Le cerveau et le moteur de votre application.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Label("Pack \(SarahEnginePackInstaller.tier) recommandé pour cet iPhone", systemImage: "checkmark.seal")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.cyan)
                Text(engine.isInstalled ? "Votre moteur est installé." : "Installez les composants IA sur votre appareil.").multilineTextAlignment(.center)
                if engine.isInstalling {
                    ProgressView(value: engine.progress).tint(.cyan)
                    Text("\(Int(engine.progress * 100)) % · \(engine.status)").font(.subheadline)
                    Button("Annuler") { engine.cancel() }.foregroundStyle(.secondary)
                } else {
                    Button {
                        if engine.isInstalled { dismiss() } else { engine.install() }
                    } label: {
                        Label(engine.isInstalled ? "Commencer" : "Installer Sarah Engine", systemImage: engine.isInstalled ? "checkmark" : "arrow.down.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                            .background(LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18))
                    }.buttonStyle(.plain)
                    if !engine.isInstalled {
                        Text(ByteCountFormatter.string(fromByteCount: SarahEnginePackInstaller.downloadBytes, countStyle: .file) + " · Wi-Fi").font(.caption).foregroundStyle(.secondary)
                        Button("Plus tard") { dismiss() }.foregroundStyle(.secondary)
                    }
                }
                if let error = engine.error { Text(error).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center) }
                Button(more ? "Voir moins" : "Voir plus") { withAnimation { more.toggle() } }.foregroundStyle(.cyan)
                if more {
                    Text("Sarah Engine permet de comprendre votre voix et de répondre à vos questions directement sur l’appareil. Les composants sont choisis selon la mémoire de votre iPhone, téléchargés séparément et vérifiés avant installation. Les packs de traduction hors ligne sont préparés séparément.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
            }.padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }.background(Color(red: 0.025, green: 0.055, blue: 0.14).ignoresSafeArea()).preferredColorScheme(.dark)
            .interactiveDismissDisabled(engine.isInstalling)
    }
}
