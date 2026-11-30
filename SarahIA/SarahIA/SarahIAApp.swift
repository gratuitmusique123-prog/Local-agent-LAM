import UIKit
import SwiftUI
import UserNotifications
import AVFoundation
import WatchConnectivity
import Security

/// Point d'entrée UIKit de Sarah IA.
///
/// Xcode 27 / iOS 27 exige désormais le cycle de vie UIScene pour les applications
/// construites avec le SDK moderne. L'AppDelegate reste responsable des services
/// globaux, tandis que SceneDelegate crée et affiche la fenêtre principale.
@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    /// Conservé uniquement pour compatibilité avec certains appels hérités.
    /// La fenêtre active appartient maintenant à SceneDelegate.
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // HOTFIX démarrage : aucune migration lourde, aucun modèle IA, aucun moteur
        // audio et aucune base secondaire ne sont initialisés avant le premier écran.
        SessionTimeoutManager.shared.prepareForProcessLaunch(
            didResetUserStateForNewBuild: false
        )

        UNUserNotificationCenter.current().delegate = self
        _ = SarahWatchBridge.shared // Activation légère de WatchConnectivity

        DispatchQueue.main.async {
            NotificationService.shared.clearBadge()
        }

        return true
    }

    // Le chat reste en portrait ; seule la traduction demande le paysage.
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        SarahTranslationOrientation.isLive ? .landscape : .portrait
    }

    // MARK: - UIScene lifecycle (obligatoire avec le SDK iOS 27)

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func application(
        _ application: UIApplication,
        didDiscardSceneSessions sceneSessions: Set<UISceneSession>
    ) {
        // Aucune ressource persistante attachée à une scène.
    }

    // MARK: - Notifications

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        DispatchQueue.main.async { SarahPushRelayClient.shared.register(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        DispatchQueue.main.async { SarahPushRelayClient.shared.registrationFailed(error) }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let info = notification.request.content.userInfo
        DispatchQueue.main.async { YoanAlertPresenter.shared.receive(info, opened: false) }
        if #available(iOS 14.0, *) {
            completionHandler([.banner, .sound, .badge])
        } else {
            completionHandler([.alert, .sound, .badge])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        NotificationService.shared.clearBadge()
        let info = response.notification.request.content.userInfo
        DispatchQueue.main.async {
            if !YoanAlertPresenter.shared.receive(info, opened: true) {
                SarahWatchBridge.shared.resumeTranslationFromNotification(info)
            }
        }
        completionHandler()
    }

    // MARK: - Deep links

    func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey : Any] = [:]
    ) -> Bool {
        Self.handleDeepLink(url)
        return true
    }

    static func handleDeepLink(_ url: URL) {
        guard let host = url.host?.lowercased() else { return }

        NotificationCenter.default.post(
            name: NSNotification.Name("SarahOpenDeepLink"),
            object: host
        )

        if host == "torch" {
            _ = DeviceController.shared.toggleTorch(enable: nil)
        }
    }

    // MARK: - Finalisation du téléchargement Background (URLSession GGUF)

    public static var backgroundSessionCompletionHandler: (() -> Void)?

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppDelegate.backgroundSessionCompletionHandler = completionHandler
        print("⚡ [AppDelegate] URLSession Background réveillée pour l'identifiant : \(identifier)")
    }
}

/// Gère la fenêtre principale et le cycle de vie visible de Sarah IA.
/// Déclaré dans ce même fichier afin d'éviter tout risque de cible Xcode oubliée.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        let contentView = ContentView()
        let hostingController = UIHostingController(rootView: contentView)
        hostingController.view.backgroundColor = .black

        window.rootViewController = hostingController
        self.window = window
        window.makeKeyAndVisible()

        // Un deep link peut être à l'origine même de la création de la scène.
        if let url = connectionOptions.urlContexts.first?.url {
            AppDelegate.handleDeepLink(url)
        }
        if let response = connectionOptions.notificationResponse {
            let info = response.notification.request.content.userInfo
            if !YoanAlertPresenter.shared.receive(info, opened: true) {
                SarahWatchBridge.shared.resumeTranslationFromNotification(info)
            }
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        SessionTimeoutManager.shared.checkAndResetSessionIfNeeded()
        NotificationService.shared.requestPermission()
        SarahWatchBridge.shared.resumePendingNotification()
        YoanAlertPresenter.shared.presentIfNeeded()
        SarahPushRelayClient.shared.refreshRegistrationIfConfigured()
        if UserDefaults.standard.bool(forKey: "sarahIsraelAlertsEnabled") { RedAlertService.shared.startMonitoring() }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        SessionTimeoutManager.shared.recordAppBackgroundTime()
        RedAlertService.shared.stopMonitoring()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        AppDelegate.handleDeepLink(url)
    }
}


