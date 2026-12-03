import Foundation

/// A phone location fix, independent of CoreLocation so the merge rules are testable.
struct PhoneFix: Equatable {
    var timestamp: Date
    var lat: Double
    var lon: Double
    var alt: Double
    var accuracy: Double
}

/// Which GPS locates scanner rows (Settings > GPS).
enum GPSPreference: String, CaseIterable, Codable, Sendable {
    /// The more accurate of the two at that moment (default, the spec's rule).
    case best
    /// The scanner's own GPS whenever it has a fix; the phone fills gaps.
    case scanner
    /// The phone's GPS whenever it has a usable fix; the scanner fills gaps.
    case phone

    var label: String {
        switch self {
        case .best: return "Most accurate"
        case .scanner: return "Scanner"
        case .phone: return "Phone"
        }
    }
}

/// Which GPS located a row.
enum FixSource: String, Sendable { case scanner, phone }

/// A network in the Run tab's live list.
struct LiveNetwork: Identifiable, Equatable {
    var id: String { key }
    let key: String
    var mac: String
    var name: String
    var band: RadioBand
    var rssi: Int
    var lastSeen: Date
    var isNewToYou: Bool
}

/// The pure part of a run: turns scanner rows into located WiGLE rows,
/// counts unique networks per band, and spots networks new to you.
///
/// Location rule (spec): a row keeps the scanner's own fix unless the phone has
/// a better (smaller accuracy) fix at that moment; rows without a scanner fix
/// take the phone's fix; rows with no location from either side are dropped.
/// "At that moment" = the phone fix nearest the row's timestamp, within
/// `maxFixAge`, so replayed rows still find the fix from when they were seen.
struct RunAccumulator {
    static let maxFixAge: TimeInterval = 30
    /// Phone fixes worse than this are not used to locate rows.
    static let maxUsablePhoneAccuracy: Double = 100
    /// The same network is written to the CSV at most this often.
    static let minRowInterval: TimeInterval = 5
    static let liveListLimit = 200

    var enabledBands: Set<RadioBand> = Set(RadioBand.allCases)
    var gpsPreference: GPSPreference = .best
    /// The scanner said `hello.sim`: rows keep only the scanner's (invented) fix.
    var simulated = false
    /// Every network key logged on earlier runs.
    let knownBefore: Set<String>

    private(set) var uniqueByBand: [RadioBand: Set<String>] = [:]
    private(set) var newKeys: Set<String> = []
    private(set) var sightings: [String: Sighting] = [:]
    private(set) var live: [LiveNetwork] = []
    private(set) var rowsLogged = 0
    private(set) var rowsDropped = 0
    /// Rows located by each GPS, and the source of the latest row.
    private(set) var rowsByScannerFix = 0
    private(set) var rowsByPhoneFix = 0
    private(set) var lastFixSource: FixSource?
    /// Seqs of the current scanner session already processed (de-duplication and `replay.from`).
    var seqs = SeqTracker()
    /// Highest seq processed for the current scanner session.
    var lastSeq: Int { seqs.maxSeen }
    private var lastWritten: [String: Date] = [:]

    struct Sighting: Equatable {
        var key: String
        var mac: String
        var name: String
        var band: RadioBand
        var bestRSSI: Int
        var lat: Double
        var lon: Double
        var firstSeen: Date
        var authMode: String
        var channel: Int
        var isNew: Bool
        var lastSeen: Date
        var count = 1
        /// Capped list of where it was heard (TargetEstimator.add).
        var observations: [TargetObservation] = []

        /// RSSI-weighted centroid of the observations, else the best sighting.
        var estimate: LatLon { TargetEstimator.estimate(observations) ?? LatLon(lat, lon) }
    }

    init(knownBefore: Set<String>) {
        self.knownBefore = knownBefore
    }

    var totalUnique: Int { uniqueByBand.values.reduce(0) { $0 + $1.count } }
    var newToYou: Int { newKeys.count }
    func count(_ band: RadioBand) -> Int { uniqueByBand[band]?.count ?? 0 }
    var perBand: [String: Int] {
        Dictionary(uniqueKeysWithValues: RadioBand.allCases.map { ($0.rawValue, count($0)) })
    }

