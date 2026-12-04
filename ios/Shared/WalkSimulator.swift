import Foundation

/// Deterministic random numbers so every simulated walk sees the same "city".
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// "Simulate walk" (Mac stand-in) and the iPhone's built-in demo scanner: moves along a fake block loop around downtown Austin
/// (30.2672, -97.7431) at running pace and invents plausible 2.4 / 5 / 6 GHz
/// access points and BLE devices along it. Every MAC it invents has the
/// locally-administered bit set, and the scanner marks itself `sim: true`, so
/// the phone never uploads these to WiGLE.
struct WalkSimulator {
    struct FakeAP { var bssid: String; var ssid: String; var auth: String; var band: RadioBand; var channel: Int; var lat: Double; var lon: Double; var power: Double }
    struct FakeBLE { var mac: String; var name: String; var mfr: Int?; var lat: Double; var lon: Double; var power: Double }

    static let center = (lat: 30.2672, lon: -97.7431)
    /// A loop of blocks, as (east metres, north metres) from the centre.
    static let loopMeters: [(Double, Double)] = [
        (-400, -300), (0, -300), (400, -300), (400, 0), (200, 0), (200, 300), (-200, 300), (-200, 100), (-400, 100),
    ]

    let path: [(lat: Double, lon: Double)]
    let segmentLengths: [Double]
    let total: Double
    var aps: [FakeAP] = []
    var bles: [FakeBLE] = []
    /// metres along the loop
    private(set) var position: Double = 0
    var speed: Double = 2.8

    init(seed: UInt64 = 2026_11_06) {
        func toLatLon(_ e: Double, _ n: Double) -> (lat: Double, lon: Double) {
            (Self.center.lat + n / 111_320, Self.center.lon + e / (111_320 * cos(Self.center.lat * .pi / 180)))
        }
        var pts = Self.loopMeters.map { toLatLon($0.0, $0.1) }
        pts.append(pts[0])
        path = pts
        var lens: [Double] = []
        for i in 0..<(pts.count - 1) { lens.append(Self.distance(pts[i], pts[i + 1])) }
        segmentLengths = lens
        total = lens.reduce(0, +)

        var rng = SplitMix64(state: seed)
        let ssids = ["NETGEAR", "ATT", "Spectrum", "xfinitywifi", "Google Fiber", "TP-Link_", "Linksys", "ORBI",
                     "Starbucks WiFi", "DIRECT-HP-", "eero", "Home", "CoffeeBar Guest", "ATX-Free", "Verizon_", ""]
        let auths = ["[WPA2-PSK-CCMP][ESS]", "[WPA2-PSK-CCMP][RSN-PSK+SAE-CCMP][ESS]", "[RSN-SAE-CCMP][ESS]", "[ESS]",
                     "[WPA2-EAP-CCMP][ESS]"]
        func mac(_ rng: inout SplitMix64) -> String {
            var b = (0..<6).map { _ in UInt8.random(in: 0...255, using: &rng) }
            b[0] = (b[0] | 0x02) & 0xFE // locally administered, unicast: clearly not a real vendor MAC
            return b.map { String(format: "%02x", $0) }.joined(separator: ":")
        }
        for _ in 0..<420 {
            let d = Double.random(in: 0..<total, using: &rng)
            let p = Self.point(at: d, path: pts, lengths: lens)
            let off = (Double.random(in: -45...45, using: &rng), Double.random(in: -45...45, using: &rng))
            let r = Double.random(in: 0...1, using: &rng)
            let band: RadioBand = r < 0.5 ? .ghz24 : (r < 0.9 ? .ghz5 : .ghz6)
            let channel: Int
            switch band {
            case .ghz24: channel = [1, 6, 11].randomElement(using: &rng)!
            case .ghz5: channel = [36, 40, 44, 48, 149, 153, 157, 161].randomElement(using: &rng)!
            default: channel = [1, 5, 33, 37, 69, 101].randomElement(using: &rng)!
            }
            var name = ssids.randomElement(using: &rng)!
            if name.hasSuffix("_") || name.hasSuffix("-") || ["NETGEAR", "ATT", "Spectrum"].contains(name) {
                name += String(Int.random(in: 10...999, using: &rng))
            }
            if band != .ghz24, !name.isEmpty, Bool.random(using: &rng) { name += band == .ghz6 ? "-6G" : "-5G" }
            aps.append(FakeAP(bssid: mac(&rng), ssid: name, auth: auths.randomElement(using: &rng)!, band: band,
                              channel: channel, lat: p.lat + off.1 / 111_320,
                              lon: p.lon + off.0 / (111_320 * cos(p.lat * .pi / 180)),
                              power: Double.random(in: -38 ... -25, using: &rng)))
        }
        let bleNames = ["", "", "", "Fitbit Charge", "JBL Flip 6", "[TV] Samsung", "Tile", "AirPods", "Garmin", "LE-Bose"]
        let mfrs: [Int?] = [76, 6, 224, 117, 135, nil]
        for _ in 0..<160 {
            let d = Double.random(in: 0..<total, using: &rng)
            let p = Self.point(at: d, path: pts, lengths: lens)
            bles.append(FakeBLE(mac: mac(&rng), name: bleNames.randomElement(using: &rng)!,
                                mfr: mfrs.randomElement(using: &rng)!, lat: p.lat + Double.random(in: -0.0002...0.0002, using: &rng),
                                lon: p.lon + Double.random(in: -0.0002...0.0002, using: &rng),
                                power: Double.random(in: -60 ... -45, using: &rng)))
        }
    }

