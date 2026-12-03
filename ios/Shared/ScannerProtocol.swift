// WarWalker scanner <-> phone Bluetooth protocol, version 1.
// See docs/protocol/ble-v1.md.
//
// Shared by the iPhone app (central), the Mac stand-in scanner (peripheral)
// and, later, the watch app. Foundation only, so it compiles everywhere.

import Foundation

public enum ScannerUUID {
    public static let suffix = "-5c4e-4d2b-9a8f-3b2a1c0d9e01"
    public static let service = "7a1e0001" + suffix
    /// Notify: scanner -> phone events.
    public static let events = "7a1e0002" + suffix
    /// Write / write-without-response: phone -> scanner commands.
    public static let commands = "7a1e0003" + suffix
    /// Read: the `hello` object.
    public static let info = "7a1e0004" + suffix
    /// Advertised local name prefix ("WarWalker-XXXX").
    public static let localNamePrefix = "WarWalker-"
}

public enum ScannerProtocol {
    public static let version = 1
}

// MARK: - Bands

/// The four radio bands the scanner reports, keyed by the spec's strings.
public enum RadioBand: String, CaseIterable, Codable, Hashable, Sendable {
    case ghz24 = "2.4"
    case ghz5 = "5"
    case ghz6 = "6"
    case ble = "ble"

    public var label: String {
        switch self {
        case .ghz24: return "2.4 GHz"
        case .ghz5: return "5 GHz"
        case .ghz6: return "6 GHz"
        case .ble: return "BLE"
        }
    }

    /// Wi-Fi band for a centre frequency in MHz. Nil for anything unknown.
    public static func wifi(freq: Int) -> RadioBand? {
        switch freq {
        case 2400...2500: return .ghz24
        case 4900...5899: return .ghz5
        case 5925...7125: return .ghz6
        default: return nil
        }
    }
}

// MARK: - Shared value types

/// A GPS fix as carried in `status.gps`.
public struct GPSFix: Codable, Equatable, Sendable {
    /// 0/1 = no fix, 2 = 2D, 3 = 3D (gpsd mode).
    public var fix: Int
    public var sats: Int
    public var lat: Double?
    public var lon: Double?
    public var alt: Double?
    public var acc: Double?
    public var hdop: Double?
    /// m/s
    public var speed: Double?
    /// degrees true
    public var course: Double?

    public init(fix: Int, sats: Int, lat: Double? = nil, lon: Double? = nil, alt: Double? = nil,
                acc: Double? = nil, hdop: Double? = nil, speed: Double? = nil, course: Double? = nil) {
        self.fix = fix; self.sats = sats; self.lat = lat; self.lon = lon; self.alt = alt
        self.acc = acc; self.hdop = hdop; self.speed = speed; self.course = course
    }

    public var hasFix: Bool { fix >= 2 && lat != nil && lon != nil }

    private enum K: String, CodingKey { case fix, sats, lat, lon, alt, acc, hdop, speed, course }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        fix = try c.decodeIfPresent(Int.self, forKey: .fix) ?? 0
        sats = try c.decodeIfPresent(Int.self, forKey: .sats) ?? 0
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        alt = try c.decodeIfPresent(Double.self, forKey: .alt)
        acc = try c.decodeIfPresent(Double.self, forKey: .acc)
        hdop = try c.decodeIfPresent(Double.self, forKey: .hdop)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        course = try c.decodeIfPresent(Double.self, forKey: .course)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(fix, forKey: .fix); try c.encode(sats, forKey: .sats)
        try c.encode(lat, forKey: .lat); try c.encode(lon, forKey: .lon)
        try c.encode(alt, forKey: .alt); try c.encode(acc, forKey: .acc)
        try c.encode(hdop, forKey: .hdop); try c.encode(speed, forKey: .speed)
        try c.encode(course, forKey: .course)
    }
}

// MARK: - Events (scanner -> phone)