    /// Resets seq tracking when the scanner session changes (it restarted).
    mutating func resetSeq() { seqs.reset() }
    /// Records a seq; returns false if this event was already processed (replay
    /// overlap). A set, not just a high-water mark, because live events can
    /// arrive while an older replay is still streaming in.
    mutating func accept(seq: Int) -> Bool {
        seqs.insert(seq)
    }

    /// Picks a run back up from the rows already in its CSV (after iOS closed
    /// the app): unique counts, sightings, new-to-you and the row throttle.
    mutating func restore(_ rows: [WigleRow]) {
        for r in rows {
            let band: RadioBand
            let key: String
            switch r.type {
            case .wifi:
                // 1.4 files have no Frequency: guess the band from the channel.
                guard let b = r.frequency > 0 ? RadioBand.wifi(freq: r.frequency) : (r.channel <= 14 ? .ghz24 : .ghz5)
                else { continue }
                band = b; key = NetworkKey.wifi(r.mac)
            case .ble:
                band = .ble; key = NetworkKey.ble(r.mac)
            }
            uniqueByBand[band, default: []].insert(key)
            let isNew = !knownBefore.contains(key)
            if isNew { newKeys.insert(key) }
            let obs = TargetObservation(lat: r.lat, lon: r.lon, rssi: r.rssi, t: r.firstSeen)
            if var s = sightings[key] {
                if r.rssi > s.bestRSSI { s.bestRSSI = r.rssi; s.lat = r.lat; s.lon = r.lon }
                if !r.ssid.isEmpty { s.name = r.ssid }
                s.lastSeen = max(s.lastSeen, r.firstSeen)
                s.firstSeen = min(s.firstSeen, r.firstSeen)
                s.count += 1
                TargetEstimator.add(obs, to: &s.observations)
                sightings[key] = s
            } else {
                sightings[key] = Sighting(key: key, mac: r.mac, name: r.ssid, band: band, bestRSSI: r.rssi,
                                          lat: r.lat, lon: r.lon, firstSeen: r.firstSeen, authMode: r.authMode,
                                          channel: r.channel, isNew: isNew, lastSeen: r.firstSeen, observations: [obs])
            }
            lastWritten[key] = max(lastWritten[key] ?? .distantPast, r.firstSeen)
            rowsLogged += 1
        }
    }

    static func resolveLocation(lat: Double?, lon: Double?, alt: Double?, acc: Double?,
                                phone: PhoneFix?) -> (lat: Double, lon: Double, alt: Double, acc: Double)? {
        resolve(lat: lat, lon: lon, alt: alt, acc: acc, phone: phone, preference: .best).map { ($0.lat, $0.lon, $0.alt, $0.acc) }
    }

    /// The location rule with the GPS preference: `.best` keeps the scanner's fix
    /// unless the phone's is more accurate; `.scanner` keeps any scanner fix;
    /// `.phone` uses any usable phone fix. Either side fills in when the other has none.
    static func resolve(lat: Double?, lon: Double?, alt: Double?, acc: Double?, phone: PhoneFix?,
                        preference: GPSPreference) -> (lat: Double, lon: Double, alt: Double, acc: Double, source: FixSource)? {
        let usablePhone = phone.flatMap { $0.accuracy >= 0 && $0.accuracy <= maxUsablePhoneAccuracy ? $0 : nil }
        if let lat, let lon, !(lat == 0 && lon == 0) {
            if let p = usablePhone {
                let phoneWins: Bool
                switch preference {
                case .best: phoneWins = acc.map { p.accuracy < $0 } ?? false
                case .scanner: phoneWins = false
                case .phone: phoneWins = true
                }
                if phoneWins { return (p.lat, p.lon, p.alt, p.accuracy, .phone) }
            }
            return (lat, lon, alt ?? 0, acc ?? 0, .scanner)
        }
        if let p = usablePhone { return (p.lat, p.lon, p.alt, p.accuracy, .phone) }
        return nil
    }

