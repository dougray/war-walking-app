import Foundation
import SwiftData

/// Where `stepsCounted` came from. Mirrors Android's STEP_SOURCE_* values so a
/// future export/import between platforms means the same thing.
enum StepSource: String, Codable {
    /// Read from Apple Health for the run window, user-entered samples excluded (verified).
    case healthKit = "HEALTHKIT"
    /// Health data was not available or had no steps for the run (unverified, no points).
    case none = "NONE"
}

/// A finished run, stored only on this phone. The iOS twin of Android's
/// WalkSessionEntity, plus the per-band and run metrics the scanner adds.
@Model
final class RunRecord {
    @Attribute(.unique) var id: UUID
    /// Session name sent to the scanner, e.g. 2026-11-06T08-15-02.
    var sessionName: String
    var title: String?
    var startTime: Date
    var endTime: Date
    var createdAt: Date

    // Steps and points (Android rules: points = verified steps x networks).
    var stepsCounted: Int
    var stepSourceRaw: String
    /// The phone's own pedometer reading, display only, never used for points.
    var sensorSteps: Int?
    /// Apple Health was locked when the run was saved (stopped from the watch
    /// with the phone locked): the steps are read again on the next unlock.
    var stepsPending: Bool = false

    // Networks
    /// Unique networks (all bands) with a location this run. Android's apDiscovered.
    var apDiscovered: Int
    var wifi24: Int
    var wifi5: Int
    var wifi6: Int
    var ble: Int
    var newToYou: Int
    var rowsLogged: Int
    var rowsDropped: Int

    // Movement
    var distanceMeters: Double
    var movingSeconds: Int
    var elevationGain: Double
    /// Share of the run on streets new to you, filled by the coverage pass (nil until then).
    var freshFraction: Double?
    /// "lat,lon;lat,lon;..." downsampled route sketch, same encoding as Android.
    var routePoints: String?

    // Upload state
    /// File name of the WigleWifi CSV in the app's runs folder. Kept after upload so it can be shared.
    var csvFileName: String?
    /// Non-nil once WiGLE accepted the upload.
    var wigleTransId: String?
    var syncError: String?
    var uploadedAt: Date?
    /// Filled by WigleFollowUp once WiGLE has processed the upload: networks
    /// (Wi-Fi + Bluetooth, with GPS) this run added to WiGLE. Nil until then.
    var newToWigle: Int?
    /// WiGLE's processing state for the upload ("D" done, etc.) and percent done.
    var wigleStatus: String?
    var wiglePercentDone: Int?
    /// Plain-text diary of the run (RunLog), in the runs folder.
    var logFileName: String?

    // Scanner
    var scannerName: String?
    var scannerModel: String?
    /// The rows were invented by the Mac stand-in's Simulate walk. Never uploaded.
    var simulated: Bool

    /// Strava / Apple Health workout ids, set by the integrations pass.
    var healthWorkoutId: String?
    var stravaActivityId: String?

    @Relationship(deleteRule: .cascade, inverse: \TrackPoint.run) var track: [TrackPoint] = []
    @Relationship(deleteRule: .cascade, inverse: \NetworkSighting.run) var sightings: [NetworkSighting] = []
    @Relationship(deleteRule: .cascade, inverse: \RunMark.run) var marks: [RunMark] = []

    init(id: UUID = UUID(), sessionName: String, title: String? = nil, startTime: Date, endTime: Date,
         stepsCounted: Int = 0, stepSource: StepSource = .none, sensorSteps: Int? = nil,
         apDiscovered: Int = 0, wifi24: Int = 0, wifi5: Int = 0, wifi6: Int = 0, ble: Int = 0,
         newToYou: Int = 0, rowsLogged: Int = 0, rowsDropped: Int = 0,
         distanceMeters: Double = 0, movingSeconds: Int = 0, elevationGain: Double = 0,
         routePoints: String? = nil, csvFileName: String? = nil, scannerName: String? = nil,
         scannerModel: String? = nil, simulated: Bool = false) {
        self.id = id
        self.sessionName = sessionName
        self.title = title
        self.startTime = startTime
        self.endTime = endTime
        self.createdAt = Date()
        self.stepsCounted = stepsCounted
        self.stepSourceRaw = stepSource.rawValue
        self.sensorSteps = sensorSteps
        self.apDiscovered = apDiscovered
        self.wifi24 = wifi24
        self.wifi5 = wifi5
        self.wifi6 = wifi6
        self.ble = ble
        self.newToYou = newToYou
        self.rowsLogged = rowsLogged
        self.rowsDropped = rowsDropped
        self.distanceMeters = distanceMeters
        self.movingSeconds = movingSeconds
        self.elevationGain = elevationGain
        self.routePoints = routePoints
        self.csvFileName = csvFileName
        self.scannerName = scannerName
        self.scannerModel = scannerModel
        self.simulated = simulated
    }

