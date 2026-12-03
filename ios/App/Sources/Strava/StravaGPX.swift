import Foundation

/// One GPX trackpoint (kept independent of SwiftData so it's easy to test).
struct GPXPoint: Equatable {
    var time: Date
    var lat: Double
    var lon: Double
    var ele: Double?
}

/// GPX 1.1 for Strava's /api/v3/uploads (data_type=gpx), same output as
/// Android's GpxWriter. Strava needs a time on every trackpoint; heart rate
/// goes in the Garmin TrackPointExtension (`gpxtpx:hr`), which Strava reads.
enum GPXWriter {
    /// A heart-rate sample is used for a point when it is the latest one at or
    /// before the point's time and no more than this old.
    static let maxHeartRateAge: TimeInterval = 15

    static func write(name: String, points: [GPXPoint], heartRate: [HeartRateSample] = []) -> String {
        let hr = heartRate.sorted { $0.at < $1.at }
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        s += "<gpx version=\"1.1\" creator=\"WarWalker\" xmlns=\"http://www.topografix.com/GPX/1/1\" "
        s += "xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">\n"
        if let first = points.first { s += "  <metadata><time>\(iso(first.time))</time></metadata>\n" }
        s += "  <trk><name>\(escape(name))</name><trkseg>\n"
        var h = 0
        for p in points {
            s += String(format: "    <trkpt lat=\"%.7f\" lon=\"%.7f\">", locale: posix, p.lat, p.lon)
            if let e = p.ele { s += String(format: "<ele>%.1f</ele>", locale: posix, e) }
            s += "<time>\(iso(p.time))</time>"
            while h + 1 < hr.count, hr[h + 1].at <= p.time { h += 1 }
            if h < hr.count, hr[h].at <= p.time, p.time.timeIntervalSince(hr[h].at) <= maxHeartRateAge {
                s += "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr[h].bpm)</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>"
            }
            s += "</trkpt>\n"
        }
        s += "  </trkseg></trk>\n</gpx>\n"
        return s
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func iso(_ d: Date) -> String { isoFormatter.string(from: d) }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

enum StravaText {
    /// e.g. "412 networks, 38 new to WiGLE · WarWalker". Uses "new to me" until
    /// WiGLE's count is known (Android's StravaText.description).
    static func description(networks: Int, newToWigle: Int?, newToMe: Int?) -> String {
        let nets = "\(RunFormat.count(networks)) \(networks == 1 ? "network" : "networks")"
        let extra: String
        if let w = newToWigle { extra = ", \(RunFormat.count(w)) new to WiGLE" }
        else if let m = newToMe { extra = ", \(RunFormat.count(m)) new to me" }
        else { extra = "" }
        return "\(nets)\(extra) · WarWalker"
    }

    /// The existing activity id in Strava's "duplicate of activity 123" upload error.
    static func duplicateActivityID(_ error: String?) -> String? {
        guard let error,
              let re = try? NSRegularExpression(pattern: "duplicate of (?:activity )?(?:<a[^>]*>)?(\\d+)"),
              let m = re.firstMatch(in: error, range: NSRange(error.startIndex..., in: error)),
              let r = Range(m.range(at: 1), in: error) else { return nil }
        return String(error[r])
    }

    /// "WarWalker run, Nov 6" (Android: "WarWalker walk, Nov 6").
    static func defaultName(start: Date, sport: String) -> String {
        let word = sport == "Run" ? "run" : (sport == "Hike" ? "hike" : "walk")
        return "WarWalker \(word), " + start.formatted(.dateTime.month(.abbreviated).day())
    }

    static func externalID(start: Date) -> String {
        "warwalker-\(Int64((start.timeIntervalSince1970 * 1000).rounded()))"
    }
}
