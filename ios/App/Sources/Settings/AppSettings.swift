import Foundation
import Observation

/// Non-secret preferences, in UserDefaults. Secrets live in `KeychainStore`.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        unit = DistanceUnit(rawValue: defaults.string(forKey: Keys.unit) ?? "") ?? Self.localeDefaultUnit
        autoUpload = defaults.object(forKey: Keys.autoUpload) as? Bool ?? true
        if let data = defaults.data(forKey: Keys.eink), let e = try? JSONDecoder().decode(EinkSettings.self, from: data) {
            eink = e
        } else {
            eink = .default
        }
        pairedScannerID = defaults.string(forKey: Keys.scannerID).flatMap(UUID.init(uuidString:))
        pairedScannerName = defaults.string(forKey: Keys.scannerName)
        coordinateFormat = CoordinateFormat(rawValue: defaults.string(forKey: Keys.coordinateFormat) ?? "") ?? .dmm
        gpsPreference = GPSPreference(rawValue: defaults.string(forKey: Keys.gpsPreference) ?? "") ?? .best
        wifiOnlyUpload = defaults.object(forKey: Keys.wifiOnlyUpload) as? Bool ?? false
        keepScreenOn = defaults.object(forKey: Keys.keepScreenOn) as? Bool ?? false
        mapShowsNetworks = defaults.object(forKey: Keys.mapNetworks) as? Bool ?? true
        mapShowsCoverage = defaults.object(forKey: Keys.mapCoverage) as? Bool ?? false
        mapShowsStreets = defaults.object(forKey: Keys.mapStreets) as? Bool ?? true
        shareHidesEnds = defaults.object(forKey: Keys.shareHidesEnds) as? Bool ?? true
        onboardingSeen = defaults.bool(forKey: Keys.onboardingSeen)
        weeklyGoal = defaults.integer(forKey: Keys.weeklyGoal)
        recapReminder = defaults.bool(forKey: Keys.recapReminder)
    }

    private enum Keys {
        static let unit = "unit"
        static let autoUpload = "autoUpload"
        static let eink = "einkSettings"
        static let scannerID = "pairedScannerID"
        static let scannerName = "pairedScannerName"
        static let coordinateFormat = "coordinateFormat"
        static let gpsPreference = "gpsPreference"
        static let wifiOnlyUpload = "wifiOnlyUpload"
        static let keepScreenOn = "keepScreenOn"
        static let mapNetworks = "map.networks"
        static let mapCoverage = "map.coverage"
        static let mapStreets = "map.streets"
        static let shareHidesEnds = "share.hidesEnds"
        static let onboardingSeen = "onboarding.v1"
        static let weeklyGoal = "weekly.goal"
        static let recapReminder = "weekly.reminder"
    }

    /// Coordinates on the Run screen and target cards (DMM like the e-ink, or decimal).
    var coordinateFormat: CoordinateFormat { didSet { defaults.set(coordinateFormat.rawValue, forKey: Keys.coordinateFormat) } }
    /// Which GPS locates scanner rows.
    var gpsPreference: GPSPreference { didSet { defaults.set(gpsPreference.rawValue, forKey: Keys.gpsPreference) } }
    /// Only upload to WiGLE on Wi-Fi (or wired); on cellular runs wait in the queue.
    var wifiOnlyUpload: Bool { didSet { defaults.set(wifiOnlyUpload, forKey: Keys.wifiOnlyUpload) } }
    /// Keep the screen awake during a run (for a phone on a mount, not in a vest).
    var keepScreenOn: Bool { didSet { defaults.set(keepScreenOn, forKey: Keys.keepScreenOn) } }
    // Map layer switches (shared by every map).
    var mapShowsNetworks: Bool { didSet { defaults.set(mapShowsNetworks, forKey: Keys.mapNetworks) } }
    var mapShowsCoverage: Bool { didSet { defaults.set(mapShowsCoverage, forKey: Keys.mapCoverage) } }
    var mapShowsStreets: Bool { didSet { defaults.set(mapShowsStreets, forKey: Keys.mapStreets) } }
    /// Share cards cut the first and last 150 m off the route so they never show where you start or finish.
    var shareHidesEnds: Bool { didSet { defaults.set(shareHidesEnds, forKey: Keys.shareHidesEnds) } }
    static let shareTrimMeters = 150.0
    /// Networks to find this week; 0 = no goal.
    var weeklyGoal: Int { didSet { defaults.set(weeklyGoal, forKey: Keys.weeklyGoal) } }
    /// Notify with the week's totals on the last evening of the week. Off until asked for.
    var recapReminder: Bool { didSet { defaults.set(recapReminder, forKey: Keys.recapReminder) } }
    /// The first-launch intro has been shown (or skipped).
    var onboardingSeen: Bool { didSet { defaults.set(onboardingSeen, forKey: Keys.onboardingSeen) } }

    static var localeDefaultUnit: DistanceUnit {
        Locale.current.measurementSystem == .metric ? .km : .mi
    }

    var unit: DistanceUnit { didSet { defaults.set(unit.rawValue, forKey: Keys.unit) } }

    /// Upload to WiGLE right after a run when keys are saved.
    var autoUpload: Bool { didSet { defaults.set(autoUpload, forKey: Keys.autoUpload) } }

    var eink: EinkSettings {
        didSet { defaults.set(try? JSONEncoder().encode(eink), forKey: Keys.eink) }
    }

    var pairedScannerID: UUID? {
        didSet { defaults.set(pairedScannerID?.uuidString, forKey: Keys.scannerID) }
    }

    var pairedScannerName: String? {
        didSet { defaults.set(pairedScannerName, forKey: Keys.scannerName) }
    }

    /// What the phone sends in the `settings` command (e-ink options + units).
    var settingsCommand: ScannerCommand {
        var e = eink
        e.units = unit.rawValue
        return .settings(e)
    }

    var enabledBands: Set<RadioBand> { Set(RadioBand.allCases.filter { eink.bandEnabled($0) }) }
}
