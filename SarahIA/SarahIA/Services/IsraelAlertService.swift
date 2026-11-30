import Foundation
import CoreLocation

// MARK: - 1. Structure Universelle d'Événement d'Alerte (AlertEvent)

public struct AlertEvent: Codable, Equatable, Identifiable {
    public let id: String
    public let timestamp: Date
    public let type: String // Ex: "Tir de roquettes", "Infiltration de drone"
    public let affectedAreas: [String]
    public let source: String // "Commandement du Front intérieur" ou "SARAH_TEST_ENGINE"
    public let isOfficial: Bool
    public let isTest: Bool
    public let status: String // "active", "cleared", "test"
    public let coordinates: [Double] // [latitude, longitude]
    public let descriptionText: String
    public let cityName: String
    
    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        type: String = "Alerte de Sécurité",
        affectedAreas: [String] = [],
        source: String = "Commandement du Front intérieur",
        isOfficial: Bool = true,
        isTest: Bool = false,
        status: String = "active",
        coordinates: [Double] = [32.0853, 34.7818],
        descriptionText: String = "Mise à l'abri requise dans la zone concernée",
        cityName: String = "Tel Aviv"
    ) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.affectedAreas = affectedAreas
        self.source = source
        self.isOfficial = isOfficial
        self.isTest = isTest
        self.status = status
        self.coordinates = coordinates
        self.descriptionText = descriptionText
        self.cityName = cityName
    }
    
    public var latitude: Double {
        coordinates.first ?? 32.0853
    }
    
    public var longitude: Double {
        coordinates.count > 1 ? coordinates[1] : 34.7818
    }
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
    
    public var formattedTime: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: timestamp)
    }
}

// MARK: - 2. Service Officiel d'Alertes d'Israël (IsraelAlertService)

public final class IsraelAlertService: NSObject {
    public static let shared = IsraelAlertService()
    
    public private(set) var activeAlerts: [AlertEvent] = []
    public private(set) var recentAlerts: [AlertEvent] = []
    public private(set) var isMonitoring: Bool = false
    public private(set) var lastAlertIDs: Set<String> = []
    
    private var monitoringTimer: Timer?
    private var autoStopTimer: Timer?
    
    public var onNewOfficialAlertDetected: ((AlertEvent) -> Void)?
    
    private override init() {
        super.init()
    }
    
    // MARK: - Surveillance Temporaire (Mode "C'est chaud en Israël" - 10 min max)
    
    public func activateTemporaryMonitoring(durationMinutes: Double = 10.0, pollingIntervalSeconds: Double = 60.0) {
        stopMonitoring()
        isMonitoring = true
        checkOfficialAlerts()
        
        DispatchQueue.main.async { [weak self] in
            // Polling régulier de 60s
            self?.monitoringTimer = Timer.scheduledTimer(withTimeInterval: pollingIntervalSeconds, repeats: true) { [weak self] _ in
                self?.checkOfficialAlerts()
            }
            
            // Arrêt automatique garanti après 10 minutes
            self?.autoStopTimer = Timer.scheduledTimer(withTimeInterval: durationMinutes * 60.0, repeats: false) { [weak self] _ in
                self?.stopMonitoring()
            }
        }
    }
    
    public func stopMonitoring() {
        isMonitoring = false
        monitoringTimer?.invalidate()
        monitoringTimer = nil
        autoStopTimer?.invalidate()
        autoStopTimer = nil
    }
    
    // MARK: - Interrogation Directe des Alertes Officielles
    
    public func checkOfficialAlerts(completion: (([AlertEvent]) -> Void)? = nil) {
        RedAlertService.shared.checkAlerts { [weak self] alerts in
            guard let self else { completion?([]); return }
            guard RedAlertService.shared.lastCheckSucceeded else {
                self.activeAlerts = []
                completion?([])
                return
            }
            let events = alerts.compactMap { alert -> AlertEvent? in
                guard let primary = alert.cities.first,
                      let city = IsraelCityDatabase.shared.resolveCity(from: primary) else {
                    // Unknown locations remain visible in the raw text feed, not on a false map pin.
                    return nil
                }
                return AlertEvent(id: alert.id, timestamp: alert.timestamp, type: alert.title,
                    affectedAreas: alert.cities, source: "Flux web oref.org.il · information complémentaire",
                    isOfficial: false, isTest: false, status: "active",
                    coordinates: [city.latitude, city.longitude], descriptionText: alert.description, cityName: primary)
            }
            self.activeAlerts = events
            events.forEach { self.handleIncomingOfficialAlert($0) }
            completion?(events)
        }
    }

    private func handleIncomingOfficialAlert(_ alert: AlertEvent) {
        guard !lastAlertIDs.contains(alert.id) else { return }
        lastAlertIDs.insert(alert.id)
        
        recentAlerts.insert(alert, at: 0)
        if recentAlerts.count > 40 {
            recentAlerts.removeLast()
        }
        HapticService.shared.notificationError()
        onNewOfficialAlertDetected?(alert)
    }
}

// MARK: - 3. Moteur de Simulation et Alertes de Test (AlertTestEngine)

/// Système de test 100% ISOLÉ des alertes réelles :
/// - Ne contacte JAMAIS le serveur officiel Pikoud HaOref
/// - Ne déclenche AUCUNE notification d'urgence réelle
/// - Génère une fausse alerte strictement étiquetée "SIMULATION"
public final class AlertTestEngine {
    public static let shared = AlertTestEngine()
    
    private init() {}
    
    /// Génère un événement d'alerte de test réaliste mais strictement marqué isTest = true
    public func generateTestAlert(specificCity: String? = nil) -> AlertEvent {
        let city: IsraelCity
        if let query = specificCity, let resolved = IsraelCityDatabase.shared.resolveCity(from: query) {
            city = resolved
        } else {
            city = IsraelCityDatabase.shared.cities.randomElement() ?? IsraelCity(id: "tel_aviv", name: "Tel Aviv", hebrewName: "תל אביב", latitude: 32.0853, longitude: 34.7818, region: "Centre")
        }
        
        let testId = "TEST_\(UUID().uuidString.prefix(8))"
        let testAlert = AlertEvent(
            id: testId,
            timestamp: Date(),
            type: "SIMULATION — Tir de missile fictif",
            affectedAreas: [city.name, "\(city.region) (Zone Test)"],
            source: "SARAH_TEST_ENGINE",
            isOfficial: false,
            isTest: true,
            status: "test",
            coordinates: [city.latitude, city.longitude],
            descriptionText: "⚠️ Ceci est un test de simulation du système d'affichage cartographique. Aucune mise à l'abri requise.",
            cityName: city.name
        )
        return testAlert
    }
}