    static func distance(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
        let r = 6_371_000.0
        let dp = (b.lat - a.lat) * .pi / 180, dl = (b.lon - a.lon) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(a.lat * .pi / 180) * cos(b.lat * .pi / 180) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(h), sqrt(1 - h))
    }

    static func point(at d: Double, path: [(lat: Double, lon: Double)], lengths: [Double]) -> (lat: Double, lon: Double) {
        var rest = d
        for (i, len) in lengths.enumerated() {
            if rest <= len {
                let f = len > 0 ? rest / len : 0
                return (path[i].lat + (path[i + 1].lat - path[i].lat) * f, path[i].lon + (path[i + 1].lon - path[i].lon) * f)
            }
            rest -= len
        }
        return path.last!
    }

    var current: (lat: Double, lon: Double) { Self.point(at: position, path: path, lengths: segmentLengths) }

    /// Course (degrees true) along the current segment.
    var course: Double {
        let a = current
        let b = Self.point(at: (position + 5).truncatingRemainder(dividingBy: total), path: path, lengths: segmentLengths)
        let y = sin((b.lon - a.lon) * .pi / 180) * cos(b.lat * .pi / 180)
        let x = cos(a.lat * .pi / 180) * sin(b.lat * .pi / 180) - sin(a.lat * .pi / 180) * cos(b.lat * .pi / 180) * cos((b.lon - a.lon) * .pi / 180)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    mutating func advance(seconds: Double) {
        position = (position + speed * seconds).truncatingRemainder(dividingBy: total)
    }

    /// Simple log-distance path loss with a little noise.
    static func rssi(power: Double, meters: Double, rng: inout SystemRandomNumberGenerator) -> Int {
        Int((power - 25 * log10(max(meters, 1)) + Double.random(in: -3...3, using: &rng)).rounded())
    }

    /// Everything audible right now (APs within ~90 m, BLE within ~35 m).
    func audible() -> (aps: [(FakeAP, Int)], bles: [(FakeBLE, Int)]) {
        var rng = SystemRandomNumberGenerator()
        let here = current
        let a = aps.compactMap { ap -> (FakeAP, Int)? in
            let d = Self.distance(here, (ap.lat, ap.lon))
            let range = ap.band == .ghz24 ? 90.0 : (ap.band == .ghz5 ? 65 : 45)
            guard d < range else { return nil }
            let r = Self.rssi(power: ap.power, meters: d, rng: &rng)
            return r > -92 ? (ap, r) : nil
        }
        let b = bles.compactMap { dev -> (FakeBLE, Int)? in
            let d = Self.distance(here, (dev.lat, dev.lon))
            guard d < 35 else { return nil }
            return (dev, Self.rssi(power: dev.power, meters: d, rng: &rng))
        }
        return (a, b)
    }
}