public struct HelloEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var proto: Int
    public var fw: String
    public var model: String
    public var bands: [String]
    public var gps: Bool
    public var compass: Bool
    public var session: String?
    /// Extension (not in the v1 table, optional, ignored by other receivers):
    /// true when the rows are invented (Mac stand-in "Simulate walk"). The
    /// phone never uploads a simulated run to WiGLE.
    public var sim: Bool?

    public init(seq: Int = 0, proto: Int = ScannerProtocol.version, fw: String, model: String, bands: [String],
                gps: Bool, compass: Bool, session: String?, sim: Bool? = nil) {
        self.seq = seq; self.proto = proto; self.fw = fw; self.model = model; self.bands = bands
        self.gps = gps; self.compass = compass; self.session = session; self.sim = sim
    }

    private enum K: String, CodingKey { case t, seq, proto, fw, model, bands, gps, compass, session, sim }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        proto = try c.decodeIfPresent(Int.self, forKey: .proto) ?? 1
        fw = try c.decodeIfPresent(String.self, forKey: .fw) ?? "?"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "?"
        bands = try c.decodeIfPresent([String].self, forKey: .bands) ?? []
        gps = try c.decodeIfPresent(Bool.self, forKey: .gps) ?? false
        compass = try c.decodeIfPresent(Bool.self, forKey: .compass) ?? false
        session = try c.decodeIfPresent(String.self, forKey: .session)
        sim = try c.decodeIfPresent(Bool.self, forKey: .sim)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("hello", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(proto, forKey: .proto)
        try c.encode(fw, forKey: .fw); try c.encode(model, forKey: .model)
        try c.encode(bands, forKey: .bands); try c.encode(gps, forKey: .gps)
        try c.encode(compass, forKey: .compass); try c.encode(session, forKey: .session)
        try c.encodeIfPresent(sim, forKey: .sim)
    }
}

public struct WifiEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var ts: Int64
    public var bssid: String
    public var ssid: String
    public var auth: String
    public var freq: Int
    public var ch: Int
    public var rssi: Int
    public var lat: Double?
    public var lon: Double?
    public var alt: Double?
    public var acc: Double?

    public init(seq: Int, ts: Int64, bssid: String, ssid: String, auth: String, freq: Int, ch: Int, rssi: Int,
                lat: Double?, lon: Double?, alt: Double?, acc: Double?) {
        self.seq = seq; self.ts = ts; self.bssid = bssid; self.ssid = ssid; self.auth = auth
        self.freq = freq; self.ch = ch; self.rssi = rssi; self.lat = lat; self.lon = lon; self.alt = alt; self.acc = acc
    }

    public var band: RadioBand? { RadioBand.wifi(freq: freq) }

    private enum K: String, CodingKey { case t, seq, ts, bssid, ssid, auth, freq, ch, rssi, lat, lon, alt, acc }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decode(Int.self, forKey: .seq)
        ts = try c.decode(Int64.self, forKey: .ts)
        bssid = try c.decode(String.self, forKey: .bssid)
        ssid = try c.decodeIfPresent(String.self, forKey: .ssid) ?? ""
        auth = try c.decodeIfPresent(String.self, forKey: .auth) ?? ""
        freq = try c.decodeIfPresent(Int.self, forKey: .freq) ?? 0
        ch = try c.decodeIfPresent(Int.self, forKey: .ch) ?? 0
        rssi = try c.decodeIfPresent(Int.self, forKey: .rssi) ?? 0
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        alt = try c.decodeIfPresent(Double.self, forKey: .alt)
        acc = try c.decodeIfPresent(Double.self, forKey: .acc)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("wifi", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(ts, forKey: .ts)
        try c.encode(bssid, forKey: .bssid); try c.encode(ssid, forKey: .ssid)
        try c.encode(auth, forKey: .auth); try c.encode(freq, forKey: .freq)
        try c.encode(ch, forKey: .ch); try c.encode(rssi, forKey: .rssi)
        try c.encode(lat, forKey: .lat); try c.encode(lon, forKey: .lon)
        try c.encode(alt, forKey: .alt); try c.encode(acc, forKey: .acc)
    }
}

