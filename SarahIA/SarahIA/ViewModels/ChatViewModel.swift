import Foundation
import SwiftUI
import Combine
import AVFoundation
import UIKit

/// Mode d'affichage actif de l'application Sarah AI
public enum AppMode: String, Codable {
    case text
}

/// État de la boucle vocale en direct
public enum VoiceInteractionStatus: Equatable {
    case idle
    case starting
    case listening(level: Float)
    case processing
    case speaking
    case error(String)
}

/// ViewModel principal orchestrant l'écosystème à 4 agents (Sarah, Tom, Raphaël, Yohan),
/// le Voice Orb, le studio VAI Coding, la reconnaissance vocale Apple Speech et la synthèse vocale multi-voix.
@available(iOS 14.0, *)
@MainActor
public final class ChatViewModel: ObservableObject {
    
    // MARK: - Published UI State
    @Published public var activeAgent: AgentType = .sarah
    @Published public var appMode: AppMode = .text
    @Published public var conversations: [Conversation] = []
    @Published public var currentConversationId: UUID? = nil
    @Published public var messages: [Message] = []
    @Published public var inputText: String = ""
    @Published public var isTyping: Bool = false
    @Published public var voiceStatus: VoiceInteractionStatus = .idle
    @Published public var liveTranscriptionText: String = ""
    @Published public var micInputLevel: Float = 0.0
    @Published public var learnedMemories: [String: String] = [:]
    @Published public var isSpeaking: Bool = false
    @Published public var currentSpeakingText: String? = nil
    @Published public var isMicRunning: Bool = false
    @Published public var isContinuousConversationActive: Bool = false
    @Published public var isVoiceMicrophoneMuted: Bool = false
    
    // MARK: - Navigation, Studio VAI Coding & Voice Orb
    @Published public var isDrawerOpen: Bool = false
    @Published public var drawerProgress: CGFloat = 0.0
    @Published public var searchQuery: String = ""
    @Published public var isSearchActive: Bool = false
    @Published public var isShowingVoiceOrbModal: Bool = false
    @Published public var isShowingVAICodingStudio: Bool = false
    @Published public var isShowingWebsiteBuilder: Bool = false
    @Published public var websiteVoiceCommand: String = ""
    @Published public var websiteVoiceCommandSequence: Int = 0
    @Published public var vaiCurrentCode: String? = nil
    @Published public var websiteDraft: WebsiteBrief? = nil
    
    public var isGeneratingResponse: Bool {
        get { isTyping }
        set { isTyping = newValue }
    }
    
    // MARK: - Services
    // Les services lourds sont résolus à la demande. Sur certaines bêtas iOS,
    // initialiser Speech/AVAudioEngine/AVSpeechSynthesizer avant le premier frame
    // peut faire tomber le processus. Le chat peut donc toujours démarrer seul.
    private var aiService: AIService { AIService.shared }
    private var notificationService: NotificationService { NotificationService.shared }
    private var storageService: StorageService { StorageService.shared }
    private var multiAgentCoordinator: MultiAgentCoordinator { MultiAgentCoordinator.shared }
    private var voiceManager: MultiAgentVoiceManager { MultiAgentVoiceManager.shared }
    private var haptics: HapticService { HapticService.shared }

    private var cancellables = Set<AnyCancellable>()
    private var isVoicePipelinePrepared = false
    private var shouldResumeVoiceAfterSystemInterruption = false
    private var websiteGenerationID = UUID()
    private var isBargeInMonitorActive = false
    // Identifie la session vocale pour que les reprises différées ne rallument
    // jamais le micro après une fermeture ou une mise en sourdine.
    private var voiceSessionGeneration = UUID()
    
    public init() {
        restorePersistedState()
        setupModeObserver()
        bindCoreServices()
    }


    public func appendVisionAnalysis(image: UIImage, result: LocalVisionEngine.VisionAnalysisResult) {
        let imageData = image.jpegData(compressionQuality: 0.88)
        let textSuffix = result.detectedText.isEmpty ? "" : "\n\n📝 **Texte détecté** : \(result.detectedText)"
        appendMessage(
            Message(
                content: "👁️ **Vision locale**\n\n\(result.naturalSpokenResponse)\(textSuffix)",
                isFromUser: false,
                imageData: imageData
            )
        )
    }

    public func appendImportedFile(url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent.isEmpty ? "Fichier" : url.lastPathComponent
        do {
            let data = try Data(contentsOf: url)
            let previewData = data.prefix(24_000)
            let preview = String(data: previewData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var content = "📎 **Fichier ajouté : \(name)**"
            if let preview, !preview.isEmpty {
                content += "\n\n```\n\(String(preview.prefix(8_000)))\n```"
            }
            appendMessage(Message(content: content, isFromUser: true))
            if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inputText = "Analyse le fichier \(name)"
            }
        } catch {
            inputText = "Impossible d'ouvrir \(name) : \(error.localizedDescription)"
        }
    }
    
    // MARK: - Liaison des Services

    private func bindCoreServices() {
        NotificationCenter.default.publisher(for: .sarahStartNewChat)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.startNewChat()
            }
            .store(in: &cancellables)
            
