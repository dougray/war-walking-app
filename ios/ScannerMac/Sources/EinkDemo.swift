import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Pi's demo screens (pi/warwalker_scanner/render.py demo_model / nofix_model),
/// used to check this port against pi/docs/screens/*.png pixel for pixel.
enum EinkDemo {
    static let origin = (lat: 30.27903, lon: -97.73863)  // downtown Austin

    static func ll(_ east: Double, _ north: Double) -> EinkModel.LatLon {
        let r = EinkRenderer.earthR
        return (origin.lat + north / r * 180 / .pi,
                origin.lon + east / (r * cos(origin.lat * .pi / 180)) * 180 / .pi)
    }

    static func line(_ pts: [(Double, Double)]) -> [EinkModel.LatLon] { pts.map { ll($0.0, $0.1) } }

    static func demoModel() -> EinkModel {
        let pos = ll(0, 0)
        var m = EinkModel()
        m.clock = "08:42"; m.battery = 78; m.charging = false; m.fix = 3; m.lat = pos.lat; m.lon = pos.lon
        m.alt = 162; m.acc = 4; m.speed = 2.8; m.satsUsed = 9; m.heading = 312
        m.lastPos = pos
        let sky: [(Double, Double)] = [(340, 55), (60, 66), (250, 70), (165, 50), (120, 40), (290, 75), (45, 30),
                                       (300, 35), (200, 80), (0, 5), (100, 12)]
        let prns = [12, 25, 5, 29, 18, 2, 31, 14, 20, 7, 22]
        m.sats = sky.enumerated().map { EinkModel.SkySat(az: $0.element.0, el: $0.element.1, used: $0.offset < 9, prn: prns[$0.offset]) }
        m.scanned = [line([(-100, -160), (-100, 150), (180, 150)]), line([(-100, 0), (180, 0)])]
        m.fresh = [line([(0, 150), (0, -160), (-170, -160)]), line([(180, 150), (180, -160), (0, -160)]),
                   line([(-170, 150), (-100, 150)]), line([(-170, 150), (-170, -160)])]
        m.routePoints = line([(0, 0), (0, -160), (180, -160), (180, 150)])
        m.turnPos = ll(0, -120)
        m.turnDir = "right"; m.turnStreet = "Elm St"
        m.distToTurn = 120; m.bearingToTurn = 180 + 160
        m.counts = ["2.4": 201, "5": 148, "6": 9, "ble": 54]
        m.lastScan = ["2.4": 31, "5": 23, "6": 2, "ble": 9]
        m.newNets = 38; m.freshPct = 0.71
        m.distM = 3410; m.movingS = 1457; m.paceSPerKm = 352; m.hr = 152
        m.rows = 1203
        m.adapterOK = true; m.phone = true; m.logOK = true
        m.scanning = true
        m.track = line([(-100, -60), (-100, 0), (-40, 0), (0, 0)])
        let nets: [(Double, Double, Bool)] = [(-8, 4, true), (-14, -3, false), (-30, 2, true), (-36, -4, false),
                                              (-52, 3, false), (-60, -2, true), (-75, 4, false), (-100, -20, false),
                                              (-96, -36, true)]
        m.recentNets = nets.map { (ll($0.0, $0.1), $0.2) }
        return m
    }

    static func nofixModel() -> EinkModel {
        var m = EinkModel()
        m.clock = "06:05"; m.battery = 12; m.charging = true; m.fix = 1; m.satsUsed = 2; m.heading = nil
        m.sats = [.init(az: 80, el: 20, used: true, prn: 9), .init(az: 200, el: 45, used: true, prn: 17),
                  .init(az: 310, el: 10, used: false, prn: 30)]
        m.counts = ["2.4": 14, "5": 0, "6": 0, "ble": 6]
        m.lastScan = ["2.4": 14, "5": 0, "6": 0, "ble": 6]
        m.adapterOK = false; m.phone = false; m.logOK = true
        m.fields = ["dist", "time", "speed", "sats", "bat", "acc", "wifi", "ble", "rows", "clock"]
        return m
    }

    /// Writes the demo screens as 122 x 250 PNGs (plus @3x copies) into `dir`.
    @discardableResult
    static func export(to dir: URL, scale: Int = 3) -> [URL] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [URL] = []
        func save(_ b: EinkBitmap, _ name: String) {
            for (s, suffix) in [(1, ""), (scale, "@\(scale)x")] where s == 1 || scale > 1 {
                let url = dir.appendingPathComponent(name + suffix + ".png")
                guard let img = b.cgImage(scale: s),
                      let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { continue }
                CGImageDestinationAddImage(dest, img, nil)
                if CGImageDestinationFinalize(dest) { out.append(url) }
            }
        }
        var m = demoModel()
        for p in EinkRenderer.pageOrder { save(EinkRenderer.render(m, page: p), p) }
        m.flip = true
        save(EinkRenderer.render(m, page: "compass"), "compass-flipped")
        let n = nofixModel()
        for p in EinkRenderer.pageOrder { save(EinkRenderer.render(n, page: p), p + "-nofix") }
        save(EinkRenderer.renderSplash(version: "0.1.0"), "splash")
        return out
    }
}