public struct BleEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var ts: Int64
    public var mac: String
    public var name: String
    public var rssi: Int
    /// Bluetooth SIG company identifier, if the advert carried manufacturer data.
    public var mfr: Int?
    public var lat: Double?
    public var lon: Double?
    public var alt: Double?
    public var acc: Double?

    public init(seq: Int, ts: Int64, mac: String, name: String, rssi: Int, mfr: Int?,
                lat: Double?, lon: Double?, alt: Double?, acc: Double?) {
        self.seq = seq; self.ts = ts; self.mac = mac; self.name = name; self.rssi = rssi; self.mfr = mfr
        self.lat = lat; self.lon = lon; self.alt = alt; self.acc = acc
    }

    private enum K: String, CodingKey { case t, seq, ts, mac, name, rssi, mfr, lat, lon, alt, acc }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decode(Int.self, forKey: .seq)
        ts = try c.decode(Int64.self, forKey: .ts)
        mac = try c.decode(String.self, forKey: .mac)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        rssi = try c.decodeIfPresent(Int.self, forKey: .rssi) ?? 0
        mfr = try c.decodeIfPresent(Int.self, forKey: .mfr)
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        alt = try c.decodeIfPresent(Double.self, forKey: .alt)
        acc = try c.decodeIfPresent(Double.self, forKey: .acc)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("ble", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(ts, forKey: .ts)
        try c.encode(mac, forKey: .mac); try c.encode(name, forKey: .name)
        try c.encode(rssi, forKey: .rssi); try c.encode(mfr, forKey: .mfr)
        try c.encode(lat, forKey: .lat); try c.encode(lon, forKey: .lon)
        try c.encode(alt, forKey: .alt); try c.encode(acc, forKey: .acc)
    }
}

public struct StatusEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var ts: Int64
    /// Battery percent 0-100, nil when unknown.
    public var bat: Int?
    public var charging: Bool
    public var gps: GPSFix
    public var heading: Double?
    /// Unique networks this session per band, keyed "2.4" / "5" / "6" / "ble".
    public var radios: [String: Int]
    /// Wi-Fi 6E adapter present.
    public var adapter: Bool
    public var rows: Int
    public var session: String?
    public var page: String?

    public init(seq: Int, ts: Int64, bat: Int?, charging: Bool, gps: GPSFix, heading: Double?,
                radios: [String: Int], adapter: Bool, rows: Int, session: String?, page: String?) {
        self.seq = seq; self.ts = ts; self.bat = bat; self.charging = charging; self.gps = gps
        self.heading = heading; self.radios = radios; self.adapter = adapter; self.rows = rows
        self.session = session; self.page = page
    }

    public func count(_ band: RadioBand) -> Int { radios[band.rawValue] ?? 0 }

    private enum K: String, CodingKey { case t, seq, ts, bat, charging, gps, heading, radios, adapter, rows, session, page }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decode(Int.self, forKey: .seq)
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
        bat = try c.decodeIfPresent(Int.self, forKey: .bat)
        charging = try c.decodeIfPresent(Bool.self, forKey: .charging) ?? false
        gps = try c.decodeIfPresent(GPSFix.self, forKey: .gps) ?? GPSFix(fix: 0, sats: 0)
        heading = try c.decodeIfPresent(Double.self, forKey: .heading)
        radios = try c.decodeIfPresent([String: Int].self, forKey: .radios) ?? [:]
        adapter = try c.decodeIfPresent(Bool.self, forKey: .adapter) ?? false
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 0
        session = try c.decodeIfPresent(String.self, forKey: .session)
        page = try c.decodeIfPresent(String.self, forKey: .page)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("status", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(ts, forKey: .ts)
        try c.encode(bat, forKey: .bat); try c.encode(charging, forKey: .charging)
        try c.encode(gps, forKey: .gps); try c.encode(heading, forKey: .heading)
        try c.encode(radios, forKey: .radios); try c.encode(adapter, forKey: .adapter)
        try c.encode(rows, forKey: .rows); try c.encode(session, forKey: .session)
        try c.encode(page, forKey: .page)
    }
}