        NotificationCenter.default.publisher(for: .sarahClearCurrentChat)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.startNewChat()
            }
            .store(in: &cancellables)
            
        NotificationCenter.default.publisher(for: .sarahAgentSelected)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notif in
                if let agent = notif.object as? AgentType {
                    self?.activeAgent = agent
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSNotification.Name("SarahGeneratedImageReady"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let image = notification.userInfo?["image"] as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.94) else { return }
                let prompt = notification.userInfo?["prompt"] as? String ?? "Image générée"
                let model = notification.userInfo?["modelName"] as? String ?? "modèle image local"
                self.activeAgent = .ethel
                self.appendMessage(Message(
                    content: "🎨 **Image générée**\n\n\(prompt)\n\nModèle : \(model)",
                    isFromUser: false,
                    imageData: data
                ))
            }
            .store(in: &cancellables)
    }

    private func ensureVoicePipelinePrepared() {
        guard !isVoicePipelinePrepared else { return }
        isVoicePipelinePrepared = true

        setupVoicePipeline()

        ObservableSpeechRecognizer.shared.$isListening
            .receive(on: DispatchQueue.main)
            .sink { [weak self] listening in
                guard let self = self else { return }
                // Ignorer les notifications Combine retardées si l'utilisateur
                // a entre-temps coupé la session ou désactivé le micro.
                guard self.isContinuousConversationActive,
                      !self.isVoiceMicrophoneMuted else {
                    self.isMicRunning = false
                    return
                }
                self.isMicRunning = listening
                if listening {
                    self.voiceStatus = .listening(level: self.micInputLevel)
                }
            }
            .store(in: &cancellables)
            
        ObservableSpeechRecognizer.shared.$micEnergyLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                self?.micInputLevel = level
            }
            .store(in: &cancellables)


        NotificationCenter.default.publisher(for: NSNotification.Name("WhisperSpeechRecognizerStateChanged"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                switch WhisperSpeechRecognizer.shared.state {
                case .idle:
                    if self.isTyping {
                        self.voiceStatus = .processing
                    } else if self.isContinuousConversationActive,
                       !self.isVoiceMicrophoneMuted,
                       !self.voiceManager.isSpeaking,
                       !WhisperSpeechRecognizer.shared.isListening {
                        self.voiceStatus = .idle
                    }
                case .listening:
                    self.isMicRunning = true
                    self.voiceStatus = .listening(level: self.micInputLevel)
                case .processing:
                    self.voiceStatus = .processing
                case .error(let message):
                    self.isMicRunning = false
                    self.voiceStatus = .error(message)
                }
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Persistance des Données & Restauration
    
    public func restorePersistedState() {
        let savedState = storageService.loadState()
        self.learnedMemories = savedState.learnedMemories
        self.conversations = savedState.conversations
        
        if let currentId = savedState.currentConversationId,
           let existing = self.conversations.first(where: { $0.id == currentId }) {
            self.currentConversationId = existing.id
            self.messages = existing.messages
        } else if let first = self.conversations.first {
            self.currentConversationId = first.id
            self.messages = first.messages
        } else {
            self.conversations = []
            self.currentConversationId = nil
            self.messages = []
        }

        // Après une relance complète, ouvrir un chat vierge sans appeler startNewChat().
        // startNewChat() initialise la voix, la mémoire sémantique et d'autres moteurs lourds ;
        // aucun de ces composants ne doit être touché pendant le démarrage du processus.
        if SessionTimeoutManager.shared.consumeColdLaunchFreshChatRequest() {
            currentConversationId = nil
            messages = []
            inputText = ""
            appMode = .text
            isDrawerOpen = false
            drawerProgress = 0
            activeAgent = .sarah
            return
        }
        // Le moteur IA est synchronisé au premier envoi, pas au lancement.
    }
    
    public func persistCurrentState() {
        if let currentId = currentConversationId,
           let index = conversations.firstIndex(where: { $0.id == currentId }) {
            conversations[index].messages = messages
            conversations[index].updatedAt = Date()
        }
        
        var state = storageService.loadState()
        state.conversations = self.conversations
        state.currentConversationId = self.currentConversationId
        state.learnedMemories = self.learnedMemories
        storageService.saveState(state)
    }
    
    // MARK: - Discussions & Tiroir Latéral
    
    public var filteredPinnedConversations: [Conversation] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return conversations.filter { $0.isPinned && !$0.isArchived }
            .filter { query.isEmpty || $0.title.lowercased().contains(query) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
    
    public var filteredRecentConversations: [Conversation] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return conversations.filter { !$0.isPinned && !$0.isArchived }
            .filter { query.isEmpty || $0.title.lowercased().contains(query) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
    
    public func startNewChat(silently: Bool = false) {
        if !silently { haptics.buttonTap() }
        voiceManager.stop()
        AIProgressiveScheduler.shared.cancelAllTasks()
        let newSessionId = UUID()
        currentConversationId = newSessionId
        messages = []
        inputText = ""
        appMode = .text
        isDrawerOpen = false
        drawerProgress = 0.0
        activeAgent = .sarah
        aiService.syncHistoryFromMessages([])
        SemanticMemoryIndex.shared.clearSessionContext()
        ConversationContext.shared.reset()
        SarahBrainEngine.shared.clearSessionHistory()
        SessionTimeoutManager.shared.recordAppBackgroundTime()
        persistCurrentState()
    }
    
    public func selectConversation(_ conv: Conversation) {
        haptics.buttonTap()
        voiceManager.stop()
        AIProgressiveScheduler.shared.cancelAllTasks()
        currentConversationId = conv.id
        messages = conv.messages
        appMode = .text
        isDrawerOpen = false
        drawerProgress = 0.0
        aiService.syncHistoryFromMessages(conv.messages)
        SemanticMemoryIndex.shared.clearSessionContext()
        ConversationContext.shared.reset()
        SarahBrainEngine.shared.clearSessionHistory()
        persistCurrentState()
    }
    
    public func togglePinConversation(_ conv: Conversation) {
        haptics.buttonTap()
        if let index = conversations.firstIndex(where: { $0.id == conv.id }) {
            conversations[index].isPinned.toggle()
            persistCurrentState()
        }
    }
    
    public func renameConversation(_ conv: Conversation, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        haptics.buttonTap()
        if let index = conversations.firstIndex(where: { $0.id == conv.id }) {
            conversations[index].title = trimmed
            persistCurrentState()
        }
    }
    
    public func deleteConversation(_ conv: Conversation) {
        haptics.memoryDeleted()
        AIProgressiveScheduler.shared.cancelAllTasks()
        conversations.removeAll(where: { $0.id == conv.id })
        
        let convUUID = conv.id.uuidString
        DispatchQueue.global(qos: .background).async {
            SQLiteChatDatabase.shared.deleteConversationByUUID(uuid: convUUID)
        }
        
        if currentConversationId == conv.id {
            if let next = conversations.first {
                selectConversation(next)
            } else {
                startNewChat()
            }
        }
        persistCurrentState()
    }
    
    public func deleteAllConversations() {
        haptics.memoryDeleted()
        voiceManager.stop()
        AIProgressiveScheduler.shared.cancelAllTasks()
        conversations.removeAll()
        messages.removeAll()
        currentConversationId = nil
        inputText = ""
        aiService.syncHistoryFromMessages([])
        SemanticMemoryIndex.shared.clearSessionContext()
        ConversationContext.shared.reset()
        SarahBrainEngine.shared.clearSessionHistory()
        SQLiteChatDatabase.shared.clearAllHistory()
        persistCurrentState()
    }
    
    public func archiveConversation(_ conv: Conversation) {
        haptics.buttonTap()
        if let index = conversations.firstIndex(where: { $0.id == conv.id }) {
            conversations[index].isArchived = true
            if currentConversationId == conv.id {
                startNewChat()
            }
            persistCurrentState()
        }
    }

    public func unarchiveConversation(_ conv: Conversation) {
        haptics.buttonTap()
        if let index = conversations.firstIndex(where: { $0.id == conv.id }) {
            conversations[index].isArchived = false
            persistCurrentState()
        }
    }

    public var filteredArchivedConversations: [Conversation] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return conversations.filter { $0.isArchived }
            .filter { query.isEmpty || $0.title.lowercased().contains(query) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
    
    public func openDrawer() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
            isDrawerOpen = true
            drawerProgress = 1.0
        }
    }
    
    public func closeDrawer() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
            isDrawerOpen = false
            drawerProgress = 0.0
        }
    }
    
    public func switchToChat() {
        haptics.buttonTap()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
            appMode = .text
            isDrawerOpen = false
            drawerProgress = 0.0
        }
    }
    
    private func setupModeObserver() {
        $appMode
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.persistCurrentState()
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Pipeline Vocale Whisper & Multi-Agents
    
    private func setupVoicePipeline() {
        WhisperSpeechRecognizer.shared.onPartialTranscription = { [weak self] partial in
            self?.liveTranscriptionText = partial
        }
        
        WhisperSpeechRecognizer.shared.onVoiceActivity = { [weak self] in
            guard let self = self,
                  self.isContinuousConversationActive,
                  !self.isVoiceMicrophoneMuted,
                  self.isBargeInMonitorActive,
                  self.voiceManager.isSpeaking else { return }

            // AVAudioSession .voiceChat fournit l'annulation d'écho. Dès qu'une
            // vraie voix traverse le VAD Whisper, Sarah s'arrête immédiatement,
            // mais Whisper continue d'enregistrer la nouvelle phrase utilisateur.
            self.currentSpeakingText = self.voiceManager.currentSpokenText
            self.isBargeInMonitorActive = false
            self.voiceManager.stop()
            self.isSpeaking = false
            self.voiceStatus = .listening(level: self.micInputLevel)
        }

        WhisperSpeechRecognizer.shared.onFinalTranscription = { [weak self] finalTranscription in
            // Un résultat Whisper retardé ne doit pas rouvrir le chat pendant Live Translate.
            guard let self = self, self.isContinuousConversationActive else { return }
            let cleaned = finalTranscription.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                // Whisper peut rendre une transcription vide sur une pause ou
                // un bruit. Sans reprise explicite, le mode vocal restait figé
                // jusqu'à un second appui sur l'orbe.
                self.voiceStatus = .starting
                self.scheduleVoiceListeningRecovery()
                return
            }
            self.liveTranscriptionText = ""
            if self.voiceManager.isSpeaking {
                self.isBargeInMonitorActive = false
                self.voiceManager.stop()
                self.isSpeaking = false
            }
            self.sendMessage(cleaned)
        }
        
        voiceManager.onSpeechStarted = { [weak self] in
            guard let self = self else { return }
            self.isSpeaking = true
            self.currentSpeakingText = self.voiceManager.currentSpokenText
            self.voiceStatus = .speaking
            self.haptics.speechStarted()

            guard self.isContinuousConversationActive,
                  !self.isVoiceMicrophoneMuted else {
                self.isBargeInMonitorActive = false
                self.isMicRunning = false
                return
            }

            self.isBargeInMonitorActive = true
            AudioSessionManager.shared.restoreContinuousVoiceSessionIfNeeded()
            if !WhisperSpeechRecognizer.shared.isListening {
                WhisperSpeechRecognizer.shared.startListening(
                    autoFinalizeOnSilence: true,
                    preserveActiveSpeech: true
                )
            }
            self.isMicRunning = WhisperSpeechRecognizer.shared.isListening
        }
        
        voiceManager.onSpeechFinished = { [weak self] in
            guard let self = self else { return }
            self.isSpeaking = false
            self.currentSpeakingText = nil
            self.haptics.speechFinished()

            let finishedWithoutBargeIn = self.isBargeInMonitorActive
            self.isBargeInMonitorActive = false

            guard self.isContinuousConversationActive,
                  !self.isVoiceMicrophoneMuted else {
                self.voiceStatus = .idle
                return
            }

            if finishedWithoutBargeIn {
                // Sarah a fini normalement. On jette le tampon utilisé uniquement
                // pour surveiller une interruption afin qu'aucun résidu d'écho ne
                // devienne un faux message, puis on repart sur une capture propre.
                WhisperSpeechRecognizer.shared.stopListening()
                self.isMicRunning = false
                self.voiceStatus = .starting
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                    guard self.isContinuousConversationActive,
                          !self.isVoiceMicrophoneMuted,
                          !self.voiceManager.isSpeaking else { return }
                    WhisperSpeechRecognizer.shared.startListening(
                        autoFinalizeOnSilence: true,
                        preserveActiveSpeech: true
                    )
                    self.isMicRunning = WhisperSpeechRecognizer.shared.isListening
                    self.voiceStatus = self.isMicRunning ? .listening(level: self.micInputLevel) : .starting
                    if !self.isMicRunning { self.scheduleVoiceListeningRecovery() }
                }
            } else {
                // Barge-in : Whisper est déjà en train d'enregistrer l'utilisateur.
                self.isMicRunning = WhisperSpeechRecognizer.shared.isListening
                self.voiceStatus = self.isMicRunning ? .listening(level: self.micInputLevel) : .starting
            }
        }
    }
    
    // Vérifie une seule fois que la capture reprend après une transcription vide.
    // Les callbacks tardifs sont ignorés dès qu'une session est fermée.
    private func scheduleVoiceListeningRecovery(after delay: TimeInterval = 0.35) {
        let session = voiceSessionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self,
                  self.voiceSessionGeneration == session,
                  self.isContinuousConversationActive,
                  !self.isVoiceMicrophoneMuted,
                  !self.isTyping,
                  !self.voiceManager.isSpeaking else { return }

            let recognizer = WhisperSpeechRecognizer.shared
            if recognizer.isListening { return }
            // L'initialisation du modèle et une inférence déjà en cours ont
            // priorité. La reprise se fera à la fin, sans second appui.
            if WhisperService.shared.isTranscribing || WhisperService.shared.isModelLoading {
                self.scheduleVoiceListeningRecovery(after: 0.8)
                return
            }
            if WhisperService.shared.lastError != nil { return }

            AudioSessionManager.shared.restoreContinuousVoiceSessionIfNeeded()
            recognizer.startListening(autoFinalizeOnSilence: true, preserveActiveSpeech: true)
            self.isMicRunning = recognizer.isListening
            self.voiceStatus = self.isMicRunning ? .listening(level: self.micInputLevel) : .starting
        }
    }

    public func toggleMicrophone() {
        ensureVoicePipelinePrepared()
        haptics.buttonTap()

        // Ce bouton est un vrai interrupteur utilisateur. La capture peut
        // temporairement être arrêtée parce que Whisper charge ou transcrit :
        // isMicRunning seul ne permettait pas de savoir si elle était "allumée".
        let isVoiceStarting: Bool
        switch voiceStatus {
        case .starting, .processing, .error:
            isVoiceStarting = true
        default:
            isVoiceStarting = false
        }
        if isContinuousConversationActive && !isVoiceMicrophoneMuted &&
           !(isVoiceStarting && !isMicRunning) {
            isVoiceMicrophoneMuted = true
            WhisperSpeechRecognizer.shared.stopListening()
            isMicRunning = false
            micInputLevel = 0
            voiceStatus = .idle
            return
        }

        isVoiceMicrophoneMuted = false
        if !isContinuousConversationActive {
            startVoiceConversation()
            return
        }
        AudioSessionManager.shared.restoreContinuousVoiceSessionIfNeeded()
        if WhisperService.shared.isTranscribing || WhisperService.shared.isModelLoading {
            voiceStatus = .starting
            scheduleVoiceListeningRecovery()
            return
        }
        WhisperSpeechRecognizer.shared.startListening(
            autoFinalizeOnSilence: true,
            preserveActiveSpeech: true
        )
        isMicRunning = WhisperSpeechRecognizer.shared.isListening
        voiceStatus = voiceManager.isSpeaking
            ? .speaking
            : (isMicRunning ? .listening(level: micInputLevel) : .starting)
    }

    /// Le premier appui ouvre le mode vocal et arme le microphone. Les
    /// réapparitions SwiftUI et les appuis sur l'orbe ne redémarrent pas le moteur.
    public func startVoiceConversation() {
        ensureVoicePipelinePrepared()
        if isContinuousConversationActive {
            if isVoiceMicrophoneMuted {
                toggleMicrophone()
            } else if WhisperService.shared.lastError != nil {
                // Un modèle ou moteur audio en erreur peut être relancé au
                // premier appui, sans fermer toute la feuille vocale.
                WhisperSpeechRecognizer.shared.startListening(
                    autoFinalizeOnSilence: true,
                    preserveActiveSpeech: true
                )
                isMicRunning = WhisperSpeechRecognizer.shared.isListening
                voiceStatus = isMicRunning ? .listening(level: micInputLevel) : .starting
            } else if !WhisperSpeechRecognizer.shared.isListening &&
                      !WhisperService.shared.isTranscribing &&
                      !WhisperService.shared.isModelLoading &&
                      !voiceManager.isSpeaking && !isTyping {
                scheduleVoiceListeningRecovery(after: 0.05)
            }
            return
        }

        voiceSessionGeneration = UUID()
        voiceManager.stop()
        isContinuousConversationActive = true
        isVoiceMicrophoneMuted = false
        isBargeInMonitorActive = false
        voiceStatus = .starting
        AudioSessionManager.shared.beginContinuousVoiceSession()

        WhisperSpeechRecognizer.shared.startListening(
            autoFinalizeOnSilence: true,
            preserveActiveSpeech: true
        )
        isMicRunning = WhisperSpeechRecognizer.shared.isListening
        if isMicRunning {
            voiceStatus = .listening(level: 0.0)
        } else if WhisperService.shared.isModelLoading || WhisperService.shared.isTranscribing {
            scheduleVoiceListeningRecovery(after: 0.8)
        }
    }

    /// Coupe complètement le mode vocal et rend la session audio à iOS.
    /// Cette méthode doit être appelée à chaque fermeture de l'écran vocal,
    /// même si Sarah est en train de parler et que le micro est déjà arrêté.
    public func stopVoiceConversation(stopSpeech: Bool = true) {
        voiceSessionGeneration = UUID()
        isContinuousConversationActive = false
        isVoiceMicrophoneMuted = false
        isBargeInMonitorActive = false

        // Couper d'abord la synthèse, puis la capture micro. Dans l'ordre inverse,
        // la session AVAudioSession pouvait rester active si Sarah parlait encore.
        if stopSpeech {
            voiceManager.stop()
        }

        WhisperSpeechRecognizer.shared.stopListening()
        AudioSessionManager.shared.endContinuousVoiceSession()

        isMicRunning = false
        micInputLevel = 0.0
        liveTranscriptionText = ""
        voiceStatus = .idle
    }
    
    public func speakMessage(_ text: String) {
        ensureVoicePipelinePrepared()
        haptics.buttonTap()
        voiceManager.speak(text: text, for: activeAgent)
    }
    
    public func toggleSpeechForMessage(_ text: String) {
        ensureVoicePipelinePrepared()
        haptics.buttonTap()
        if voiceManager.isSpeaking {
            voiceManager.stop()
        } else {
            voiceManager.speak(text: text, for: activeAgent)
        }
    }
    
    private var textRequestID: UUID?

    public func cancelCurrentGeneration() {
        textRequestID = nil
        haptics.buttonTap()
        isTyping = false
        voiceStatus = .idle
        AIProgressiveScheduler.shared.cancelAllTasks()
    }

    // MARK: - Envoi de Message & Orchestration Multi-Agents
    
    public func sendMessage(_ explicitText: String? = nil) {
        let text = (explicitText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        
        aiService.syncHistoryFromMessages(messages)
        let userMessage = Message(content: text, isFromUser: true)
        appendMessage(userMessage)
        inputText = ""

        // Commandes vocales et textuelles de traduction continue : priorité sur le LLM.
        // "Je comprends rien" active le mode hébreu → français demandé par l'utilisateur.
        let liveCommand = LiveTranslationCommand.normalize(text)
        let spontaneousPhrase = liveCommand.hasPrefix("mais ")
            ? String(liveCommand.dropFirst(5)) : liveCommand
        let confusionPhrases = [
            "je comprends rien", "je ne comprends rien",
            "je comprends pas", "je ne comprends pas",
            "je comprends rien a l hebreu", "je comprends pas ce qu il dit"
        ]
        let contextualHelp = isContinuousConversationActive &&
            confusionPhrases.contains(spontaneousPhrase)
        if LiveTranslationCommand.isActivationRequest(text) || contextualHelp {
            // Une commande "Translate Live" ouvre par défaut l'écoute HE → FR.
            // Le sélecteur de langues reste modifiable dans l'écran plein format.
            LiveTranslationSession.shared.setLanguages(
                LiveLanguagePair(sourceLanguage: "he", targetLanguage: "fr", isVoiceEnabled: true)
            )
            // Un seul moteur micro à la fois : on ferme Whisper/chat AVANT le plein écran.
            stopVoiceConversation()
            appendMessage(Message(
                content: "🌐 J'ouvre la traduction en direct : hébreu entendu, français affiché et lu. Autorise le micro si iOS le demande.",
                isFromUser: false
            ))
            isTyping = false
            voiceStatus = .idle
            SarahActionCoordinator.shared.dispatch(.openLiveTranslation)
            return
        }

        // Raphaël ouvre un vrai brief de création au lieu d'envoyer une réponse générique.
        // Le même parcours sert aussi à reprendre et améliorer la dernière maquette créée.
        if WebsiteBrief.shouldOpenBuilder(for: text) {
            let isRefinement = WebsiteBrief.isRefinementRequest(text) && websiteDraft != nil
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                activeAgent = .esther
            }
            let guidance = isRefinement
                ? "💻 **Raphaël** — On reprend ta maquette. Je vais te poser quelques questions pour préparer une version améliorée."
                : "💻 **Raphaël** — Parfait. Je vais te poser quelques questions rapides, puis je génère le site à partir de tes réponses. Aucun site par défaut ne sera utilisé."
            appendMessage(Message(content: guidance, isFromUser: false))
            voiceStatus = .idle
            isTyping = false
            isShowingWebsiteBuilder = true
            return
        }
        
        isTyping = true
        voiceStatus = .processing
        
        // Routage intelligent vers l'un des 4 agents (Sarah, Tom, Raphaël, Yohan) avec préservation du contexte
        let currentSelectedAgent = activeAgent
        let responseConversationID = currentConversationId
        let requestID = UUID()
        textRequestID = requestID
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.textRequestID == requestID, self.currentConversationId == responseConversationID else { return }
            self.textRequestID = nil
            self.isTyping = false
            self.voiceStatus = .idle
            self.appendMessage(Message(content: "La réponse a pris trop de temps. Vérifie que Sarah Engine est installé et réessaie.", isFromUser: false))
        }
        multiAgentCoordinator.routeAndProcess(query: text, currentAgent: currentSelectedAgent) { [weak self] response in
            guard let self = self else { return }
            
            DispatchQueue.main.async {
                // Une réponse calculée pour une ancienne discussion ne doit jamais réapparaître
                // dans un nouveau chat après un redémarrage, un archivage ou un changement de fil.
                guard self.currentConversationId == responseConversationID, self.textRequestID == requestID else { return }
                self.textRequestID = nil
                // Basculer l'agent actif selon la décision de routage / passation de main
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    self.activeAgent = response.agent
                }
                
                let rawText = response.text.isEmpty
                    ? "Je n’ai pas réussi à produire une réponse. Tu peux réessayer."
                    : response.text
                // Évite les retours Windows, espaces incohérents et entités HTML
                // visibles dans les bulles sans altérer les langues non latines.
                var responseContent = rawText.decodingHTMLEntities()
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if response.openStudio, response.generatedCode != nil {
                    responseContent += "\n\n🧩 La prévisualisation est prête. Ouvrir le Studio"
                }
                let aiMessage = Message(content: responseContent, isFromUser: false, placeCard: response.placeCard)
                self.appendMessage(aiMessage)
                // En conversation vocale, l'utilisateur doit VOIR la petite
                // carte MapKit sans chercher derrière le grand écran vocal.
                // Fermer uniquement la feuille garde le micro et la parole actifs.
                if response.placeCard != nil && self.isShowingVoiceOrbModal {
                    self.isShowingVoiceOrbModal = false
                }
                self.isTyping = false
                self.voiceStatus = self.isContinuousConversationActive ? .processing : .idle
                
                // Enregistrer l'échange pour maintenir le fil contextuel (mémoire court terme)
                self.aiService.recordExchange(userText: text, assistantResponse: responseContent)
                SemanticMemoryIndex.shared.indexExchange(userText: text, assistantText: responseContent, topicType: response.agent.rawValue)
                
                // Si Raphaël a généré du code, il prépare le studio mais ne l'ouvre jamais
                // de force. L'utilisateur reste dans le chat et choisit lui-même d'ouvrir le rendu.
                if let code = response.generatedCode {
                    self.vaiCurrentCode = code
                }
                
                let shouldSpeakAutomatically = self.isContinuousConversationActive
                if shouldSpeakAutomatically {
                    if let transitionPart = response.handoffSarahTransition,
                       let agentPart = response.handoffAgentGreeting {
                        let src = response.handoffSourceAgent ?? .sarah
                        self.voiceManager.speakHandoff(
                            transitionText: transitionPart.decodingHTMLEntities(),
                            sourceAgent: src,
                            agentGreeting: agentPart.decodingHTMLEntities(),
                            targetAgent: response.agent
                        )
                    } else {
                        let spoken = (response.spokenText.isEmpty ? responseContent : response.spokenText)
                            .decodingHTMLEntities()
                        self.voiceManager.speak(text: spoken, for: response.agent)
                    }
                }
            }
        }
    }

    /// Génère le site uniquement avec le véritable pipeline de modèles de code.
    /// L'ancien faux chemin « modèle local téléchargé -> réponse déterministe » est supprimé.
    public func completeWebsiteBrief(_ brief: WebsiteBrief) {
        let isRefinement = websiteDraft != nil && vaiCurrentCode != nil
        activeAgent = .esther
        websiteDraft = brief
        isShowingWebsiteBuilder = false
        isTyping = true
        voiceStatus = .processing

        if !isRefinement {
            vaiCurrentCode = nil
            VAICodeEngine.shared.resetCurrentWebProject()
        }

        let generationID = UUID()
        websiteGenerationID = generationID
        let prompt = realWebsitePrompt(for: brief, isRefinement: isRefinement)

        appendMessage(Message(
            content: "💻 **Raphaël · génération réelle en cours**\n\nJe transmets ton brief au moteur de code. Aucun dashboard, aucune page type et aucun asset de secours ne seront utilisés.",
            isFromUser: false
        ))

        if isContinuousConversationActive {
            speakWebsiteGuide("J'ai tout le brief. Je lance le vrai moteur de code. Tu peux continuer à me parler et m'interrompre.")
        }

        VAICodeEngine.shared.buildAndTestWebsite(prompt: prompt) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.websiteGenerationID == generationID else { return }
                self.isTyping = false
                self.voiceStatus = self.isContinuousConversationActive ? .processing : .idle

                switch result {
                case .success(let build):
                    self.vaiCurrentCode = build.html
                    self.websiteDraft = brief
                    _ = VAICodeEngine.shared.saveFile(filename: "index.html", content: build.html)

                    let audit = build.browserAudit?.details ?? "WebKit validé"
                    let passedChecks = build.staticAudit.passedChecks.joined(separator: " · ")
                    let warnings = build.staticAudit.warnings.isEmpty
                        ? "aucun avertissement"
                        : build.staticAudit.warnings.joined(separator: " · ")
                    let runtime = build.usedRemoteModels ? "moteur de code configuré" : "moteur IA local"
                    self.appendMessage(Message(
                        content: "💻 **Raphaël · site généré et contrôlé**\n\n**\(brief.name)** est prêt. Pipeline : architecture → code → relecture qualité → WebKit → réparations automatiques si nécessaire.\n\nMoteur : \(runtime)\nContrôle navigateur : \(audit)\nContrôles statiques : \(passedChecks)\nAvertissements : \(warnings)\nRévision : #\(build.revision)\n\n🧩 Ouvrir le Studio",
                        isFromUser: false
                    ))

                    if self.isContinuousConversationActive {
                        self.voiceManager.speak(
                            text: "Le site \(brief.name) est réellement généré et vérifié. Tu peux ouvrir le Studio ou me demander de le modifier.",
                            for: .esther
                        )
                    }

                case .failure(let error):
                    self.appendMessage(Message(
                        content: "💻 **Raphaël · contrôle qualité non validé**\n\n\(error.localizedDescription)\n\nAucun faux site n'a été créé à la place.",
                        isFromUser: false
                    ))
                    if self.isContinuousConversationActive {
                        self.voiceManager.speak(
                            text: "La génération ou son contrôle qualité n'a pas abouti. Je n'ai pas remplacé le résultat par un faux site. Tu peux réessayer ou préciser le brief.",
                            for: .esther
                        )
                    }
                }
            }
        }
    }

    private func realWebsitePrompt(for brief: WebsiteBrief, isRefinement: Bool) -> String {
        let sectionList = brief.sections.joined(separator: ", ")
        let operation = isRefinement
            ? "MODIFICATION : repars du projet existant, conserve les fonctions valides et applique ce nouveau brief sans régression."
            : "NOUVEAU PROJET : conçois le produit, son contenu et son interface depuis zéro."

        let domainRequirements: String
        switch brief.category {
        case "E-commerce":
            domainRequirements = "Catalogue crédible, filtres/recherche utiles, fiche produit ou détail, panier local réellement interactif avec localStorage. Aucun faux paiement ni faux stock serveur."
        case "Restaurant":
            domainRequirements = "Menu réellement lisible avec catégories/prix, informations pratiques et réservation locale avec validation. Ne prétends pas confirmer une table sur un serveur."
        case "Voyage":
            domainRequirements = "Destinations/contenus crédibles, recherche ou filtres locaux si pertinents, itinéraires ou cartes éditoriales. Aucune fausse disponibilité temps réel."
        case "Portfolio":
            domainRequirements = "Projets détaillés, navigation vers les réalisations, filtres ou modales si utiles, présentation personnelle crédible et contact local."
        case "Entreprise":
            domainRequirements = "Proposition de valeur claire, services, preuves/confiance honnêtes, équipe ou méthode si pertinent, contact avec validation locale."
        case "Événement":
            domainRequirements = "Programme, horaires, intervenants ou lieux, inscription locale avec états clairs. Aucun faux billet ou paiement serveur."
        case "SaaS / App":
            domainRequirements = "Hero produit, fonctionnalités concrètes, démonstration interactive locale si possible, tarifs si demandés, FAQ et CTA cohérents. Aucun faux compte cloud."
        case "Blog / média":
            domainRequirements = "Accueil éditorial, cartes d'articles crédibles, catégories/tags, recherche locale et lecture structurée. Aucun faux flux d'actualité temps réel."
        case "Association":
            domainRequirements = "Mission, actions, événements/projets, équipe ou bénévolat, contact/adhésion locale. Ne simule pas de don ou paiement réel."
        default:
            domainRequirements = "Choisis les interactions et composants qui servent réellement l'objectif, sans ajouter de fonctions décoratives inutiles."
        }

        return """
        \(operation)

        BRIEF PRODUIT
        Type : \(brief.category)
        Nom : \(brief.name)
        Objectif : \(brief.purpose)
        Public : \(brief.audience)
        Direction graphique : \(brief.visualStyle)
        Accent : \(brief.accent)
        Sections demandées : \(sectionList)
        Exigences métier : \(domainRequirements)

        CONTRAT DE LIVRAISON
        - Produis un vrai site spécifique au brief, avec une identité visuelle cohérente et du contenu rédigé pour ce public.
        - Retourne un seul index.html autonome avec HTML, CSS et JavaScript intégrés.
        - Mobile-first : 320/390 px, tablette et desktop. Aucun débordement horizontal.
        - Structure sémantique, un seul H1, navigation claire, sections demandées réellement remplies et footer utile.
        - Tous les boutons, menus, filtres, formulaires, accordéons, onglets, modales et liens visibles doivent avoir un comportement réel.
        - Les formulaires valident localement et montrent les états erreur/succès. N'invente jamais un backend.
        - Utilise localStorage pour les fonctions locales persistantes lorsque c'est pertinent.
        - Aucun lorem ipsum, Produit 01, Offre 01, TODO, bouton mort, faux lien ou contenu placeholder.
        - Aucun CDN, police distante, script distant, image distante, logo de marque, asset propriétaire ou URL d'image factice.
        - Les styles nommés sont des inspirations de principes graphiques, jamais des copies de marques.
        - Accessibilité réelle : contrastes, focus visible, labels de formulaires, alt, aria quand nécessaire, reduced motion.
        - Le rendu doit fonctionner hors ligne dans WKWebView.
        - Avant livraison, relis le contenu, vérifie toutes les interactions et corrige les incohérences.
        """
    }

    private func appendMessage(_ msg: Message) {
        ensureConversation(withFirstMessage: msg.content)
        messages.append(msg)
        persistCurrentState()
        
        let convId = currentConversationId?.uuidString ?? UUID().uuidString
        let persisted = SQLiteChatDatabase.PersistedMessage(
            id: msg.id.uuidString,
            conversationId: convId,
            agentId: activeAgent.rawValue,
            sender: msg.isFromUser ? "user" : "assistant",
            content: msg.content,
            timestamp: Int64(msg.timestamp.timeIntervalSince1970 * 1000),
            isAudio: false
        )
        SQLiteChatDatabase.shared.insertMessage(persisted)
    }
    
    private func ensureConversation(withFirstMessage text: String) {
        if currentConversationId == nil || !conversations.contains(where: { $0.id == currentConversationId }) {
            let title = aiService.generateSmartTitle(from: text)
            let newConv = Conversation(title: title)
            conversations.insert(newConv, at: 0)
            currentConversationId = newConv.id
        }
    }
    
    public func introduceSarah() {
        ensureVoicePipelinePrepared()
        haptics.buttonTap()
        let introText = "Bonjour ! 👋 Je suis Sarah, votre agent pilote. À mes côtés se trouvent Tom (Histoire & Géopolitique), Raphaël (Développeur & Code) et Yohan (Traducteur Français ⇄ Hébreu). Que pouvons-nous faire pour vous ?"
        let aiMessage = Message(content: introText, isFromUser: false)
        appendMessage(aiMessage)
        voiceManager.speak(text: introText, for: .sarah)
    }
    
    public func saveVoiceSettings(rate: Float, pitch: Float, vadSensitivity: Float) {
        var state = storageService.loadState()
        state.voiceSettings.speechRate = rate
        state.voiceSettings.speechPitch = pitch
        state.voiceSettings.vadSensitivity = vadSensitivity
        storageService.saveState(state)
    }
}

// MARK: - Gestion de Mémoire & Memory Vault
@available(iOS 14.0, *)
extension ChatViewModel {
    public func clearAllLearnedMemories() {
        storageService.clearAllMemories()
    }
    
    public func speakLearnedResponse(text: String) {
        TTSManager.shared.speak(text: text)
    }
    
    public func deleteLearnedMemory(trigger: String) {
        storageService.deleteMemory(forTrigger: trigger)
    }
    
    public func addLearnedMemory(trigger: String, response: String) {
        storageService.saveMemory(trigger: trigger, response: response)
    }
}
