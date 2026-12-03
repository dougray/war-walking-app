import Foundation

public enum DistanceUnit: String, CaseIterable, Codable, Sendable {
    case km, mi

    public var metersPerUnit: Double { self == .km ? 1000 : 1609.344 }
    public var label: String { rawValue }
}

/// Number formatting shared by the phone, the watch and the e-ink preview.
public enum RunFormat {
    public static func distance(_ meters: Double, unit: DistanceUnit, decimals: Int = 2) -> String {
        String(format: "%.\(decimals)f %@", meters / unit.metersPerUnit, unit.label)
    }

    public static func distanceValue(_ meters: Double, unit: DistanceUnit) -> String {
        String(format: "%.2f", meters / unit.metersPerUnit)
    }

    /// h:mm:ss or m:ss
    public static func duration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Pace from seconds-per-km into "m:ss /km" or "/mi". Nil pace shows "--:--".
    public static func pace(_ secPerKm: Int?, unit: DistanceUnit, suffix: Bool = true) -> String {
        guard let p = secPerKm, p > 0, p < 3600 else { return suffix ? "--:-- /\(unit.label)" : "--:--" }
        let perUnit = Int((Double(p) * unit.metersPerUnit / 1000).rounded())
        let text = String(format: "%d:%02d", perUnit / 60, perUnit % 60)
        return suffix ? "\(text) /\(unit.label)" : text
    }

    /// Seconds per km from distance and moving time, nil until 50 m are covered.
    public static func paceSecondsPerKm(distance: Double, movingSeconds: Int) -> Int? {
        guard distance >= 50, movingSeconds > 0 else { return nil }
        return Int((Double(movingSeconds) / distance * 1000).rounded())
    }

    public static func cardinal(_ degrees: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let d = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((d + 22.5) / 45) % 8]
    }

    public static func count(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }
}
