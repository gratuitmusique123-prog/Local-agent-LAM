import Foundation
import UIKit
import UserNotifications
import CryptoKit

/// Complementary information from the public-facing Oref website feed.
/// Not an official warning system. Polling is foreground-only.
public final class RedAlertService: NSObject {
    public static let shared = RedAlertService()
    public struct AlertItem: Codable {
        public let id: String
        public let title: String
        public let description: String
        public let cities: [String]
        public let timestamp: Date
        public let category: Int
        public var formattedCities: String { cities.joined(separator: ", ") }
    }
    public private(set) var activeAlerts: [AlertItem] = []
    public private(set) var recentAlerts: [AlertItem] = []
    public private(set) var lastCheckDate = Date.distantPast
    public private(set) var lastCheckSucceeded = false
    public private(set) var isMonitoring = false
    private var timer: Timer?
    private var inFlight = false
    private var waiters: [([AlertItem]) -> Void] = []
    private var seen = Set(UserDefaults.standard.stringArray(forKey: "sarahOrefSeenIDs") ?? [])
    public var onNewAlertDetected: ((AlertItem) -> Void)?
    public static let redAlertNotification = NSNotification.Name("SarahRedAlertDidTriggerNotification")
    private override init() { super.init() }

    public func startMonitoring(interval: TimeInterval = 10.0) {
        DispatchQueue.main.async {
            guard !self.isMonitoring else { return }
            self.isMonitoring = true
            self.checkAlerts()
            self.timer = Timer.scheduledTimer(withTimeInterval: max(10, interval), repeats: true) { [weak self] _ in
                self?.checkAlerts()
            }
        }
    }
    public func stopMonitoring() {
        DispatchQueue.main.async {
            self.isMonitoring = false
            self.timer?.invalidate()
            self.timer = nil
        }
    }

    /// Reject malformed responses instead of claiming there are no alerts.
    static func parse(_ data: Data, now: Date = Date()) throws -> [AlertItem] {
        let cleaned = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard let cleaned else { throw URLError(.cannotDecodeContentData) }
        if cleaned.isEmpty { return [] }
        guard let bytes = cleaned.data(using: .utf8) else { throw URLError(.cannotDecodeContentData) }
        let decoded = try JSONSerialization.jsonObject(with: bytes)
        let rows: [[String: Any]]
        if let array = decoded as? [[String: Any]] { rows = array }
        else if let one = decoded as? [String: Any] { rows = [one] }
        else { throw URLError(.cannotParseResponse) }
        return try rows.compactMap { row in
            let areas = (row["data"] as? [String]) ?? (row["data"] as? String).map { [$0] } ?? []
            let cities = areas.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !cities.isEmpty, let title = row["title"] as? String, !title.isEmpty,
                  let description = row["desc"] as? String else { throw URLError(.cannotParseResponse) }
            let categoryValue = row["cat"] ?? row["category"]
            guard let category = (categoryValue as? NSNumber)?.intValue ?? (categoryValue as? String).flatMap(Int.init) else { throw URLError(.cannotParseResponse) }
            if title.contains("בדיקה") || description.contains("בדיקה") || title.lowercased().contains("test") { return nil }
            let rawID = (row["id"] as? String) ?? (row["id"] as? NSNumber)?.stringValue
            let time = (row["alertStartTime"] as? NSNumber)?.doubleValue
            guard let identity = rawID ?? time.map({ String($0) }), !identity.isEmpty else { throw URLError(.cannotParseResponse) }
            let key = [identity, String(category), cities.sorted().joined(separator: "|")].joined(separator: "|")
            let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            let date = time.map { Date(timeIntervalSince1970: $0) } ?? now
            // A stale event may be informative in history but must not be presented as a fresh warning.
            if let time, abs(now.timeIntervalSince1970 - time) > 180 { throw URLError(.cannotParseResponse) }
            return AlertItem(id: id, title: title, description: description, cities: cities, timestamp: date, category: category)
        }
    }

    public func checkAlerts(completion: (([AlertItem]) -> Void)? = nil) {
        DispatchQueue.main.async {
            if let completion { self.waiters.append(completion) }
            guard !self.inFlight else { return }
            self.inFlight = true
            guard let url = URL(string: "https://www.oref.org.il/WarningMessages/alert/alerts.json") else {
                self.finish(.failure(URLError(.badURL))); return
            }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.setValue("https://www.oref.org.il/", forHTTPHeaderField: "Referer")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            URLSession.shared.dataTask(with: req) { data, response, error in
                let result = Result<[AlertItem], Error> {
                    if let error { throw error }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          let data else { throw URLError(.badServerResponse) }
                    return try Self.parse(data)
                }
                DispatchQueue.main.async { self.finish(result) }
            }.resume()
        }
    }
    private func finish(_ result: Result<[AlertItem], Error>) {
        inFlight = false
        switch result {
        case .failure:
            lastCheckSucceeded = false
            // Never reuse an earlier alert as fresh or imply that an unavailable feed is safe.
            activeAlerts = []
        case .success(let alerts):
            lastCheckDate = Date()
            lastCheckSucceeded = true
            activeAlerts = alerts
            for alert in alerts where seen.insert(alert.id).inserted {
                recentAlerts.insert(alert, at: 0)
                if recentAlerts.count > 40 { recentAlerts.removeLast() }
                NotificationCenter.default.post(name: Self.redAlertNotification, object: alert)
                onNewAlertDetected?(alert)
                if isMonitoring && UserDefaults.standard.bool(forKey: "sarahIsraelAlertsEnabled") {
                    let content = UNMutableNotificationContent()
                    content.title = "Local Agent · Yoan"
                    content.body = alert.formattedCities + " : " + alert.title + ". Consulte les consignes officielles du Pikoud HaOref."
                    content.sound = .default
                    content.interruptionLevel = .active
                    content.userInfo = ["sarahIsraelInfo": true, "source": "oref.org.il", "alertID": alert.id,
                                        "areas": alert.cities, "alertTitle": alert.title, "instructions": alert.description,
                                        "receivedAt": alert.timestamp.timeIntervalSince1970, "alertType": "information"]
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "oref-" + alert.id, content: content, trigger: nil))
                }
            }
            if seen.count > 500 { seen = Set(recentAlerts.map(\.id)) }
            UserDefaults.standard.set(Array(seen), forKey: "sarahOrefSeenIDs")
        }
        let callbacks = waiters
        waiters.removeAll()
        callbacks.forEach { $0(activeAlerts) }
    }
    public func getSecurityStatusSummary(completion: @escaping (String) -> Void) {
        checkAlerts { alerts in
            guard self.lastCheckSucceeded else {
                completion("Le flux d'information du Pikoud HaOref est indisponible ou illisible. Impossible de confirmer la situation. Consulte l'application officielle et les sirènes locales.")
                return
            }
            guard !alerts.isEmpty else {
                completion("Aucun événement affiché par le flux consulté à cet instant. Cela ne confirme pas que la zone est sûre. Suis les alertes et consignes officielles.")
                return
            }
            completion("Information reçue du flux oref.org.il : " + alerts.map { $0.title + " · " + $0.formattedCities + " · " + $0.description }.joined(separator: "\n") + "\nConsulte immédiatement les consignes officielles correspondant à ta zone.")
        }
    }
}
