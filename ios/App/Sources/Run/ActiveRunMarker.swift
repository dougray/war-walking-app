import CoreLocation
import Foundation

/// Locked-phone robustness: remembers that a run is going (session + start)
/// and appends every phone fix to a small sidecar file, so if iOS closes the
/// app mid-run (memory pressure, a crash) the next launch - including a
/// background relaunch for Bluetooth or a significant location change - picks
/// the run back up with its track. Idea from Pocket Nomad's DriveMode resume.
enum ActiveRunMarker {
    private static let key = "activeRun"

    struct Marker: Codable, Equatable {
        var session: String
        var startedAt: Date
        /// The run uses a simulated scanner (it stays Simulated if iOS closes the app mid-run).
        var simulated: Bool?
    }

    static func save(session: String, startedAt: Date, simulated: Bool = false, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(Marker(session: session, startedAt: startedAt, simulated: simulated ? true : nil)),
                     forKey: key)
    }

    static func load(defaults: UserDefaults = .standard) -> Marker? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Marker.self, from: $0) }
    }

    /// Clears the marker (only if it is still `session`'s) and deletes the sidecar.
    static func clear(session: String? = nil, defaults: UserDefaults = .standard) {
        let m = load(defaults: defaults)
        if let session, m?.session != session { return }
        defaults.removeObject(forKey: key)
        if let s = m?.session {
            try? FileManager.default.removeItem(at: fixURL(session: s))
            try? FileManager.default.removeItem(at: seqURL(session: s))
        }
    }

    static func fixURL(session: String) -> URL { RunFiles.url(for: "WarWalker_\(session).track") }
    /// Scanner seqs already processed (SeqTracker sidecar format), so a resumed
    /// run asks the scanner only for what it is missing.
    static func seqURL(session: String) -> URL { RunFiles.url(for: "WarWalker_\(session).seqs") }

    static func openFixLog(session: String, truncate: Bool) -> FileHandle? {
        openLog(fixURL(session: session), truncate: truncate)
    }

    static func openSeqLog(session: String, truncate: Bool) -> FileHandle? {
        openLog(seqURL(session: session), truncate: truncate)
    }

    static func loadSeqs(session: String) -> (tracker: SeqTracker, scannerSession: String?) {
        guard let t = try? String(contentsOf: seqURL(session: session), encoding: .utf8) else { return (SeqTracker(), nil) }
        return SeqTracker.load(t)
    }

    static func write(_ text: String, to handle: FileHandle?) {
        handle?.write(Data(text.utf8))
    }

    private static func openLog(_ u: URL, truncate: Bool) -> FileHandle? {
        if truncate || !FileManager.default.fileExists(atPath: u.path) {
            FileManager.default.createFile(atPath: u.path, contents: nil,
                                           attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        let h = try? FileHandle(forWritingTo: u)
        h?.seekToEndOfFile()
        return h
    }

    /// One line per fix: "epoch,lat,lon,alt,acc".
    static func line(_ f: PhoneFix) -> String {
        String(format: "%.3f,%.7f,%.7f,%.1f,%.1f\n", f.timestamp.timeIntervalSince1970, f.lat, f.lon, f.alt, f.accuracy)
    }

    static func parse(_ text: String) -> [PhoneFix] {
        text.split(separator: "\n").compactMap { l in
            let p = l.split(separator: ",").compactMap { Double($0) }
            guard p.count == 5 else { return nil }
            return PhoneFix(timestamp: Date(timeIntervalSince1970: p[0]), lat: p[1], lon: p[2], alt: p[3], accuracy: p[4])
        }
    }

    static func append(_ f: PhoneFix, to handle: FileHandle?) {
        handle?.write(Data(line(f).utf8))
    }

    static func loadFixes(session: String) -> [PhoneFix] {
        guard let t = try? String(contentsOf: fixURL(session: session), encoding: .utf8) else { return [] }
        return parse(t)
    }
}

extension CLAuthorizationStatus {
    var logText: String {
        switch self {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While Using"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }
}