public struct MarkEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var ts: Int64
    public var lat: Double?
    public var lon: Double?

    public init(seq: Int, ts: Int64, lat: Double?, lon: Double?) {
        self.seq = seq; self.ts = ts; self.lat = lat; self.lon = lon
    }
    private enum K: String, CodingKey { case t, seq, ts, lat, lon }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decode(Int.self, forKey: .seq)
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("mark", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(ts, forKey: .ts)
        try c.encode(lat, forKey: .lat); try c.encode(lon, forKey: .lon)
    }
}

public struct EndedEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var session: String
    public var rows: Int
    public var file: String?

    public init(seq: Int, session: String, rows: Int, file: String?) {
        self.seq = seq; self.session = session; self.rows = rows; self.file = file
    }
    private enum K: String, CodingKey { case t, seq, session, rows, file }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        seq = try c.decode(Int.self, forKey: .seq)
        session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 0
        file = try c.decodeIfPresent(String.self, forKey: .file)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("ended", forKey: .t)
        try c.encode(seq, forKey: .seq); try c.encode(session, forKey: .session)
        try c.encode(rows, forKey: .rows); try c.encode(file, forKey: .file)
    }
}

public enum ScannerEvent: Equatable, Sendable {
    case hello(HelloEvent)
    case wifi(WifiEvent)
    case ble(BleEvent)
    case status(StatusEvent)
    case mark(MarkEvent)
    case ended(EndedEvent)
    /// A newer scanner's event type we do not know. Kept so seq tracking still works.
    case unknown(type: String, seq: Int?)

    public var seq: Int? {
        switch self {
        case .hello(let e): return e.seq
        case .wifi(let e): return e.seq
        case .ble(let e): return e.seq
        case .status(let e): return e.seq
        case .mark(let e): return e.seq
        case .ended(let e): return e.seq
        case .unknown(_, let s): return s
        }
    }

    public var type: String {
        switch self {
        case .hello: return "hello"
        case .wifi: return "wifi"
        case .ble: return "ble"
        case .status: return "status"
        case .mark: return "mark"
        case .ended: return "ended"
        case .unknown(let t, _): return t
        }
    }
}

extension ScannerEvent: Codable {
    private struct TypeProbe: Decodable { let t: String; let seq: Int? }

    public init(from decoder: Decoder) throws {
        let probe = try TypeProbe(from: decoder)
        switch probe.t {
        case "hello": self = .hello(try HelloEvent(from: decoder))
        case "wifi": self = .wifi(try WifiEvent(from: decoder))
        case "ble": self = .ble(try BleEvent(from: decoder))
        case "status": self = .status(try StatusEvent(from: decoder))
        case "mark": self = .mark(try MarkEvent(from: decoder))
        case "ended": self = .ended(try EndedEvent(from: decoder))
        default: self = .unknown(type: probe.t, seq: probe.seq)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .hello(let e): try e.encode(to: encoder)
        case .wifi(let e): try e.encode(to: encoder)
        case .ble(let e): try e.encode(to: encoder)
        case .status(let e): try e.encode(to: encoder)
        case .mark(let e): try e.encode(to: encoder)
        case .ended(let e): try e.encode(to: encoder)
        case .unknown(let t, let s):
            var c = encoder.container(keyedBy: AnyKey.self)
            try c.encode(t, forKey: AnyKey("t"))
            try c.encodeIfPresent(s, forKey: AnyKey("seq"))
        }
    }

