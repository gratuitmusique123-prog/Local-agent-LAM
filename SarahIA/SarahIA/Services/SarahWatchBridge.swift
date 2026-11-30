import Foundation
import AVFoundation
import Combine
import WatchConnectivity
import UIKit
import UserNotifications

/// Pont WatchConnectivity pour Sarahia Watch 1.0.0.
/// Le micro de l'iPhone n'est jamais ouvert quand la montre est la source.
final class SarahWatchBridge: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = SarahWatchBridge()

    @Published private(set) var isWatchInstalled = false
    @Published private(set) var isWatchReachable = false

    private var lastLaunchNotice: Date?

    private override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        updateStatus(session)
    }

    private func updateStatus(_ session: WCSession) {
        let installed = session.isPaired && session.isWatchAppInstalled
        DispatchQueue.main.async {
            self.isWatchInstalled = installed
            self.isWatchReachable = installed && session.isReachable
        }
    }

    var watchInstalledNow: Bool {
        WCSession.isSupported() && WCSession.default.isPaired && WCSession.default.isWatchAppInstalled
    }

    func requestStart() -> Bool {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return false }
        WCSession.default.sendMessage(["type": "iphone.start"], replyHandler: nil) { error in
            DispatchQueue.main.async {
                LiveTranslationSession.shared.setWatchError("Liaison Apple Watch : \(error.localizedDescription)")
            }
        }
        return true
    }

    func requestStop() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        let message: [String: Any] = ["type": "iphone.stop", "stoppedAt": Date().timeIntervalSince1970]
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil, errorHandler: { _ in
                session.transferUserInfo(message)
            })
        } else {
            session.transferUserInfo(message)
        }
    }

    func sendTranscript(hebrew: String, french: String) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["type": "phone.transcript",
                                       "he": hebrew,
                                       "fr": french],
                                      replyHandler: nil, errorHandler: nil)
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                 error: Error?) {
        updateStatus(session)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        updateStatus(session)
    }

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        updateStatus(session)
        if !session.isReachable {
            DispatchQueue.main.async {
                LiveTranslationSession.shared.watchDisconnected()
            }
        }
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        updateStatus(session)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard userInfo["type"] as? String == "watch.stop" else { return }
        handleMessage(userInfo)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleMessage(message)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        if message["type"] as? String == "watch.start", message["mode"] as? String == "translate" {
            DispatchQueue.main.async {
                replyHandler(self.prepareTranslation(voice: message["voice"] as? Bool ?? true))
            }
            return
        }
        if message["type"] as? String == "watch.voice", let enabled = message["enabled"] as? Bool {
            DispatchQueue.main.async {
                let live = LiveTranslationSession.shared
                if live.isActive && live.microphoneSource == .watch && live.languagePair.isVoiceEnabled != enabled {
                    live.toggleVoice()
                }
                replyHandler(["enabled": enabled])
            }
            return
        }
        replyHandler(["text": "iPhone connecté"])
        handleMessage(message)
    }

    private func handleMessage(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        DispatchQueue.main.async {
            switch type {
            case "watch.start":
                // Le mode vocal de la Watch a une UI dédiée mais son dialogue
                // avec le LLM n'est pas encore branché dans ce premier prototype.
                guard (message["mode"] as? String) == "translate" else { return }
                _ = self.prepareTranslation(voice: message["voice"] as? Bool ?? true)
            case "watch.stop":
                let live = LiveTranslationSession.shared
                if let stoppedAt = message["stoppedAt"] as? Double,
                   stoppedAt < live.watchSessionStartedAt.timeIntervalSince1970 { return }
                if live.microphoneSource == .watch {
                    live.stop(notifyWatch: false)
                }
            default: break
            }
        }
    }

    func sendStatus(_ text: String) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["type": "phone.status", "text": text],
                                      replyHandler: nil, errorHandler: nil)
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        // 'SAR1' = PCM signé 16-bit LE / 16 kHz / 1 canal.
        guard messageData.count > 4,
              messageData.prefix(4).elementsEqual([0x53, 0x41, 0x52, 0x31]),
              (messageData.count - 4) % 2 == 0 else { return }
        DispatchQueue.main.async {
            LiveTranslationSession.shared.ingestWatchPCM(messageData)
        }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                 replyHandler: @escaping (Data) -> Void) {
        guard messageData.count > 4, messageData.count <= 65_536,
              messageData.prefix(4).elementsEqual([0x53, 0x41, 0x52, 0x31]),
              (messageData.count - 4) % 2 == 0 else {
            replyHandler(Data())
            return
        }
        DispatchQueue.main.async {
            LiveTranslationSession.shared.ingestWatchPCM(messageData)
            replyHandler(Data([1]))
        }
    }

    private func prepareTranslation(voice: Bool) -> [String: Any] {
        let live = LiveTranslationSession.shared
        if live.isActive && live.microphoneSource == .watch { return ["ready": true] }
        // iOS may wake the receiver in the background without permitting
        // a long-running transcription session. Request foreground if needed.
        guard UIApplication.shared.applicationState == .active else {
            if lastLaunchNotice.map({ Date().timeIntervalSince($0) > 45 }) ?? true {
                lastLaunchNotice = Date()
                let content = UNMutableNotificationContent()
                content.title = "Translate Live"
                content.body = "Apple Watch : hébreu → français. Touchez pour démarrer la traduction."
                content.sound = .default
                content.userInfo = ["watchTranslation": true]
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "watch-translation-start", content: content, trigger: nil),
                    withCompletionHandler: nil)
            }
            return ["ready": false, "text": "Ouvre la notification sur l’iPhone."]
        }
        if live.isActive && live.microphoneSource != .watch {
            live.stop(notifyWatch: false)
        }
        live.setLanguages(LiveLanguagePair(sourceLanguage: "he", targetLanguage: "fr", isVoiceEnabled: voice))
        live.startFromWatch()
        guard live.isActive && live.microphoneSource == .watch else {
            return ["ready": false, "text": "Moteur indisponible. Réessaie."]
        }
        lastLaunchNotice = nil
        NotificationCenter.default.post(name: .sarahPresentLiveTranslation, object: nil)
        return ["ready": true]
    }
}
