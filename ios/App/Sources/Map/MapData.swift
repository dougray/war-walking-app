import Foundation

// Pure map data for the Run, History, summary and Targets maps: coordinate
// text, network dots (decimated so thousands stay fast), estimated network
// ("target") positions and signal-coverage hexagons. No UIKit / MapLibre here,
// so all of it is unit tested.

// MARK: - Coordinates

/// How coordinates are written. DMM matches the scanner's e-ink pages.
enum CoordinateFormat: String, CaseIterable, Codable, Sendable {
    case dmm, decimal

    var label: String { self == .dmm ? "Degrees + minutes" : "Decimal degrees" }
    var example: String { self == .dmm ? "N 30°16.742' W097°44.318'" : "30.27903, -97.73863" }
}

enum Coordinates {
    /// Degrees + decimal minutes, handheld-GPS style, same as the Pi's `format_ddm`:
    /// latitude "N 30°16.742'", longitude "W097°44.318'".
    static func dmm(_ value: Double, isLat: Bool) -> String {
        let hemi = isLat ? (value >= 0 ? "N" : "S") : (value >= 0 ? "E" : "W")
        let v = abs(value)
        var deg = Int(v)
        var minutes = (v - Double(deg)) * 60
        if (minutes * 1000).rounded() / 1000 >= 60 { deg += 1; minutes = 0 }
        return isLat ? String(format: "%@ %02d°%06.3f'", hemi, deg, minutes)
                     : String(format: "%@%03d°%06.3f'", hemi, deg, minutes)
    }

    static func format(lat: Double, lon: Double, as format: CoordinateFormat) -> String {
        switch format {
        case .dmm: return dmm(lat, isLat: true) + " " + dmm(lon, isLat: false)
        case .decimal: return String(format: "%.5f, %.5f", lat, lon)
        }
    }

    /// VoiceOver: reads decimals, not symbols.
    static func spoken(lat: Double, lon: Double) -> String {
        String(format: "latitude %.4f, longitude %.4f", lat, lon)
    }
}

// MARK: - Network dots

/// One network on a map: estimated position, band, new-to-you.
struct NetworkDot: Equatable, Sendable {
    var key: String
    var lat: Double
    var lon: Double
    var band: RadioBand
    var rssi: Int
    var isNew: Bool
}

enum MapDecimator {
    /// Most dots any map draws at once.
    static let defaultCap = 1500

    /// Keeps the map fast with thousands of networks: bins dots into a grid of
    /// `cellMeters` and keeps one per cell and band (new-to-you first, then
    /// strongest), then caps the total, again new-to-you first, then strongest.
    /// Output order is stable (by key) so map sources don't churn.
    static func decimate(_ dots: [NetworkDot], cellMeters: Double = 6, cap: Int = defaultCap) -> [NetworkDot] {
        guard !dots.isEmpty, cap > 0 else { return [] }
        func better(_ a: NetworkDot, _ b: NetworkDot) -> Bool {
            if a.isNew != b.isNew { return a.isNew }
            if a.rssi != b.rssi { return a.rssi > b.rssi }
            return a.key < b.key
        }
        var kept = dots
        if cellMeters > 0 {
            let lat0 = dots[0].lat
            let ky = 111_320.0 / cellMeters
            let kx = 111_320.0 * max(cos(lat0 * .pi / 180), 0.01) / cellMeters
            var cells: [String: NetworkDot] = [:]
            for d in dots {
                let id = "\(Int((d.lat * ky).rounded(.down))),\(Int((d.lon * kx).rounded(.down))),\(d.band.rawValue)"
                if let c = cells[id], !better(d, c) { continue }
                cells[id] = d
            }
            kept = Array(cells.values)
        }
        if kept.count > cap { kept = Array(kept.sorted(by: better).prefix(cap)) }
        return kept.sorted { $0.key < $1.key }
    }