    /// Returns a copy with `seq` replaced (the scanner stamps seq when it logs).
    public func withSeq(_ seq: Int) -> ScannerEvent {
        switch self {
        case .hello(var e): e.seq = seq; return .hello(e)
        case .wifi(var e): e.seq = seq; return .wifi(e)
        case .ble(var e): e.seq = seq; return .ble(e)
        case .status(var e): e.seq = seq; return .status(e)
        case .mark(var e): e.seq = seq; return .mark(e)
        case .ended(var e): e.seq = seq; return .ended(e)
        case .unknown(let t, _): return .unknown(type: t, seq: seq)
        }
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

// MARK: - Commands (phone -> scanner)

public struct RouteTurn: Codable, Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    /// "left", "right", "slight-left", "slight-right", "sharp-left", "sharp-right", "straight", "u-turn", "arrive"
    public var dir: String
    public var street: String?

    public init(lat: Double, lon: Double, dir: String, street: String?) {
        self.lat = lat; self.lon = lon; self.dir = dir; self.street = street
    }
}

/// Points are `[lat, lon]` pairs, polylines are arrays of those.
public typealias LatLonPair = [Double]
public typealias Polyline = [LatLonPair]

public struct StatsCommand: Codable, Equatable, Sendable {
    /// metres
    public var dist: Double
    /// moving seconds
    public var moving: Int
    /// seconds per km (nil before there is enough distance)
    public var pace: Int?
    /// bpm from the watch, nil when no HR
    public var hr: Int?
    /// 0...1 share of this run's distance on streets new to you, nil if unknown
    public var fresh: Double?
    public var newNets: Int
    /// Extension (optional, display-only): the phone's current position, WGS84
    /// degrees, and its accuracy in metres. A scanner with no GPS of its own
    /// (lite) shows it on its Compass / Map pages; it is never written into
    /// rows. Encoded only when set, never as null; old scanners ignore it.
    public var lat: Double?
    public var lon: Double?
    public var acc: Double?

    public init(dist: Double, moving: Int, pace: Int?, hr: Int?, fresh: Double?, newNets: Int,
                lat: Double? = nil, lon: Double? = nil, acc: Double? = nil) {
        self.dist = dist; self.moving = moving; self.pace = pace; self.hr = hr; self.fresh = fresh; self.newNets = newNets
        self.lat = lat; self.lon = lon; self.acc = acc
    }

    /// Phone fixes older than this are not sent (the Pi treats `stats` as fresh for 15 s).
    public static let positionMaxAge: TimeInterval = 10

    /// Attaches the phone's fix when it is valid and fresher than `positionMaxAge`;
    /// otherwise clears the position so the keys are left out.
    public mutating func setPosition(lat: Double?, lon: Double?, acc: Double?, age: TimeInterval?) {
        guard let lat, let lon, let age, age >= 0, age <= Self.positionMaxAge,
              lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else {
            self.lat = nil; self.lon = nil; self.acc = nil
            return
        }
        // ~11 cm and 0.1 m: plenty for an e-ink map, and keeps the line short.
        self.lat = (lat * 1e6).rounded() / 1e6
        self.lon = (lon * 1e6).rounded() / 1e6
        self.acc = acc.flatMap { $0.isFinite && $0 >= 0 ? ($0 * 10).rounded() / 10 : nil }
    }
}

/// What a connected scanner can do, from its `hello`. A "lite" scanner (a Pi on
/// its onboard radios: 2.4 GHz Wi-Fi + BLE, no GPS) is a normal setup, not a
/// fault: the phone geotags every row, and the missing bands are not shown.
public struct ScannerProfile: Equatable, Sendable {
    /// Bands the scanner scans; nil when unknown (no hello yet, or an old hello without `bands`).
    public var bands: Set<RadioBand>?
    public var hasGPS: Bool
    public var hasCompass: Bool

    public init(bands: Set<RadioBand>?, hasGPS: Bool, hasCompass: Bool) {
        self.bands = bands; self.hasGPS = hasGPS; self.hasCompass = hasCompass
    }

    /// Unknown scanner: assume everything (no lite presentation).
    public static let full = ScannerProfile(bands: nil, hasGPS: true, hasCompass: true)

    public init(hello: HelloEvent?) {
        guard let h = hello else { self = .full; return }
        let b = Set(h.bands.compactMap(RadioBand.init(rawValue:)))
        self.init(bands: b.isEmpty ? nil : b, hasGPS: h.gps, hasCompass: h.compass)
    }