    /// Handles one Wi-Fi or BLE row. Returns the CSV row to write, or nil when
    /// the row was dropped (no location / disabled band) or throttled.
    mutating func ingest(_ event: ScannerEvent, phoneFixAt: (Date) -> PhoneFix?) -> WigleRow? {
        let ts: Int64, mac: String, name: String, auth: String, channel: Int, rssi: Int
        var freq = 0, mfgr: Int?
        let lat: Double?, lon: Double?, alt: Double?, acc: Double?
        let band: RadioBand, key: String, kind: WigleRow.Kind
        switch event {
        case .wifi(let w):
            guard let b = w.band else { rowsDropped += 1; return nil }
            ts = w.ts; mac = w.bssid; name = w.ssid; auth = w.auth
            channel = w.ch != 0 ? w.ch : WifiChannel.channel(frequency: w.freq)
            rssi = w.rssi; lat = w.lat; lon = w.lon; alt = w.alt; acc = w.acc
            freq = w.freq > 0 ? w.freq : WifiChannel.frequency(channel: channel, band: b)
            band = b; key = NetworkKey.wifi(w.bssid); kind = .wifi
        case .ble(let e):
            ts = e.ts; mac = e.mac; name = e.name; auth = WigleCSV.bleAuthMode; channel = 0
            rssi = e.rssi; lat = e.lat; lon = e.lon; alt = e.alt; acc = e.acc
            mfgr = e.mfr
            band = .ble; key = NetworkKey.ble(e.mac); kind = .ble
        default:
            return nil
        }
        guard enabledBands.contains(band) else { return nil }
        let seen = Date(timeIntervalSince1970: TimeInterval(ts) / 1000)
        // A simulated scanner's walk is invented: the phone's real fix must never place its rows.
        guard let loc = Self.resolve(lat: lat, lon: lon, alt: alt, acc: acc, phone: simulated ? nil : phoneFixAt(seen),
                                     preference: gpsPreference) else {
            rowsDropped += 1
            return nil
        }
        lastFixSource = loc.source
        if loc.source == .scanner { rowsByScannerFix += 1 } else { rowsByPhoneFix += 1 }
        let obs = TargetObservation(lat: loc.lat, lon: loc.lon, rssi: rssi, t: seen)

        uniqueByBand[band, default: []].insert(key)
        let isNew = !knownBefore.contains(key)
        if isNew { newKeys.insert(key) }

        if var s = sightings[key] {
            if rssi > s.bestRSSI { s.bestRSSI = rssi; s.lat = loc.lat; s.lon = loc.lon }
            if !name.isEmpty { s.name = name }
            s.lastSeen = max(s.lastSeen, seen)
            s.firstSeen = min(s.firstSeen, seen)
            s.count += 1
            TargetEstimator.add(obs, to: &s.observations)
            sightings[key] = s
        } else {
            sightings[key] = Sighting(key: key, mac: mac, name: name, band: band, bestRSSI: rssi,
                                      lat: loc.lat, lon: loc.lon, firstSeen: seen, authMode: auth,
                                      channel: channel, isNew: isNew, lastSeen: seen, observations: [obs])
        }

        if let i = live.firstIndex(where: { $0.key == key }) {
            var n = live.remove(at: i)
            n.rssi = rssi; n.lastSeen = seen
            if !name.isEmpty { n.name = name }
            live.insert(n, at: 0)
        } else {
            live.insert(LiveNetwork(key: key, mac: mac, name: name, band: band, rssi: rssi, lastSeen: seen,
                                    isNewToYou: isNew), at: 0)
            if live.count > Self.liveListLimit { live.removeLast(live.count - Self.liveListLimit) }
        }

        if let last = lastWritten[key], seen.timeIntervalSince(last) < Self.minRowInterval, seen >= last {
            return nil
        }
        lastWritten[key] = seen
        rowsLogged += 1
        return WigleRow(mac: mac, ssid: name, authMode: auth, firstSeen: seen, channel: channel, rssi: rssi,
                        lat: loc.lat, lon: loc.lon, alt: loc.alt, accuracy: loc.acc, type: kind,
                        frequency: freq, mfgrId: mfgr)
    }
}