    /// Thins a track to at most `max` points, keeping the first and last.
    static func thin(_ points: [LatLon], max: Int) -> [LatLon] {
        guard points.count > max, max >= 2 else { return points }
        let step = Double(points.count - 1) / Double(max - 1)
        return (0..<max).map { points[Int((Double($0) * step).rounded())] }
    }
}

// MARK: - Targets (estimated network positions)

/// Where the scanner (or phone) was when it heard a network, and how loud.
struct TargetObservation: Codable, Equatable, Sendable {
    var lat: Double
    var lon: Double
    var rssi: Int
    var t: Date

    enum CodingKeys: String, CodingKey { case lat = "a", lon = "o", rssi = "r", t }
}

enum TargetEstimator {
    /// Observations kept per network per run.
    static let maxObservations = 48
    /// A new observation is kept when this long after the last kept one, or louder than all kept so far.
    static let minInterval: TimeInterval = 5

    /// Linear power-ish weight: every 20 dB louder counts 10x. -40 dBm weighs
    /// 1000x a -100 dBm sighting, so the loud (close) sightings pull the estimate.
    static func weight(rssi: Int) -> Double { pow(10, Double(min(max(rssi, -110), -10) + 100) / 20) }

    /// RSSI-weighted centroid of the observation points (WiGLE-style
    /// trilateration-lite). Nil without observations.
    static func estimate(_ obs: [TargetObservation]) -> LatLon? {
        guard !obs.isEmpty else { return nil }
        var w = 0.0, lat = 0.0, lon = 0.0
        for o in obs {
            let k = weight(rssi: o.rssi)
            w += k; lat += o.lat * k; lon += o.lon * k
        }
        return w > 0 ? LatLon(lat / w, lon / w) : nil
    }

    /// Adds one observation to a capped list: kept when 5 s after the last
    /// kept one or the loudest yet; when full, every other one is dropped
    /// (the loudest always stays) so the list still spans the whole run.
    static func add(_ o: TargetObservation, to list: inout [TargetObservation]) {
        let loudest = list.map(\.rssi).max() ?? Int.min
        if let last = list.last, o.t.timeIntervalSince(last.t) < minInterval, o.rssi <= loudest { return }
        list.append(o)
        guard list.count > maxObservations else { return }
        let keep = list.indices.filter { $0 % 2 == 0 || $0 == list.count - 1 }
        var thinned = keep.map { list[$0] }
        if let best = list.max(by: { $0.rssi < $1.rssi }), !thinned.contains(best) { thinned.append(best); thinned.sort { $0.t < $1.t } }
        list = thinned
    }

    static func encode(_ obs: [TargetObservation]) -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return try? e.encode(obs)
    }

    static func decode(_ data: Data?) -> [TargetObservation] {
        guard let data else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return (try? d.decode([TargetObservation].self, from: data)) ?? []
    }
}

/// Open = Wi-Fi with no encryption flags in the WiGLE auth string.
enum AuthMode {
    static func isOpen(_ auth: String, band: RadioBand) -> Bool {
        guard band != .ble else { return false }
        let a = auth.uppercased()
        return !["WPA", "WEP", "RSN", "SAE", "PSK", "EAP", "OWE"].contains { a.contains($0) }
    }

    /// "[WPA2-PSK-CCMP][ESS]" -> "WPA2-PSK-CCMP".
    static func short(_ auth: String, band: RadioBand) -> String {
        if band == .ble { return "Bluetooth LE" }
        let parts = auth.split(whereSeparator: { $0 == "[" || $0 == "]" }).map(String.init).filter { $0 != "ESS" && !$0.isEmpty }
        return parts.isEmpty ? "Open" : parts.joined(separator: ", ")
    }
}

// MARK: - Signal coverage hexagons
//
// Hexagon binning adapted from Pocket Nomad's coverage scanner
// (Mesh/Coverage.swift, CoverageShare). Pocket Nomad: SPDX-License-Identifier: Apache-2.0.
// Same global pointy-top Web Mercator grid, smaller cells for walking speed.

