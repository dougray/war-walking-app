import Foundation
import CoreLocation
import Observation

/// The phone's own GPS. Records the route of every run (even with the screen
/// locked: `location` background mode + allowsBackgroundLocationUpdates while
/// a run is going) and supplies fixes for scanner rows that have none.
@Observable
final class LocationTracker: NSObject, CLLocationManagerDelegate {
    static let shared = LocationTracker()

    private let manager = CLLocationManager()
    private(set) var authorization: CLAuthorizationStatus
    private(set) var latest: CLLocation?
    private(set) var isTracking = false
    /// Compass heading (degrees true) while the Run screen or a run uses it.
    private(set) var heading: Double?
    @ObservationIgnored private var previewers = 0
    /// Called on the main queue for every new fix while tracking.
    @ObservationIgnored var onFix: ((CLLocation) -> Void)?
    /// The demo scanner is on: positions come from its simulated walk, and the
    /// real GPS is ignored (so the map moves indoors and nothing mixes the two).
    private(set) var usesSimulatedFixes = false

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    var canTrack: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    func requestPermission() {
        if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// Asks to upgrade to Always (iOS shows this once; after that only Settings can change it).
    /// Always lets iOS relaunch WarWalker mid-run if it closed the app.
    func requestAlways() {
        if authorization == .notDetermined || authorization == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
    }

    /// Live position for the Run screen's map while no run is going (foreground only).
    func beginPreview() {
        previewers += 1
        guard previewers == 1, canTrack, !isTracking else { return }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func endPreview() {
        previewers = max(0, previewers - 1)
        guard previewers == 0, !isTracking else { return }
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Screenshots only (-WWDemoRun): shows a made-up phone fix.
    func setDemoFix(_ loc: CLLocation, heading: Double?) {
        latest = loc
        self.heading = heading
    }

    /// Demo scanner on/off. Turning it off forgets the made-up position.
    func useSimulatedFixes(_ on: Bool) {
        guard on != usesSimulatedFixes else { return }
        usesSimulatedFixes = on
        latest = nil
        heading = nil
    }

    /// A fix from the demo scanner's walk (only while `usesSimulatedFixes`).
    func feedSimulated(_ loc: CLLocation, heading: Double?) {
        guard usesSimulatedFixes else { return }
        latest = loc
        self.heading = heading
        if isTracking { onFix?(loc) }
    }

    func start() {
        requestPermission()
        isTracking = true
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") != nil {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        // With Always, iOS relaunches the app on a significant move if it closed it mid-run.
        if authorization == .authorizedAlways { manager.startMonitoringSignificantLocationChanges() }
    }

    func stop() {
        isTracking = false
        manager.stopMonitoringSignificantLocationChanges()
        manager.allowsBackgroundLocationUpdates = false
        if previewers == 0 {
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard !usesSimulatedFixes, newHeading.headingAccuracy >= 0 else { return }
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        // Only notice turns of 5 degrees or more, so views don't redraw on every jitter.
        if let old = heading, abs(((h - old + 540).truncatingRemainder(dividingBy: 360)) - 180) < 5 { return }
        heading = h
    }

    /// One-shot fix for the Routes / preview screens.
    func refreshOnce() {
        guard canTrack else { requestPermission(); return }
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !usesSimulatedFixes else { return }
        for loc in locations where loc.horizontalAccuracy >= 0 {
            latest = loc
            if isTracking { onFix?(loc) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Transient (no fix yet); CoreLocation keeps trying.
    }
}

extension CLLocation {
    var phoneFix: PhoneFix {
        PhoneFix(timestamp: timestamp, lat: coordinate.latitude, lon: coordinate.longitude,
                 alt: altitude, accuracy: horizontalAccuracy)
    }
}