    /// No 5 / 6 GHz, or no GPS.
    public var isLite: Bool {
        let noWideBand = bands.map { !$0.contains(.ghz5) && !$0.contains(.ghz6) } ?? false
        return noWideBand || !hasGPS
    }

    public func scans(_ band: RadioBand) -> Bool { bands?.contains(band) ?? true }

    /// Bands worth a gauge: all of them unless the scanner said otherwise.
    public var visibleBands: [RadioBand] {
        let v = RadioBand.allCases.filter { scans($0) }
        return v.isEmpty ? RadioBand.allCases : v
    }

    /// Neutral one-line description, e.g. "Lite scanner · 2.4 GHz + BLE · phone GPS". Nil when not lite.
    public var liteSummary: String? {
        guard isLite else { return nil }
        let names = (bands.map { RadioBand.allCases.filter($0.contains) } ?? RadioBand.allCases).map(\.label)
        return "Lite scanner · " + names.joined(separator: " + ") + (hasGPS ? " · scanner GPS" : " · phone GPS")
    }

    /// Who locates rows when the scanner has no GPS: always the phone.
    public var geotagSourceLabel: String? { hasGPS ? nil : "Phone" }
}

public struct EinkSettings: Codable, Equatable, Sendable {
    public var flip: Bool
    /// Trip computer fields in order (10 slots).
    public var fields: [String]
    public var bands: [String: Bool]
    /// "km" or "mi" (optional; the phone fills it from its unit setting).
    public var units: String?

    public static let allFields = ["dist", "time", "pace", "hr", "elev", "heading", "wifi", "ble", "new", "fresh",
                                   "speed", "sats", "bat", "clock", "rows"]
    public static let defaultFields = ["dist", "time", "pace", "hr", "elev", "heading", "wifi", "ble", "new", "fresh"]
    public static let `default` = EinkSettings(flip: false, fields: defaultFields,
                                               bands: ["2.4": true, "5": true, "6": true, "ble": true])

    public init(flip: Bool, fields: [String], bands: [String: Bool], units: String? = nil) {
        self.flip = flip; self.fields = fields; self.bands = bands; self.units = units
    }

    public func bandEnabled(_ band: RadioBand) -> Bool { bands[band.rawValue] ?? true }

    public static func fieldLabel(_ f: String) -> String {
        switch f {
        case "dist": return "Distance"
        case "time": return "Moving time"
        case "pace": return "Pace"
        case "hr": return "Heart rate"
        case "elev": return "Elevation"
        case "heading": return "Heading"
        case "wifi": return "Wi-Fi networks"
        case "ble": return "BLE devices"
        case "new": return "New to you"
        case "fresh": return "% fresh ground"
        case "speed": return "Speed"
        case "sats": return "Satellites"
        case "bat": return "Battery"
        case "clock": return "Clock"
        case "rows": return "Rows logged"
        default: return f
        }
    }
}

public enum ScannerCommand: Equatable, Sendable {
    case start(session: String)
    case stop
    case replay(from: Int)
    case route(name: String, points: Polyline, turns: [RouteTurn])
    case streets(scanned: [Polyline], fresh: [Polyline])
    case stats(StatsCommand)
    case settings(EinkSettings)
    case time(ts: Int64)