// Optional personal APNs relay. Secrets never belong in the repository or app bundle.
final class SarahPushRelayClient: ObservableObject {
    static let shared = SarahPushRelayClient()
    @Published private(set) var status = "Relais push non configuré"
    @Published private(set) var registered = false
    private var deviceToken: Data?
    private var registering = false
    private let service = "com.sarahia.personalPushRelay"
    var serverURL: String { UserDefaults.standard.string(forKey: "sarahPushRelayURL") ?? "" }
    private var secret: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "enrollment",
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private func storeSecret(_ value: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "enrollment"]
        SecItemDelete(q as CFDictionary)
        var item = q
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    func configure(url: String, secret: String) {
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let components = URLComponents(string: clean), components.scheme == "https",
              components.host != nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, secret.utf8.count >= 32 else {
            status = "Adresse HTTPS ou clé d’inscription invalide."
            return
        }
        guard storeSecret(secret) else { status = "Impossible d'enregistrer la clé dans le trousseau."; return }
        UserDefaults.standard.set(clean, forKey: "sarahPushRelayURL")
        registered = false
        refreshRegistrationIfConfigured()
    }
    func refreshRegistrationIfConfigured() {
        guard !serverURL.isEmpty, secret != nil, !registering else { return }
        if let token = deviceToken { register(token); return }
        registering = true
        status = "Enregistrement APNs en cours…"
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                guard granted else { self.registering = false; self.status = "Notifications refusées dans Réglages."; return }
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }
    func registrationFailed(_ error: Error) {
        registering = false
        registered = false
        status = "APNs indisponible : vérifie la capacité Push Notifications et la signature."
    }
    func register(_ token: Data) {
        deviceToken = token
        guard let secret, let url = URL(string: serverURL + "/v1/device"), url.scheme == "https" else {
            registering = false
            return
        }
        registering = true
        let enabled = UserDefaults.standard.bool(forKey: "sarahIsraelAlertsEnabled")
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "token": token.map { String(format: "%02x", $0) }.joined(), "israel": enabled
        ])
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                self.registering = false
                guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      json["registered"] as? Bool == true else {
                    self.registered = false
                    self.status = "Relais indisponible ou inscription refusée. Les push ne sont pas confirmés."
                    return
                }
                self.registered = true
                let feed = json["feed"] as? String ?? "unknown"
                self.status = enabled ? "Relais inscrit · flux : " + feed : "Relais inscrit · informations Israël désactivées"
                self.syncWatchCredentials()
            }
        }.resume()
    }
    func scheduleRemoteAlertTest(completion: @escaping (String) -> Void) {
        guard registered, let secret, let url = URL(string: serverURL + "/v1/test-alert"), url.scheme == "https" else {
            completion(YoanWords.pick("Relais push non connecté.", "Push relay not connected.", "שרת ההתראות אינו מחובר.")); return
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      json["scheduled"] as? Bool == true else {
                    completion(YoanWords.pick("Test push non confirmé. Vérifie le relais.", "Push test not confirmed. Check the relay.", "בדיקת ההתראה לא אושרה.")); return
                }
                completion(YoanWords.pick("Test push programmé dans 60 secondes. Verrouille ton iPhone.", "Push test scheduled in 60 seconds. Lock your iPhone.", "בדיקת התראה בעוד 60 שניות. נעלו את הטלפון."))
            }
        }.resume()
    }
    func syncWatchCredentials() {
        guard registered, let secret, WCSession.isSupported(),
              WCSession.default.activationState == .activated, WCSession.default.isPaired,
              WCSession.default.isWatchAppInstalled else { return }
        var context = WCSession.default.applicationContext
        context["sarahPushRelayURL"] = serverURL
        context["sarahPushRelaySecret"] = secret
        try? WCSession.default.updateApplicationContext(context)
    }
}


