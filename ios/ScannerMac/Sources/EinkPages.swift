import SwiftUI

/// The Pi's four portrait e-ink pages (122 x 250, pure black on white), drawn
/// by `EinkRenderer` (a pixel-for-pixel port of pi/warwalker_scanner/pages.py)
/// and shown with nearest-neighbour scaling so every e-ink pixel stays square.
struct EinkScreen: View {
    let core: ScannerCore
    let page: ScannerCore.Page
    var splash = false

    static let size = CGSize(width: EinkRenderer.W, height: EinkRenderer.H)
    /// Points per e-ink pixel: 1.5 pt is exactly 3 device pixels on a Retina display.
    static let scale: CGFloat = 1.5

    var body: some View {
        let bitmap = splash
            ? EinkRenderer.renderSplash(version: ScannerCore.firmware, flip: core.eink.flip)
            : EinkRenderer.render(EinkModel(core: core), page: page.einkName)
        Group {
            if let img = bitmap.cgImage(scale: 3) {
                Image(decorative: img, scale: 1).resizable().interpolation(.none)
            } else {
                Color.white
            }
        }
        .frame(width: Self.size.width * Self.scale, height: Self.size.height * Self.scale)
    }
}

extension ScannerCore.Page {
    /// The Pi's page name.
    var einkName: String {
        switch self {
        case .compass: return "compass"
        case .map: return "map"
        case .trip: return "trip"
        case .radios: return "sats"
        }
    }
}

extension EinkModel {
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// What the Pi would show, from the stand-in's live state and what the phone sent.
    init(core: ScannerCore) {
        self.init()
        clock = Self.clockFormatter.string(from: core.now)
        battery = core.battery
        charging = core.charging
        let g = core.gps
        fix = g.fix
        lat = g.lat; lon = g.lon; alt = g.alt; acc = g.acc; speed = g.speed
        satsUsed = g.sats
        sats = Self.sky(used: g.sats, simulated: core.mode == .simulate)
        if let la = g.lat, let lo = g.lon, g.fix >= 2 { lastPos = (la, lo) } else { lastPos = core.track.last }
        heading = core.heading
        if let r = core.route {
            routePoints = r.points.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }
        }
        if let t = core.nextTurn {
            turnDir = t.turn.dir
            turnStreet = t.turn.street ?? ""
            turnPos = (t.turn.lat, t.turn.lon)
            distToTurn = t.meters
            if let la = g.lat, let lo = g.lon { bearingToTurn = Self.bearing((la, lo), (t.turn.lat, t.turn.lon)) }
        }
        func lines(_ p: [Polyline]) -> [[LatLon]] { p.map { $0.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil } } }
        scanned = lines(core.streets?.scanned ?? [])
        fresh = lines(core.streets?.fresh ?? [])
        track = core.track
        let cutoff = Date().addingTimeInterval(-90)
        recentNets = core.recentNets.filter { $0.t >= cutoff }.map { (($0.lat, $0.lon), $0.new) }
        let radios = core.log?.radios ?? [:]
        counts = ["2.4": radios["2.4"] ?? 0, "5": radios["5"] ?? 0, "6": radios["6"] ?? 0, "ble": radios["ble"] ?? 0]
        lastScan = core.lastScan
        if let s = core.stats {
            newNets = s.newNets
            freshPct = s.fresh
            distM = s.dist
            movingS = Double(s.moving)
            paceSPerKm = s.pace.map(Double.init) ?? (s.dist > 0 ? Double(s.moving) / (s.dist / 1000) : nil)
            hr = s.hr
        }
        fields = core.eink.fields.isEmpty ? EinkSettings.defaultFields : core.eink.fields
        units = core.eink.units ?? "km"
        rows = core.log?.rows ?? 0
        adapterOK = true  // the Mac's own Wi-Fi
        phone = core.subscribers > 0
        logOK = core.log != nil
        scanning = core.log != nil
        flip = core.eink.flip
    }

    /// The Mac has no GNSS sky view: a simulated walk shows a fixed, plausible sky
    /// (the Pi demo's), with as many satellites "used" as the fix reports.
    static func sky(used: Int, simulated: Bool) -> [SkySat] {
        guard simulated else { return [] }
        let sky: [(Double, Double, Int)] = [(340, 55, 12), (60, 66, 25), (250, 70, 5), (165, 50, 29), (120, 40, 18),
                                            (290, 75, 2), (45, 30, 31), (300, 35, 14), (200, 80, 20), (0, 5, 7),
                                            (100, 12, 22)]
        return sky.enumerated().map { SkySat(az: $0.element.0, el: $0.element.1, used: $0.offset < used, prn: $0.element.2) }
    }

    static func bearing(_ a: LatLon, _ b: LatLon) -> Double {
        let lat1 = a.lat * .pi / 180, lat2 = b.lat * .pi / 180
        let dlon = (b.lon - a.lon) * .pi / 180
        let x = sin(dlon) * cos(lat2)
        let y = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dlon)
        let d = atan2(x, y) * 180 / .pi
        return d < 0 ? d + 360 : d
    }
}