    public var name: String {
        switch self {
        case .start: return "start"
        case .stop: return "stop"
        case .replay: return "replay"
        case .route: return "route"
        case .streets: return "streets"
        case .stats: return "stats"
        case .settings: return "settings"
        case .time: return "time"
        }
    }
}

extension ScannerCommand: Codable {
    private enum K: String, CodingKey {
        case cmd, session, from, name, points, turns, scanned, fresh, ts
        case dist, moving, pace, hr, newNets, flip, fields, bands, units, lat, lon, acc
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let cmd = try c.decode(String.self, forKey: .cmd)
        switch cmd {
        case "start": self = .start(session: try c.decode(String.self, forKey: .session))
        case "stop": self = .stop
        case "replay": self = .replay(from: try c.decodeIfPresent(Int.self, forKey: .from) ?? 0)
        case "route":
            self = .route(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Route",
                          points: try c.decodeIfPresent(Polyline.self, forKey: .points) ?? [],
                          turns: try c.decodeIfPresent([RouteTurn].self, forKey: .turns) ?? [])
        case "streets":
            self = .streets(scanned: try c.decodeIfPresent([Polyline].self, forKey: .scanned) ?? [],
                            fresh: try c.decodeIfPresent([Polyline].self, forKey: .fresh) ?? [])
        case "stats":
            self = .stats(StatsCommand(
                dist: try c.decodeIfPresent(Double.self, forKey: .dist) ?? 0,
                moving: try c.decodeIfPresent(Int.self, forKey: .moving) ?? 0,
                pace: try c.decodeIfPresent(Int.self, forKey: .pace),
                hr: try c.decodeIfPresent(Int.self, forKey: .hr),
                fresh: try c.decodeIfPresent(Double.self, forKey: .fresh),
                newNets: try c.decodeIfPresent(Int.self, forKey: .newNets) ?? 0,
                lat: try c.decodeIfPresent(Double.self, forKey: .lat),
                lon: try c.decodeIfPresent(Double.self, forKey: .lon),
                acc: try c.decodeIfPresent(Double.self, forKey: .acc)))
        case "settings":
            self = .settings(EinkSettings(
                flip: try c.decodeIfPresent(Bool.self, forKey: .flip) ?? false,
                fields: try c.decodeIfPresent([String].self, forKey: .fields) ?? EinkSettings.defaultFields,
                bands: try c.decodeIfPresent([String: Bool].self, forKey: .bands) ?? EinkSettings.default.bands,
                units: try c.decodeIfPresent(String.self, forKey: .units)))
        case "time": self = .time(ts: try c.decode(Int64.self, forKey: .ts))
        default:
            throw DecodingError.dataCorruptedError(forKey: .cmd, in: c, debugDescription: "Unknown command \(cmd)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(name, forKey: .cmd)
        switch self {
        case .start(let s): try c.encode(s, forKey: .session)
        case .stop: break
        case .replay(let from): try c.encode(from, forKey: .from)
        case .route(let n, let p, let t):
            try c.encode(n, forKey: .name); try c.encode(p, forKey: .points); try c.encode(t, forKey: .turns)
        case .streets(let s, let f):
            try c.encode(s, forKey: .scanned); try c.encode(f, forKey: .fresh)
        case .stats(let s):
            try c.encode(s.dist, forKey: .dist); try c.encode(s.moving, forKey: .moving)
            try c.encode(s.pace, forKey: .pace); try c.encode(s.hr, forKey: .hr)
            try c.encode(s.fresh, forKey: .fresh); try c.encode(s.newNets, forKey: .newNets)
            // Optional position: both coordinates or neither, never null.
            if let la = s.lat, let lo = s.lon {
                try c.encode(la, forKey: .lat); try c.encode(lo, forKey: .lon)
                try c.encodeIfPresent(s.acc, forKey: .acc)
            }
        case .settings(let s):
            try c.encode(s.flip, forKey: .flip); try c.encode(s.fields, forKey: .fields)
            try c.encode(s.bands, forKey: .bands)
            try c.encodeIfPresent(s.units, forKey: .units)
        case .time(let ts): try c.encode(ts, forKey: .ts)
        }
    }
}

// MARK: - JSON helpers

public enum ProtocolJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return e
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder().encode(value)
    }

    public static func decodeEvent(_ line: Data) throws -> ScannerEvent {
        try JSONDecoder().decode(ScannerEvent.self, from: line)
    }

    public static func decodeCommand(_ line: Data) throws -> ScannerCommand {
        try JSONDecoder().decode(ScannerCommand.self, from: line)
    }

    /// Session names look like 2026-11-06T08-15-02 (local time, filesystem safe).
    public static func sessionName(for date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return f.string(from: date)
    }

    public static func epochMillis(_ date: Date = Date()) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
