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
        DispatchQueue.main.async { SarahWatchBridge.shared.resumeTranslationFromNotification(info) }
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
            SarahWatchBridge.shared.resumeTranslationFromNotification(response.notification.request.content.userInfo)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        SessionTimeoutManager.shared.checkAndResetSessionIfNeeded()
        NotificationService.shared.requestPermission()
        SarahWatchBridge.shared.resumePendingNotification()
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