enum SignalHex {
    /// Hexagon size in Web Mercator metres (~45 m across on the ground in Texas).
    static let defaultCellSize = 30.0
    private static let earthRadius = 6_378_137.0

    struct Cell: Equatable, Sendable {
        var q: Int
        var r: Int
        var count: Int
        var bestRSSI: Int
        var networks: Int
        var cellSize: Double

        var corners: [LatLon] { SignalHex.corners(q: q, r: r, cellSize: cellSize) }
        var center: LatLon { SignalHex.center(q: q, r: r, cellSize: cellSize) }
    }

    /// One heard sample for binning.
    struct Sample: Sendable {
        var lat: Double
        var lon: Double
        var rssi: Int
        var band: RadioBand
        var key: String
    }

    /// Bins samples of the given bands into hexagons: how many samples, how many
    /// distinct networks, and the best signal heard in each.
    static func cells(_ samples: [Sample], bands: Set<RadioBand> = Set(RadioBand.allCases),
                      cellSize: Double = defaultCellSize, cap: Int = 4000) -> [Cell] {
        var bins: [Int64: (cell: Cell, keys: Set<String>)] = [:]
        for s in samples where bands.contains(s.band) {
            let (q, r) = hex(latitude: s.lat, longitude: s.lon, cellSize: cellSize)
            let id = Int64(q) << 32 ^ Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: r)))
            var b = bins[id] ?? (Cell(q: q, r: r, count: 0, bestRSSI: Int.min, networks: 0, cellSize: cellSize), [])
            b.cell.count += 1
            b.cell.bestRSSI = max(b.cell.bestRSSI, s.rssi)
            b.keys.insert(s.key)
            b.cell.networks = b.keys.count
            bins[id] = b
        }
        var out = bins.values.map(\.cell)
        if out.count > cap { out = Array(out.sorted { $0.count > $1.count }.prefix(cap)) }
        return out.sorted { ($0.q, $0.r) < ($1.q, $1.r) }
    }

    private static func mercator(_ lat: Double, _ lon: Double) -> (x: Double, y: Double) {
        let clamped = max(-85, min(85, lat))
        return (earthRadius * lon * .pi / 180, earthRadius * log(tan(.pi / 4 + clamped * .pi / 360)))
    }

    private static func unmercator(_ x: Double, _ y: Double) -> LatLon {
        LatLon((2 * atan(exp(y / earthRadius)) - .pi / 2) * 180 / .pi, x / earthRadius * 180 / .pi)
    }

    /// Pointy-top axial hex coordinates for a point.
    static func hex(latitude: Double, longitude: Double, cellSize: Double = defaultCellSize) -> (q: Int, r: Int) {
        let (x, y) = mercator(latitude, longitude)
        let fq = (sqrt(3) / 3 * x - y / 3) / cellSize
        let fr = (2.0 / 3 * y) / cellSize
        let fs = -fq - fr
        var q = fq.rounded(), r = fr.rounded()
        let s = fs.rounded()
        let dq = abs(q - fq), dr = abs(r - fr), ds = abs(s - fs)
        if dq > dr && dq > ds { q = -r - s } else if dr > ds { r = -q - s }
        return (Int(q), Int(r))
    }

    static func center(q: Int, r: Int, cellSize: Double = defaultCellSize) -> LatLon {
        unmercator(cellSize * sqrt(3) * (Double(q) + Double(r) / 2), cellSize * 1.5 * Double(r))
    }

    static func corners(q: Int, r: Int, cellSize: Double = defaultCellSize) -> [LatLon] {
        let cx = cellSize * sqrt(3) * (Double(q) + Double(r) / 2)
        let cy = cellSize * 1.5 * Double(r)
        return (0..<6).map { i in
            let a = (60 * Double(i) - 30) * .pi / 180
            return unmercator(cx + cellSize * cos(a), cy + cellSize * sin(a))
        }
    }
}