    var stepSource: StepSource { StepSource(rawValue: stepSourceRaw) ?? .none }

    var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        return startTime.formatted(.dateTime.weekday(.wide).hour().minute()) + " run"
    }

    var duration: TimeInterval { endTime.timeIntervalSince(startTime) }
    var isUploaded: Bool { wigleTransId != nil }
}

/// One phone GPS fix recorded during a run (full resolution, for maps, GPX and Health routes).
@Model
final class TrackPoint {
    var timestamp: Date
    var lat: Double
    var lon: Double
    var alt: Double
    var horizontalAccuracy: Double
    /// m/s, negative when unknown
    var speed: Double
    var run: RunRecord?

    init(timestamp: Date, lat: Double, lon: Double, alt: Double, horizontalAccuracy: Double, speed: Double) {
        self.timestamp = timestamp; self.lat = lat; self.lon = lon; self.alt = alt
        self.horizontalAccuracy = horizontalAccuracy; self.speed = speed
    }
}

/// Per-run summary of one network: the strongest sighting, plus a capped list
/// of where it was heard (for the estimated position and the Targets map).
/// The full row stream lives in the CSV.
@Model
final class NetworkSighting {
    var key: String
    var mac: String
    var name: String
    var bandRaw: String
    var bestRSSI: Int
    var lat: Double
    var lon: Double
    var firstSeen: Date
    var authMode: String
    var channel: Int
    var isNewToYou: Bool
    /// RSSI-weighted estimate of where the network is (nil on runs before estimates existed).
    var estLat: Double?
    var estLon: Double?
    var lastSeen: Date?
    var sightingCount: Int = 1
    /// JSON [TargetObservation], at most TargetEstimator.maxObservations.
    var observationsData: Data?
    var run: RunRecord?

    init(key: String, mac: String, name: String, band: RadioBand, bestRSSI: Int, lat: Double, lon: Double,
         firstSeen: Date, authMode: String, channel: Int, isNewToYou: Bool) {
        self.key = key; self.mac = mac; self.name = name; self.bandRaw = band.rawValue; self.bestRSSI = bestRSSI
        self.lat = lat; self.lon = lon; self.firstSeen = firstSeen; self.authMode = authMode; self.channel = channel
        self.isNewToYou = isNewToYou
    }

    var band: RadioBand { RadioBand(rawValue: bandRaw) ?? .ghz24 }
    var observations: [TargetObservation] { TargetEstimator.decode(observationsData) }
    /// Where to draw it: the estimate, else the strongest sighting.
    var position: LatLon { estLat.flatMap { la in estLon.map { LatLon(la, $0) } } ?? LatLon(lat, lon) }
}

/// A MARK pressed on the scanner's button.
@Model
final class RunMark {
    var timestamp: Date
    var lat: Double?
    var lon: Double?
    var run: RunRecord?

    init(timestamp: Date, lat: Double?, lon: Double?) {
        self.timestamp = timestamp; self.lat = lat; self.lon = lon
    }
}

/// Every network this phone has ever logged with a location, for "new to you".
@Model
final class KnownNetwork {
    /// "WIFI|aa:bb:cc:dd:ee:ff" or "BLE|11:22:...".
    @Attribute(.unique) var key: String
    var firstSeen: Date

    init(key: String, firstSeen: Date) {
        self.key = key; self.firstSeen = firstSeen
    }
}

enum NetworkKey {
    static func wifi(_ bssid: String) -> String { "WIFI|" + bssid.lowercased() }
    static func ble(_ mac: String) -> String { "BLE|" + mac.lowercased() }
}

enum WarWalkerSchema {
    static let models: [any PersistentModel.Type] = [
        RunRecord.self, TrackPoint.self, NetworkSighting.self, RunMark.self, KnownNetwork.self,
    ]

    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(models)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: [config])
    }
}