// Yoan: informational alerts and a completely isolated simulation.
enum YoanWords {
    static var language: String {
        Locale.preferredLanguages.first?.components(separatedBy: "-").first?.lowercased() ?? "en"
    }
    static func pick(_ fr: String, _ en: String, _ he: String) -> String {
        switch language { case "fr": return fr; case "he", "iw": return he; default: return en }
    }
    static func encouragement(_ id: String) -> String {
        let phrases = [
            pick("Prends soin de toi.", "Take good care of yourself.", "שמרו על עצמכם."),
            pick("Un peu de douceur pour la suite.", "Wishing you a gentler moment.", "מאחלים לכם רגע של שלווה."),
            pick("Reste entouré de tes proches si tu le souhaites.", "Stay connected with your loved ones if you wish.", "הישארו בקשר עם האנשים הקרובים אליכם."),
            pick("Accorde-toi un moment de calme.", "Give yourself a quiet moment.", "תנו לעצמכם רגע של שקט."),
            pick("Pense à prendre soin de tes proches.", "Remember to care for your loved ones.", "זכרו לדאוג ליקיריכם."),
            pick("Chaque geste de prudence compte.", "Every careful step matters.", "כל צעד של זהירות חשוב.")
        ]
        let hash = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 100003 }
        return phrases[hash % phrases.count]
    }
}
private struct YoanDisplayEvent: Identifiable {
    let id: String
    let cities: [String]
    let title: String
    let instructions: String
    let type: String
    let source: String
    let received: Date
    let isTest: Bool
    let isLocal: Bool
    var isEnded: Bool { type == "endAlert" && source == "Pikoud HaOref via Siren" && !isTest }
}
final class YoanAlertPresenter: ObservableObject {
    static let shared = YoanAlertPresenter()
    @Published fileprivate var event: YoanDisplayEvent?
    private weak var host: UIViewController?
    private var seen = Set<String>()
    private var lastLocalActive: [String: Date] = [:]
    private var lastLocalEnd: [String: Date] = [:]
    private init() {}
    static func scheduleTest(completion: @escaping (String) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            guard granted, error == nil else {
                DispatchQueue.main.async { completion(YoanWords.pick("Autorise les notifications dans Réglages.", "Allow notifications in Settings.", "יש לאפשר התראות בהגדרות.")) }
                return
            }
            let start = Date().addingTimeInterval(60)
            let id = "yoan-local-test"
            let content = UNMutableNotificationContent()
            content.title = YoanWords.pick("Local Agent · TEST Yoan", "Local Agent · Yoan TEST", "Local Agent · בדיקת יואן")
            content.body = YoanWords.pick("SIMULATION à Netanya. Aucun danger réel. Touche pour ouvrir le test.", "SIMULATION in Netanya. No real danger. Tap to open the test.", "תרגיל בנתניה בלבד. אין סכנה אמיתית. לחצו לפתיחת הבדיקה.")
            content.sound = .default
            content.interruptionLevel = .active
            content.userInfo = ["yoanSimulation": true, "alertID": UUID().uuidString,
                                "scheduledAt": start.timeIntervalSince1970, "source": "local-test"]
            center.removePendingNotificationRequests(withIdentifiers: [id])
            center.removeDeliveredNotifications(withIdentifiers: [id])
            let request = UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
            center.add(request) { error in
                DispatchQueue.main.async {
                    completion(error == nil
                        ? YoanWords.pick("Test programmé dans 60 secondes. Verrouille ton iPhone.", "Test scheduled in 60 seconds. Lock your iPhone.", "הבדיקה תתחיל בעוד 60 שניות. נעלו את הטלפון.")
                        : YoanWords.pick("Impossible de programmer la notification.", "Could not schedule the notification.", "לא ניתן לתזמן את ההתראה."))
                }
            }
        }
    }
    static func cancelLocalTest() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["yoan-local-test"])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["yoan-local-test"])
    }
    @discardableResult func receive(_ info: [AnyHashable: Any], opened: Bool) -> Bool {
        if info["yoanSimulation"] as? Bool == true {
            guard let stamp = info["scheduledAt"] as? Double,
                  abs(Date().timeIntervalSince1970 - stamp) < 600,
                  let id = info["alertID"] as? String else { return true }
            if event?.isTest == false { return true } // real information takes precedence
            if event?.id == id { presentIfNeeded(); return true }
            event = YoanDisplayEvent(id: id, cities: [YoanWords.pick("Netanya", "Netanya", "נתניה")],
                title: "", instructions: "", type: "test", source: "simulation",
                received: Date(timeIntervalSince1970: stamp), isTest: true, isLocal: true)
            presentIfNeeded()
            return true
        }
        guard info["sarahIsraelInfo"] as? Bool == true else { return false }
        guard UserDefaults.standard.bool(forKey: "sarahIsraelAlertsEnabled"),
              let id = info["alertID"] as? String,
              let cities = info["areas"] as? [String], !cities.isEmpty,
              let source = info["source"] as? String, ["oref.org.il", "Pikoud HaOref via Siren"].contains(source),
              let stamp = info["receivedAt"] as? Double else { return true }
        let date = Date(timeIntervalSince1970: stamp)
        let age = Date().timeIntervalSince(date)
        guard age >= -15, age <= 180 else { return true }
        let type = info["alertType"] as? String ?? "information"
        guard !type.lowercased().hasSuffix("drill") else { return true }
        let zone = UserDefaults.standard.string(forKey: "yoanSelectedZone")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let local = !zone.isEmpty && cities.contains(zone) // exact official zone, no unsafe fuzzy matching
        let key = zone
        if type == "endAlert" {
            guard local, source == "Pikoud HaOref via Siren",
                  let started = lastLocalActive[key], date >= started,
                  lastLocalEnd[key].map({ date > $0 }) ?? true else { return true }
            lastLocalEnd[key] = date
        } else if local && type != "newsFlash" {
            guard lastLocalEnd[key].map({ date > $0 }) ?? true else { return true }
            lastLocalActive[key] = max(lastLocalActive[key] ?? .distantPast, date)
        }
        if event?.id == id { presentIfNeeded(); return true }
        if !opened && !local { return true }
        if !opened && !seen.insert(id).inserted { return true }
        if seen.count > 500 { seen = [id] }
        if event?.isLocal == true && event?.isTest == false && !local { return true }
        event = YoanDisplayEvent(id: id, cities: cities, title: info["alertTitle"] as? String ?? "",
            instructions: info["instructions"] as? String ?? "", type: type, source: source,
            received: date, isTest: false, isLocal: local)
        presentIfNeeded()
        return true
    }
    func presentIfNeeded() {
        guard event != nil, host == nil, UIApplication.shared.applicationState == .active else { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        guard !top.isBeingDismissed, !top.isBeingPresented else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.presentIfNeeded() }; return
        }
        let controller = UIHostingController(rootView: YoanSafetyScreen(presenter: self))
        controller.modalPresentationStyle = .overFullScreen
        controller.isModalInPresentation = true
        host = controller
        top.present(controller, animated: true)
    }
    func close() {
        event = nil
        host?.dismiss(animated: true)
        host = nil
    }
}
private struct YoanSafetyScreen: View {
    @ObservedObject var presenter: YoanAlertPresenter
    var body: some View {
        if let event = presenter.event {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(event.received))
                let testRemaining = max(0, 90 - Int(elapsed))
                let ended = event.isEnded || (event.isTest && elapsed >= 100)
                let waiting = event.isTest && !ended && testRemaining == 0
                let warning = event.isTest || event.isLocal
                let blue = ended || !warning
                let color = blue ? Color(red: 0.02, green: 0.23, blue: 0.60) : waiting ? Color(red: 0.68, green: 0.28, blue: 0.04) : Color(red: 0.75, green: 0.015, blue: 0.08)
                ZStack {
                    LinearGradient(colors: [color, color.opacity(0.82), Color.black.opacity(0.96)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
                    ScrollView {
                        VStack(spacing: 17) {
                            Text("Local Agent · Yoan").font(.headline)
                            if event.isTest {
                                Text(YoanWords.pick("SIMULATION · AUCUN DANGER RÉEL", "SIMULATION · NO REAL DANGER", "תרגיל בלבד · אין סכנה אמיתית"))
                                    .font(.caption.bold()).padding(8).background(.white.opacity(0.2), in: Capsule())
                            }
                            Text(event.cities.joined(separator: " · ")).font(.system(size: 37, weight: .black)).multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.6)
                            Text(ended ? YoanWords.pick("FIN CONFIRMÉE", "END CONFIRMED", "סיום האירוע") : waiting ? YoanWords.pick("ATTENTE DES CONSIGNES", "AWAIT INSTRUCTIONS", "המתינו להנחיות") : warning ? YoanWords.pick("ALERTE", "ALERT", "התרעה") : YoanWords.pick("INFORMATION ISRAËL", "ISRAEL INFORMATION", "מידע מישראל"))
                                .font(.title2.bold()).padding(10).background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 16))
                            if ended {
                                YoanReassuringFace().frame(width: 228, height: 228).accessibilityLabel(YoanWords.pick("Visage souriant", "Smiling face", "פנים מחייכות"))
                                Text(YoanWords.encouragement(event.id)).font(.title2.bold()).multilineTextAlignment(.center)
                                Text(event.isTest ? YoanWords.pick("Simulation terminée. Aucune alerte réelle.", "Simulation finished. No real alert.", "התרגיל הסתיים. אין התרעה אמיתית.") : YoanWords.pick("Fin signalée par la source. Suis les dernières consignes officielles de ta zone.", "End reported by the source. Follow the latest official instructions for your area.", "התקבל דיווח על סיום האירוע. יש לפעול לפי ההנחיות העדכניות של פיקוד העורף.")).multilineTextAlignment(.center)
                            } else if event.isTest && !waiting {
                                ZStack {
                                    Circle().stroke(.white.opacity(0.2), lineWidth: 13)
                                    Circle().trim(from: 0, to: CGFloat(testRemaining) / 90).stroke(.white, style: StrokeStyle(lineWidth: 13, lineCap: .round)).rotationEffect(.degrees(-90))
                                    Text(String(format: "%02d:%02d", testRemaining/60, testRemaining%60)).font(.system(size: 55, weight: .heavy, design: .monospaced))
                                }.frame(width: 224, height: 224)
                                Text(YoanWords.pick("Délai fictif de mise à l’abri", "Simulated shelter time", "זמן הגעה למרחב מוגן בתרגיל")).font(.caption.bold())
                                Text(YoanWords.pick("Exercice : allez à l’abri immédiatement.", "Exercise: seek shelter immediately.", "תרגיל: היכנסו מיד למרחב המוגן.")).font(.title.bold()).multilineTextAlignment(.center)
                            } else {
                                Image(systemName: waiting ? "hourglass" : "exclamationmark.triangle.fill").font(.system(size: 92)).padding(18)
                                Text(waiting ? YoanWords.pick("Exercice : attendre les consignes.", "Exercise: await instructions.", "תרגיל: המתינו להנחיות.") : YoanWords.pick("Consulte immédiatement les consignes officielles.", "Check official instructions immediately.", "יש לעיין מיד בהנחיות פיקוד העורף.")).font(.title2.bold()).multilineTextAlignment(.center)
                                if !event.title.isEmpty { Text(event.title).font(.headline) }
                                if !event.instructions.isEmpty { Text(event.instructions).multilineTextAlignment(.center) }
                            }
                            if !event.isTest {
                                Text(event.source + " · " + YoanWords.pick("Information complémentaire", "Supplementary information", "מידע משלים")).font(.caption)
                                Link(YoanWords.pick("Consignes officielles", "Official guidance", "הנחיות רשמיות"), destination: URL(string: "https://www.oref.org.il/")!).padding(10)
                            }
                            Button(YoanWords.pick("Fermer", "Close", "סגור")) { presenter.close() }.font(.headline).padding(14).frame(maxWidth: .infinity).background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 15))
                        }.frame(maxWidth: 520).padding(22).frame(maxWidth: .infinity)
                    }
                }.foregroundStyle(.white).preferredColorScheme(.dark)
            }
        }
    }
}
// Original vector face, inspired by the approved mock-up; no external image dependency.
private struct YoanReassuringFace: View {
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red: 1, green: 0.97, blue: 0.59), Color(red: 1, green: 0.76, blue: 0.13), Color(red: 0.95, green: 0.43, blue: 0.04)], center: .topLeading, startRadius: 5, endRadius: 240)).shadow(color: .cyan.opacity(0.65), radius: 20)
            HStack(spacing: 44) {
                ForEach(0..<2, id: \.self) { _ in
                    ZStack(alignment: .topLeading) {
                        Ellipse().fill(Color(red: 0.24, green: 0.095, blue: 0.035)).frame(width: 35, height: 44)
                        Circle().fill(.white).frame(width: 12, height: 12).offset(x: 8, y: 7)
                    }
                }
            }.offset(y: -24)
            HStack(spacing: 86) {
                Capsule().fill(.pink.opacity(0.5)).frame(width: 40, height: 23)
                Capsule().fill(.pink.opacity(0.5)).frame(width: 40, height: 23)
            }.offset(y: 15)
            Path { p in
                p.move(to: CGPoint(x: 78, y: 135))
                p.addQuadCurve(to: CGPoint(x: 150, y: 135), control: CGPoint(x: 114, y: 176))
            }.stroke(Color(red: 0.48, green: 0.15, blue: 0.04), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            HStack(spacing: 108) {
                Capsule().fill(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom)).frame(width: 45, height: 76).rotationEffect(.degrees(-34))
                Capsule().fill(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom)).frame(width: 45, height: 76).rotationEffect(.degrees(34))
            }.offset(y: 72)
        }
    }
}
