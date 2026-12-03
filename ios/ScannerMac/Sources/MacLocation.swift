import Foundation
import CoreLocation
import IOKit.ps

/// This Mac's location (Wi-Fi based) for real-scan mode. Also what unlocks
/// BSSIDs in CoreWLAN.
final class MacLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: CLLocation?
    private(set) var status: CLAuthorizationStatus
    var onChange: (() -> Void)?

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var authorized: Bool { status == .authorizedAlways || status == .authorized }
    var denied: Bool { status == .denied || status == .restricted }

    func start() {
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    func stop() { manager.stopUpdatingLocation() }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        if authorized { manager.startUpdatingLocation() }
        onChange?()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        latest = locations.last
        onChange?()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Battery percent and charging state of this Mac (nil on a desktop Mac).
enum MacBattery {
    static func read() -> (percent: Int?, charging: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any] else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int, max = d[kIOPSMaxCapacityKey] as? Int
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            if let cur, let max, max > 0 { return (cur * 100 / max, charging) }
        }
        return (nil, false)
    }
}
