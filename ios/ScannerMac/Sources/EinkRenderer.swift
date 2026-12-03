import Foundation

/// Everything the e-ink pages show: a Swift copy of pi/warwalker_scanner/model.py's ScreenModel.
struct EinkModel {
    struct SkySat { var az: Double; var el: Double; var used: Bool; var prn: Int? }
    typealias LatLon = (lat: Double, lon: Double)

    // header
    var clock = "--:--"
    var battery: Int?
    var charging = false
    // GPS
    var fix = 0
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var acc: Double?
    var speed: Double?
    var satsUsed = 0
    var sats: [SkySat] = []
    var lastPos: LatLon?
    // heading
    var heading: Double?
    // route
    var routePoints: [LatLon] = []
    var turnDir: String?
    var turnStreet = ""
    var turnPos: LatLon?
    var distToTurn: Double?
    var bearingToTurn: Double?
    // coverage
    var scanned: [[LatLon]] = []
    var fresh: [[LatLon]] = []
    var track: [LatLon] = []
    var recentNets: [(LatLon, Bool)] = []
    var mapMPerPx = 2.5
    // counts
    var counts: [String: Int] = ["2.4": 0, "5": 0, "6": 0, "ble": 0]
    var lastScan: [String: Int] = ["2.4": 0, "5": 0, "6": 0, "ble": 0]
    var newNets: Int?
    var freshPct: Double?
    // trip
    var distM = 0.0
    var movingS = 0.0
    var paceSPerKm: Double?
    var hr: Int?
    var fields = EinkSettings.defaultFields
    var units = "km"
    var rows = 0
    // link / health
    var adapterOK = false
    var phone = false
    var logOK = false
    var scanning = false
    var flip = false

    var hasFix: Bool { fix >= 2 && lat != nil && lon != nil }
    var wifiTotal: Int { (counts["2.4"] ?? 0) + (counts["5"] ?? 0) + (counts["6"] ?? 0) }
    var netsTotal: Int { wifiTotal + (counts["ble"] ?? 0) }
}

/// Port of pi/warwalker_scanner/pages.py: the Pi's "handheld GPS meets radar"
/// pages drawn pixel for pixel (122 x 250, 1-bit) on an `EinkBitmap`.
/// Keep this in step with pages.py; the names follow it.
enum EinkRenderer {
    static let W = 122, H = 250
    static let headerH = 13
    static let black = EinkBitmap.black, white = EinkBitmap.white
    static let pageOrder = ["compass", "map", "trip", "sats"]
    static let earthR = 6371008.8

    typealias P = (Double, Double)

    // MARK: Python helpers

    /// Python's round(): half to even.
    static func pyRound(_ v: Double) -> Int { Int(v.rounded(.toNearestOrEven)) }
    static func pyMod(_ a: Double, _ b: Double) -> Double { let r = fmod(a, b); return r < 0 ? r + b : r }
    static func floorDiv(_ a: Int, _ b: Int) -> Int { Int(floor(Double(a) / Double(b))) }

    // MARK: fonts and text

    static let capTop = ["px": 1, "px8": 2, "px5": 1]
    static let charW = ["px": 6, "px8": 8, "px5": 5]

    static func pxW(_ s: String, _ kind: String = "px") -> Int { s.unicodeScalars.count * (charW[kind] ?? 6) }

    static func fit(_ s: String, _ size: Int, _ maxW: Int, _ minSize: Int = 9) -> EinkFont {
        var size = size
        while size > minSize && EinkFonts.cond(size).width(s) > maxW { size -= 1 }
        return EinkFonts.cond(size)
    }

    static func clipPx(_ s: String, _ maxW: Int, _ kind: String = "px") -> String {
        if pxW(s, kind) <= maxW { return s }
        let n = max(0, maxW / pxW("x", kind) - 1)
        var cut = String(s.prefix(n))
        while cut.last == " " { cut.removeLast() }
        return cut + "."
    }

    /// Bitmap-font text; (x, y) is the top of the capitals. align l / c / r.
    @discardableResult
    static func ptext(_ d: inout EinkBitmap, _ x: Double, _ y: Double, _ s: String, _ kind: String = "px",
                      fill: Int = black, align: String = "l") -> Int {
        let w = pxW(s, kind)
        var x = x
        if align == "c" { x -= Double(w / 2) } else if align == "r" { x -= Double(w) }
        d.text(Double(Int(x)), Double(Int(y) - (capTop[kind] ?? 1)), s, EinkFonts.font(kind), fill, anchor: "la")
        return w
    }

    /// Big condensed-bold text with its baseline at y; returns the width.
    @discardableResult
    static func big(_ d: inout EinkBitmap, _ x: Double, _ y: Double, _ s: String, _ size: Int, _ maxW: Int,
                    fill: Int = black, anchor: String = "ls", minSize: Int = 12) -> Int {
        let f = fit(s, size, maxW, minSize)
        d.text(x, y, s, f, fill, anchor: anchor)
        return f.width(s)
    }

    static func hline(_ d: inout EinkBitmap, _ y: Int, _ w: Int = 1, _ x0: Int = 0, _ x1: Int = W) {
        d.rectangle(Double(x0), Double(y), Double(x1 - 1), Double(y + w - 1), fill: black)
    }

    static func cell(_ d: inout EinkBitmap, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, fill: Int = white) {
        d.roundedRect(x0, y0, x1, y1, radius: 4, fill: fill, outline: black)
    }

    static func rot(_ pts: [P], _ deg: Double, _ cx: Double, _ cy: Double, _ scale: Double = 1) -> [P] {
        let a = deg * .pi / 180
        let ca = cos(a), sa = sin(a)
        return pts.map { (cx + scale * ($0.0 * ca - $0.1 * sa), cy + scale * ($0.0 * sa + $0.1 * ca)) }
    }

    static let bayer = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    /// Sparse ordered-dither fill of a ring sector (screen degrees, 0 = up, clockwise).
    static func ditherSector(_ d: inout EinkBitmap, _ cx: Double, _ cy: Double, _ r0: Double, _ r1: Double,
                             _ a0: Double, _ a1: Double, density: (Double) -> Int = { _ in 2 }, fill: Int = black) {
        var span = pyMod(a1 - a0, 360)
        if span == 0 { span = 360 }
        for y in Int(cy - r1)...(Int(cy + r1)) {
            for x in Int(cx - r1)...(Int(cx + r1)) {
                let dx = Double(x) - cx, dy = Double(y) - cy
                let rr = hypot(dx, dy)
                if rr < r0 || rr > r1 { continue }
                let a = pyMod(atan2(dx, -dy) * 180 / .pi - a0, 360)
                if a > span { continue }
                if bayer[((y % 4) + 4) % 4][((x % 4) + 4) % 4] < density(a / span) { d.set(x, y, fill) }
            }
        }
    }

    static func dottedCircle(_ d: inout EinkBitmap, _ cx: Double, _ cy: Double, _ r: Double, _ step: Double = 3,
                             fill: Int = black) {
        let n = max(8, Int(2 * .pi * r / step))
        for k in 0..<n {
            let t = 2 * Double.pi * Double(k) / Double(n)
            d.point(Double(pyRound(cx + r * sin(t))), Double(pyRound(cy - r * cos(t))), fill)
        }
    }

    // MARK: icons

    static func batteryIcon(_ d: inout EinkBitmap, _ x: Double, _ y: Double, _ pct: Int?, _ charging: Bool, fill: Int = white) {
        d.rectangle(x, y, x + 12, y + 8, outline: fill)
        d.rectangle(x + 13, y + 3, x + 14, y + 5, fill: fill)
        if charging { d.icon("bolt", x + 4, y + 1, fill); return }
        guard let pct else { d.point(x + 5, y + 4, fill); d.point(x + 7, y + 4, fill); return }
        let segs = Int(ceil(Double(max(0, min(100, pct))) / 25))
        for i in 0..<segs {
            let o = Double(i * 2 + i)
            d.rectangle(x + 2 + o, y + 2, x + 3 + o, y + 6, fill: fill)
        }
    }

    static func turnIcon(_ d: inout EinkBitmap, _ x: Double, _ y: Double, _ s: Double, _ direction: String?, fill: Int = black) {
        var dname = (direction ?? "straight").lowercased()
        let known = ["right", "left", "sharp-right", "sharp-left", "slight-right", "slight-left", "uturn", "u-turn",
                     "arrive", "straight"]
        if !known.contains(dname) { dname = "straight" }
        if s <= 12 {
            d.icon("turn_" + dname, x + Double(floorDiv(Int(s) - 11, 2)), y + Double(floorDiv(Int(s) - 11, 2)), fill)
            return
        }
        let w = Double(max(3, pyRound(s / 6)))
        let head = Double(max(6, pyRound(s * 0.42)))
        let wi = Int(w)
        if ["right", "left", "sharp-right", "sharp-left"].contains(dname) {
            let sign: Double = dname.contains("right") ? 1 : -1
            let sx = x + (sign > 0 ? s * 0.3 : s * 0.7)
            let ty = y + s * 0.38
            let tip = sign > 0 ? x + s : x
            d.rectangle(sx - w / 2, ty - w / 2, sx + w / 2 - 1, y + s - 1, fill: fill)
            let a = sx - w / 2, b = tip - sign * head * 0.8
            d.rectangle(min(a, b), ty - w / 2, max(a, b), ty + w / 2 - 1, fill: fill)
            d.polygon([(tip, ty), (tip - sign * head, ty - head * 0.75), (tip - sign * head, ty + head * 0.75)], fill: fill)
        } else if dname == "slight-right" || dname == "slight-left" {
            let sign: Double = dname.contains("right") ? 1 : -1
            let bx = x + s / 2 - sign * s * 0.18
            d.line([(bx, y + s), (bx, y + s * 0.62)], fill, width: wi)
            let tip = (x + s / 2 + sign * s * 0.42, y + s * 0.04)
            d.line([(bx, y + s * 0.62), (tip.0 - sign * head * 0.45, tip.1 + head * 0.45)], fill, width: wi, curve: true)
            let pts = rot([(0, 0), (-head * 0.75, head), (head * 0.75, head)], sign * 45, 0, 0)
            d.polygon(pts.map { (tip.0 + $0.0, tip.1 + $0.1) }, fill: fill)
        } else if dname == "uturn" || dname == "u-turn" {
            let r = s * 0.26
            let lx = x + s * 0.72, rx = x + s * 0.22
            let top = y + s * 0.12
            d.line([(lx, y + s), (lx, top + r)], fill, width: wi)
            d.arc(rx - w / 2, top - w / 2, lx + w / 2, top + 2 * r, 180, 360, fill, width: wi)
            d.line([(rx, top + r), (rx, y + s - head)], fill, width: wi)
            d.polygon([(rx, y + s), (rx - head * 0.75, y + s - head), (rx + head * 0.75, y + s - head)], fill: fill)
        } else if dname == "arrive" {
            let pole = x + s * 0.22
            d.rectangle(pole, y + 1, pole + w - 1, y + s - 1, fill: fill)
            d.polygon([(pole + w, y + 1), (x + s - 1, y + s * 0.25), (pole + w, y + s * 0.5)], fill: fill)
            d.rectangle(pole - w, y + s - w, pole + 2 * w, y + s - 1, fill: fill)
        } else {
            let cx = x + s / 2
            d.rectangle(cx - w / 2, y + head - 1, cx + w / 2 - 1, y + s - 1, fill: fill)
            d.polygon([(cx, y), (cx - head * 0.75, y + head), (cx + head * 0.75, y + head)], fill: fill)
        }
    }

    @discardableResult
    static func bandGlyph(_ d: inout EinkBitmap, _ key: String, _ x: Double, _ y: Double, fill: Int = black) -> Int {
        if key == "ble" { d.icon("bt", x, y - 2, fill); return 7 }
        d.icon("wifi_s", x, y, fill)
        return 9
    }

    // MARK: formatting

    static func fmtDist(_ m: Double?, _ units: String = "km") -> String {
        guard let m else { return "--" }
        if units == "mi" {
            let ft = m * 3.28084
            return ft < 1000 ? "\(pyRound(ft / 10) * 10)ft" : String(format: "%.1fmi", m / 1609.344)
        }
        if m < 1000 { return "\(m >= 100 ? pyRound(m / 10) * 10 : pyRound(m))m" }
        return String(format: "%.1fkm", m / 1000)
    }

    static func fmtDuration(_ s: Double?) -> String {
        guard let s else { return "--" }
        let t = Int(s)
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func fmtPace(_ secPerKm: Double?, _ units: String = "km") -> String {
        guard let v = secPerKm, v > 0, v <= 3600 else { return "--" }
        let p = v * (units == "mi" ? 1.609344 : 1)
        return String(format: "%d'%02d\"", Int(p) / 60, Int(p) % 60)
    }

    static let points8 = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    static func compassPoint(_ deg: Double) -> String { points8[Int(floor((pyMod(deg, 360) + 22.5) / 45)) % 8] }

    static func fmtHeading(_ h: Double?) -> String {
        guard let h else { return "---°" }
        return "\(((pyRound(h) % 360) + 360) % 360)° \(compassPoint(h))"
    }

    static func formatDDM(_ value: Double?, isLat: Bool) -> String {
        guard let value else { return "--" }
        let hemi = isLat ? (value >= 0 ? "N" : "S") : (value >= 0 ? "E" : "W")
        let v = abs(value)
        var deg = Int(v)
        var minutes = (v - Double(deg)) * 60
        if (minutes * 1000).rounded(.toNearestOrEven) / 1000 >= 60 { deg += 1; minutes = 0 }
        return isLat ? String(format: "%@ %02d°%06.3f'", hemi, deg, minutes)
                     : String(format: "%@%03d°%06.3f'", hemi, deg, minutes)
    }

    /// '120m' -> ('120', 'm'), '1.2km' -> ('1.2', 'km'), '--' -> ('--', '').
    static func splitUnit(_ s: String) -> (String, String) {
        let chars = Array(s)
        var i = chars.count
        while i > 0 && chars[i - 1].isLetter { i -= 1 }
        return (String(chars[..<i]), String(chars[i...]))
    }

    static func toLocalM(_ origin: EinkModel.LatLon, _ p: EinkModel.LatLon) -> (Double, Double) {
        let k = cos(origin.lat * .pi / 180)
        return ((p.lon - origin.lon) * .pi / 180 * earthR * k, (p.lat - origin.lat) * .pi / 180 * earthR)
    }

    // MARK: header

    static func drawHeader(_ d: inout EinkBitmap, _ m: EinkModel, _ page: String?) {
        d.rectangle(0, 0, Double(W - 1), Double(headerH - 1), fill: black)
        ptext(&d, 2, 3, m.clock, fill: white)
        d.icon("sat", 36, 2, white)
        let n = (m.fix >= 2 || m.satsUsed != 0) ? String(m.satsUsed) : "-"
        ptext(&d, 47, 3, n, fill: white)
        d.icon("phone", 62, 2, white)
        if m.phone { d.icon("waves", 69, 2, white) } else { d.icon("x5", 69, 6, white) }
        let pct = m.battery.map(String.init) ?? "--"
        let pw = ptext(&d, Double(W - 2), 3, pct, fill: white, align: "r")
        let bx = W - 2 - pw - 17
        batteryIcon(&d, Double(bx), 2, m.battery, m.charging)
        if let page, let idx = pageOrder.firstIndex(of: page) {
            let x0 = 75 + max(0, floorDiv(bx - 75 - 19, 2))
            for i in 0..<pageOrder.count {
                let x = Double(x0 + i * 5)
                if i == idx { d.rectangle(x, 4, x + 3, 7, fill: white) } else { d.rectangle(x + 1, 5, x + 2, 6, fill: white) }
            }
        }
    }

    // MARK: compass

    static let sweepLead = 40.0, sweepSpan = 70.0

    static func pageCompass(_ d: inout EinkBitmap, _ m: EinkModel) {
        let cx = 61.0, cy = 71.0, r = 48.0
        let heading = m.heading
        let roseRot = -(heading ?? 0)
        if m.scanning {
            ditherSector(&d, cx, cy, 6, r - 6, sweepLead - sweepSpan, sweepLead,
                         density: { $0 < 0.45 ? 1 : ($0 < 0.8 ? 2 : 4) })
            let e = rot([(0, -(r - 6))], sweepLead, cx, cy)[0]
            d.line([(cx, cy), e], black)
        }
        d.ellipse(cx - r, cy - r, cx + r, cy + r, outline: black, width: 2)
        d.ellipse(cx - r + 4, cy - r + 4, cx + r - 4, cy + r - 4, outline: black)
        dottedCircle(&d, cx, cy, 20, 4)
        for k in 0..<36 {
            let a = Double(k * 10) + roseRot
            if k % 9 == 0 { continue }
            if k % 3 == 0 { d.line(rot([(0, -(r - 5)), (0, -(r - 12))], a, cx, cy), black, width: 2) }
            else { d.line(rot([(0, -(r - 5)), (0, -(r - 8))], a, cx, cy), black) }
        }
        let f = EinkFonts.cond(13), halo = EinkFonts.font("cond13s2")
        for (name, a) in [("N", 0.0), ("E", 90), ("S", 180), ("W", 270)] {
            let t = rot([(0, -(r - 13))], a + roseRot, cx, cy)[0]
            if name == "N" {
                d.ellipse(t.0 - 8, t.1 - 8, t.0 + 8, t.1 + 8, fill: white)
                d.ellipse(t.0 - 7, t.1 - 7, t.0 + 7, t.1 + 7, fill: black)
                d.text(t.0, t.1 + 1, "N", f, white, anchor: "mm")
            } else {
                d.text(t.0, t.1 + 1, name, halo, white, anchor: "mm")
                d.text(t.0, t.1 + 1, name, f, black, anchor: "mm")
            }
        }
        d.polygon([(54, 14), (68, 14), (61, 23)], fill: white)
        d.polygon([(55, 14), (67, 14), (61, 21)], fill: black)
        if let b = m.bearingToTurn {
            let a = b - (heading ?? 0)
            d.polygon(rot([(0, -41), (13, -3), (0, -9), (-13, -3)], a, cx, cy), fill: white)
            d.line(rot([(0, -10), (0, 23)], a, cx, cy), white, width: 7)
            d.polygon(rot([(0, -37), (10, -6), (0, -13), (-10, -6)], a, cx, cy), fill: black)
            d.line(rot([(0, -12), (0, 21)], a, cx, cy), black, width: 3)
            let t = rot([(0, 21)], a, cx, cy)[0]
            d.ellipse(t.0 - 3, t.1 - 3, t.0 + 3, t.1 + 3, fill: white, outline: black)
        }
        d.ellipse(cx - 4, cy - 4, cx + 4, cy + 4, fill: black)
        d.point(cx, cy, white)
        if heading == nil {
            d.rectangle(cx - 20, cy + 9, cx + 20, cy + 20, fill: white)
            ptext(&d, cx, cy + 11, "NO HDG", align: "c")
        }

        d.roundedRect(3, 124, Double(W - 4), 147, radius: 11, fill: black)
        big(&d, 61, 144, fmtHeading(heading), 23, 100, fill: white, anchor: "ms")

        ptext(&d, 4, 153, "POSITION")
        if m.hasFix {
            ptext(&d, Double(W - 4), 153, "±\(pyRound(m.acc ?? 0))m", align: "r")
            ptext(&d, 4, 165, formatDDM(m.lat, isLat: true), "px8")
            ptext(&d, 4, 179, formatDDM(m.lon, isLat: false), "px8")
        } else {
            d.icon("warn", 14, 170, black)
            big(&d, 32, 182, "NO FIX", 18, 80)
        }
        cell(&d, 1, 196, 59, Double(H - 2))
        cell(&d, 62, 196, Double(W - 2), Double(H - 2))
        ptext(&d, 5, 200, "TO TURN")
        ptext(&d, 66, 200, "NETS")
        if let dist = m.distToTurn {
            let (num, unit) = splitUnit(fmtDist(dist, m.units))
            let w = big(&d, 5, 230, num, 22, 50 - pxW(unit))
            ptext(&d, Double(6 + w), 222, unit)
            turnIcon(&d, 4, 235, 11, m.turnDir)
            ptext(&d, 17, 237, clipPx(m.turnStreet, 40))
        } else {
            big(&d, 5, 230, "--", 22, 50)
            ptext(&d, 5, 237, "no route")
        }
        big(&d, 66, 230, String(m.netsTotal), 22, 50)
        if let n = m.newNets {
            ptext(&d, 66, 237, clipPx("+\(n) new", 52))
        } else {
            d.icon("wifi_s", 66, 237)
            ptext(&d, 77, 237, clipPx(String(m.wifiTotal), 40))
        }
    }

    // MARK: map

    static let mapTop = headerH + 1, mapBottom = 172

    static func patternLine(_ d: inout EinkBitmap, _ pts: [P], _ on: Double, _ off: Double, _ width: Int,
                            phase: Double = 0, fill: Int = black) {
        let period = on + off
        var t = phase
        guard pts.count >= 2 else { return }
        for i in 0..<(pts.count - 1) {
            let (x0, y0) = pts[i], (x1, y1) = pts[i + 1]
            let seg = hypot(x1 - x0, y1 - y0)
            if seg < 1e-6 { continue }
            var s = 0.0
            while s < seg {
                let pos = pyMod(t, period)
                var run: Double
                if pos < on {
                    run = min(on - pos, seg - s)
                    let a = s / seg, b = (s + run) / seg
                    let p0 = (x0 + (x1 - x0) * a, y0 + (y1 - y0) * a)
                    let p1 = (x0 + (x1 - x0) * b, y0 + (y1 - y0) * b)
                    if run < 0.6 { d.point(p0.0, p0.1, fill) } else { d.line([p0, p1], fill, width: width) }
                } else {
                    run = min(period - pos, seg - s)
                }
                s += run
                t += run
            }
        }
    }

    static func arrowheads(_ d: inout EinkBitmap, _ pts: [P], every: Double = 34, size: Double = 5) {
        var t = every * 0.6
        guard pts.count >= 2 else { return }
        for i in 0..<(pts.count - 1) {
            let (x0, y0) = pts[i], (x1, y1) = pts[i + 1]
            let seg = hypot(x1 - x0, y1 - y0)
            if seg < 1e-6 { continue }
            let ux = (x1 - x0) / seg, uy = (y1 - y0) / seg
            while t <= seg {
                let px = x0 + ux * t, py = y0 + uy * t
                let a = atan2(ux, -uy) * 180 / .pi
                d.polygon(rot([(0, -size - 1.5), (size + 1.5, size + 1), (-size - 1.5, size + 1)], a, px, py), fill: white)
                d.polygon(rot([(0, -size), (size, size - 0.5), (0, size / 2.5), (-size, size - 0.5)], a, px, py), fill: black)
                t += every
            }
            t -= seg
        }
    }

    static func niceScale(_ mPerPx: Double) -> Int {
        for v in [20, 50, 100, 200, 500, 1000, 2000] where Double(v) / mPerPx >= 25 { return v }
        return 5000
    }

    static func jitter(_ key: Int, _ n: Int = 6) -> (Int, Int) {
        let a = pyMod(Double(key) * 137.508, 360)
        let rr = Double(3 + (key * 7) % n)
        return (pyRound(rr * sin(a * .pi / 180)), pyRound(-rr * cos(a * .pi / 180)))
    }

    static func pageMap(_ d: inout EinkBitmap, _ m: EinkModel) {
        let mw = W, mh = mapBottom - mapTop
        let center: EinkModel.LatLon? = m.hasFix ? (m.lat!, m.lon!) : m.lastPos
        if let center {
            var md = EinkBitmap(width: mw, height: mh)
            let pcx = Double(mw) / 2, pcy = Double(mh) * 0.5
            func proj(_ ll: EinkModel.LatLon) -> P {
                let (e, n) = toLocalM(center, ll)
                return (pcx + e / m.mapMPerPx, pcy - n / m.mapMPerPx)
            }
            for line in m.fresh where line.count >= 2 { patternLine(&md, line.map(proj), 2, 3, 1) }
            for line in m.scanned where line.count >= 2 { md.line(line.map(proj), black, width: 5, curve: true) }
            if m.track.count >= 2 { md.line(m.track.map(proj), black, width: 5, curve: true) }
            if m.routePoints.count >= 2 {
                let pts = m.routePoints.map(proj)
                md.line(pts, white, width: 7, curve: true)
                patternLine(&md, pts, 6, 3, 3)
                arrowheads(&md, pts)
            }
            if let tp = m.turnPos {
                let t = proj(tp)
                md.ellipse(t.0 - 5, t.1 - 5, t.0 + 5, t.1 + 5, fill: white, outline: black, width: 2)
                md.ellipse(t.0 - 1, t.1 - 1, t.0 + 1, t.1 + 1, fill: black)
            }
            let cx = Double(mw) / 2, cy = Double(mh) / 2
            for (i, (ll, isNew)) in m.recentNets.suffix(40).enumerated() {
                let p = proj(ll)
                let j = jitter(i + 1)
                let x = Double(pyRound(p.0 + Double(j.0))), y = Double(pyRound(p.1 + Double(j.1)))
                md.ellipse(x - 3, y - 3, x + 3, y + 3, fill: white)
                if isNew { md.ellipse(x - 2, y - 2, x + 2, y + 2, outline: black) }
                else { md.ellipse(x - 2, y - 2, x + 2, y + 2, fill: black) }
            }
            if let h = m.heading { ditherSector(&md, cx, cy, 11, 30, h - 24, h + 24) }
            md.ellipse(cx - 10, cy - 10, cx + 10, cy + 10, fill: white, outline: black)
            if let h = m.heading {
                md.polygon(rot([(0, -8), (6, 6), (0, 2), (-6, 6)], h, cx, cy), fill: black)
            } else {
                md.ellipse(cx - 4, cy - 4, cx + 4, cy + 4, fill: black)
            }
            if !m.hasFix {
                md.roundedRect(Double(mw) / 2 - 30, 5, Double(mw) / 2 + 30, 20, radius: 7, fill: black)
                md.icon("warn", Double(mw) / 2 - 25, 8, white)
                ptext(&md, Double(mw) / 2 + 6, 9, "NO FIX", fill: white, align: "c")
            }
            d.paste(md, x: 0, y: mapTop)
        } else {
            let mid = Double((mapTop + mapBottom) / 2)
            for rr in [14.0, 28, 42] { dottedCircle(&d, 61, mid - 4, rr, 4) }
            d.icon("sat", 57, mid - 9, black)
            d.roundedRect(61 - 34, mid + 12, 61 + 34, mid + 30, radius: 8, fill: black)
            big(&d, 61, mid + 27, "NO FIX", 15, 60, fill: white, anchor: "ms")
            d.rectangle(61 - 48, mid + 34, 61 + 48, mid + 45, fill: white)
            ptext(&d, 61, mid + 36, "waiting for GPS", align: "c")
        }
        let top = Double(mapTop)
        d.roundedRect(1, top + 1, 15, top + 24, radius: 3, fill: white, outline: black)
        let nx = 8.0, ny = top + 3
        d.polygon([(nx, ny), (nx - 4, ny + 10), (nx, ny + 8)], fill: black)
        d.polygon([(nx, ny), (nx + 4, ny + 10), (nx, ny + 8)], outline: black)
        ptext(&d, nx - 2, top + 15, "N", "px")
        let sv = niceScale(m.mapMPerPx)
        var px = pyRound(Double(sv) / m.mapMPerPx)
        px -= px % 4
        let x1 = W - 5, x0 = x1 - px
        let sl = sv < 1000 ? "\(sv)m" : "\(sv / 1000)km"
        let mb = Double(mapBottom)
        d.roundedRect(Double(x0 - 4), mb - 21, Double(x1 + 3), mb - 2, radius: 3, fill: white, outline: black)
        ptext(&d, Double(floorDiv(x0 + x1, 2) + 1), mb - 18, sl, align: "c")
        let by = mb - 7
        d.rectangle(Double(x0), by, Double(x1), by + 2, outline: black)
        let q = px / 4
        for i in [0, 2] { d.rectangle(Double(x0 + i * q), by, Double(x0 + (i + 1) * q), by + 2, fill: black) }
        for xx in [x0, x0 + 2 * q, x1] { d.line([(Double(xx), by - 2), (Double(xx), by + 2)], black) }

        hline(&d, mapBottom, 2)
        d.roundedRect(2, 177, 37, 212, radius: 5, fill: black)
        if let dist = m.distToTurn {
            turnIcon(&d, 6, 181, 27, m.turnDir, fill: white)
            ptext(&d, 42, 177, "NEXT TURN")
            let (num, unit) = splitUnit(fmtDist(dist, m.units))
            let w = big(&d, 42, 203, num, 21, 66 - pxW(unit))
            ptext(&d, Double(44 + w), 195, unit)
            ptext(&d, 42, 205, clipPx(m.turnStreet, W - 44))
        } else {
            d.icon("flag", 16, 189, white)
            ptext(&d, 42, 177, "NEXT TURN")
            big(&d, 42, 201, "no route", 15, 76)
            ptext(&d, 42, 205, "plan on phone")
        }
        cell(&d, 1, 217, 59, Double(H - 2))
        cell(&d, 62, 217, Double(W - 2), Double(H - 2))
        ptext(&d, 5, 221, "FRESH")
        ptext(&d, 66, 221, "NETS")
        let fs = m.freshPct.map { "\(pyRound($0 * 100))%" } ?? "--"
        big(&d, 5, 245, fs, 18, 50)
        big(&d, 66, 245, String(m.netsTotal), 18, 50)
    }

    // MARK: trip

    static func tripField(_ key: String, _ m: EinkModel) -> (String, String, String) {
        let km = m.units != "mi"
        switch key {
        case "dist": return ("DISTANCE", String(format: "%.2f", m.distM / (km ? 1000 : 1609.344)), km ? "km" : "mi")
        case "time": return ("TIME", fmtDuration(m.movingS), "")
        case "pace": return ("PACE /\(km ? "km" : "mi")", fmtPace(m.paceSPerKm, m.units), "")
        case "hr": return ("HEART", m.hr.map(String.init) ?? "--", m.hr != nil ? "bpm" : "")
        case "elev":
            guard let alt = m.alt, m.hasFix else { return ("ELEVATION", "--", "") }
            return ("ELEVATION", km ? "\(pyRound(alt))m" : "\(pyRound(alt * 3.28084))ft", "")
        case "heading": return ("HEADING", m.heading.map { "\(((pyRound($0) % 360) + 360) % 360)°" } ?? "---", "")
        case "wifi": return ("WIFI", String(m.wifiTotal), "")
        case "ble": return ("BLE", String(m.counts["ble"] ?? 0), "")
        case "new": return ("NEW", m.newNets.map { "+\($0)" } ?? "--", "")
        case "fresh": return ("FRESH", m.freshPct.map { "\(pyRound($0 * 100))%" } ?? "--", "")
        case "speed":
            guard let sp = m.speed else { return ("SPEED", "--", "") }
            return ("SPEED", String(format: "%.1f", sp * (km ? 3.6 : 2.23694)), km ? "km/h" : "mph")
        case "sats": return ("SATS", String(m.satsUsed), "")
        case "bat": return ("BATTERY", m.battery.map { "\($0)%" } ?? "--", "")
        case "acc":
            guard let a = m.acc, m.hasFix else { return ("ACCURACY", "--", "") }
            return ("ACCURACY", "±\(pyRound(a))m", "")
        case "rows": return ("LOG ROWS", String(m.rows), "")
        case "clock": return ("CLOCK", m.clock, "")
        case "nets": return ("NETS", String(m.netsTotal), "")
        case "2.4", "5", "6": return ("\(key) GHZ", String(m.counts[key] ?? 0), "")
        default: return (String(key.uppercased().prefix(9)), "--", "")
        }
    }

    static let tripIcons = ["wifi": "wifi_s", "2.4": "wifi_s", "5": "wifi_s", "6": "wifi_s", "ble": "bt", "sats": "sat",
                            "hr": "heart", "time": "clock", "new": "wifi_s", "nets": "wifi_s"]
    static let shortLabels = ["ELEVATION": "ELEV"]

    static func valueUnit(_ val: String, _ unit: String) -> (String, String) {
        guard unit.isEmpty, let first = val.first, "+-±0123456789".contains(first) else { return (val, unit) }
        let (num, u) = splitUnit(val)
        if !u.isEmpty && !num.isEmpty { return (num, u) }
        return (val, unit)
    }

    static func pageTrip(_ d: inout EinkBitmap, _ m: EinkModel) {
        let fields = Array((m.fields + Array(repeating: "nets", count: 10)).prefix(10))
        let top0 = headerH + 2, rh = 45, gap = 2
        for (i, key) in fields.enumerated() {
            let col = i % 2, row = i / 2
            let x0 = col == 0 ? 1 : 62
            let x1 = col == 0 ? 59 : W - 2
            let y0 = top0 + row * (rh + gap)
            let y1 = y0 + rh - 1
            cell(&d, Double(x0), Double(y0), Double(x1), Double(y1))
            var (lab, val, unit) = tripField(key, m)
            var lx = x0 + 4
            if ["2.4", "5", "6"].contains(key) {
                lab = pxW(key + " GHz") + 11 <= x1 - lx - 2 ? "\(key) GHz" : key + "G"
            }
            if let ic = tripIcons[key] {
                let (iw, ih) = EinkIcons.size(ic)
                d.icon(ic, Double(lx), Double(ih <= 8 ? y0 + 4 + (8 - ih) / 2 : y0 + 3), black)
                lx += iw + 3
            }
            if pxW(lab) > x1 - lx - 2 { lab = shortLabels[lab] ?? lab }
            ptext(&d, Double(lx), Double(y0 + 4), clipPx(lab, x1 - lx - 2))
            let (v, u) = valueUnit(val, unit)
            let avail = x1 - x0 - 8
            let uw = u.isEmpty ? 0 : pxW(u) + 2
            var f = fit(v, 26, avail - uw, 13)
            if f.width(v) + uw > avail {
                f = fit(v, 26, avail, 13)
                d.text(Double(x0 + 4), Double(y0 + 36), v, f, black, anchor: "ls")
                if !u.isEmpty { ptext(&d, Double(x1 - 3), Double(y0 + 36), u, align: "r") }
            } else {
                d.text(Double(x0 + 4), Double(y0 + 36), v, f, black, anchor: "ls")
                if !u.isEmpty { ptext(&d, Double(x0 + 5 + f.width(v)), Double(y0 + 28), u) }
            }
        }
    }

    // MARK: satellites

    static func pageSats(_ d: inout EinkBitmap, _ m: EinkModel) {
        let cx = 61.0, cy = 67.0, r = 48.0
        d.ellipse(cx - r, cy - r, cx + r, cy + r, outline: black, width: 2)
        dottedCircle(&d, cx, cy, 32, 3)
        dottedCircle(&d, cx, cy, 16, 3)
        for k in stride(from: -Int(r) + 3, to: Int(r) - 2, by: 3) {
            d.point(cx + Double(k), cy, black)
            d.point(cx, cy + Double(k), black)
        }
        for k in 0..<12 { d.line(rot([(0, -r), (0, -r + 4)], Double(k * 30), cx, cy), black) }
        for (s, a) in [("N", 0.0), ("E", 90), ("S", 180), ("W", 270)] {
            let t = rot([(0, -r + 8)], a, cx, cy)[0]
            d.rectangle(t.0 - 4, t.1 - 5, t.0 + 4, t.1 + 4, fill: white)
            ptext(&d, t.0 - 2, t.1 - 4, s, "px")
        }
        let f5 = EinkFonts.font("px5")
        for s in m.sats {
            let rr = r * (90 - max(0, min(90, s.el))) / 90
            let x = Double(pyRound(cx + rr * sin(s.az * .pi / 180)))
            let y = Double(pyRound(cy - rr * cos(s.az * .pi / 180)))
            let prn: Int? = (s.prn.map { $0 > 0 && $0 < 100 } ?? false) ? s.prn : nil
            let rad: Double = prn != nil ? 6 : 4
            d.ellipse(x - rad - 1, y - rad - 1, x + rad + 1, y + rad + 1, fill: white)
            if s.used { d.ellipse(x - rad, y - rad, x + rad, y + rad, fill: black) }
            else { d.ellipse(x - rad, y - rad, x + rad, y + rad, fill: white, outline: black) }
            if let prn {
                let t = String(prn)
                let tw = t.count * 5 - 1
                d.text(x - Double(tw / 2), y - 4, t, f5, s.used ? white : black, anchor: "la")
            }
        }
        let line = m.hasFix
            ? "\(m.fix >= 3 ? 3 : 2)D FIX ±\(pyRound(m.acc ?? 0))m·\(m.satsUsed)/\(m.sats.count)"
            : "NO FIX · \(m.satsUsed)/\(m.sats.count) SATS"
        d.roundedRect(2, 119, Double(W - 3), 131, radius: 6, fill: black)
        ptext(&d, 61, 121, clipPx(line, W - 10), fill: white, align: "c")

        ptext(&d, 4, 136, "LAST SCAN")
        ptext(&d, Double(W - 4), 136, "NETS", align: "r")
        let rows = [("2.4", "2.4"), ("5", "5"), ("6", "6"), ("", "ble")]
        let peak = max(1, rows.map { m.lastScan[$0.1] ?? 0 }.max() ?? 1)
        let nseg = 12, segW = 4
        for (i, (name, key)) in rows.enumerated() {
            let y = 149 + i * 17
            let n = m.lastScan[key] ?? 0
            bandGlyph(&d, key, 3, Double(y + 1))
            if !name.isEmpty { ptext(&d, 14, Double(y + 1), name) } else { ptext(&d, 12, Double(y + 1), "BLE") }
            let lit = n == 0 ? 0 : max(1, pyRound(Double(nseg) * Double(n) / Double(peak)))
            let mx = 34
            for k in 0..<nseg {
                let sx = Double(mx + k * (segW + 1))
                if k < lit { d.rectangle(sx, Double(y), sx + Double(segW - 1), Double(y + 8), fill: black) }
                else { d.rectangle(sx, Double(y + 7), sx + Double(segW - 1), Double(y + 8), fill: black) }
            }
            ptext(&d, Double(W - 3), Double(y), clipPx(String(n), 24, "px8"), "px8", align: "r")
        }
        hline(&d, 220, 2)
        let chips = [("antenna", "6E", m.adapterOK), ("phone", "PHONE", m.phone), ("log", "LOG", m.logOK)]
        var x = 2
        let y0 = 227, y1 = 244
        for (ic, name, ok) in chips {
            let (iw, ih) = EinkIcons.size(ic)
            let w = 4 + iw + 3 + pxW(name) + 4
            let fg = ok ? white : black
            if ok { d.roundedRect(Double(x), Double(y0), Double(x + w - 1), Double(y1), radius: 4, fill: black) }
            else { d.roundedRect(Double(x), Double(y0), Double(x + w - 1), Double(y1), radius: 4, outline: black) }
            if ok { d.icon(ic, Double(x + 4), Double(y0 + (y1 - y0 + 1 - ih) / 2), fg) }
            else { d.icon("cross", Double(x + 4 + (iw - 6) / 2), Double(y0 + 6), fg) }
            ptext(&d, Double(x + 4 + iw + 3), Double(y0 + 5), name, fill: fg)
            x += w + 3
        }
    }

    // MARK: logo and splash

    static func runner(_ d: inout EinkBitmap, _ cx: Double, _ cy: Double, _ s: Double, _ fill: Int) {
        func P(_ x: Double, _ y: Double) -> (Double, Double) { (cx + x * s, cy + y * s) }
        let w = max(2, pyRound(4.2 * s))
        let h0 = P(1.5, -17.5), h1 = P(8.5, -10.5)
        d.ellipse(h0.0, h0.1, h1.0, h1.1, fill: fill)
        d.line([P(1, -8), P(-3, 4)], fill, width: w + 1, curve: true)
        d.line([P(-9, -2), P(-4, -8), P(1, -8), P(6, -2), P(11, -3)], fill, width: w, curve: true)
        d.line([P(-3, 4), P(5, 8), P(1, 16)], fill, width: w, curve: true)
        d.line([P(-3, 4), P(-7, 12), P(-15, 15)], fill, width: w, curve: true)
    }

    static func drawLogo(_ d: inout EinkBitmap, _ cx: Double, _ cy: Double, _ r: Double) {
        d.ellipse(cx - r, cy - r, cx + r, cy + r, fill: black)
        let rw = max(2, Int(r) / 12)
        d.ellipse(cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3, outline: white, width: rw)
        for f in [0.62, 0.34] {
            let rr = r * f
            d.ellipse(cx - rr, cy - rr, cx + rr, cy + rr, outline: white)
        }
        for k in stride(from: -Int(r) + 6, to: Int(r) - 5, by: 2) {
            d.point(cx + Double(k), cy, white)
            d.point(cx, cy + Double(k), white)
        }
        let lead = 58.0
        let rwd = Double(rw)
        ditherSector(&d, cx, cy, r * 0.12, r - 3 - rwd, lead - 55, lead, density: { $0 < 0.6 ? 2 : 4 }, fill: white)
        let e = rot([(0, -(r - 3 - rwd))], lead, cx, cy)[0]
        d.line([(cx, cy), e], white, width: max(1, Int(r) / 30))
        for ((bx, by), filled) in [((-0.6, -0.2), true), ((0.5, -0.66), true), ((0.6, 0.3), false), ((-0.3, 0.62), false)] {
            let x = cx + bx * r, y = cy + by * r
            let br = max(2, r * 0.08)
            if filled { d.ellipse(x - br, y - br, x + br, y + br, fill: white) }
            else { d.ellipse(x - br, y - br, x + br, y + br, outline: white, width: max(1, Int(floor(br / 2)))) }
        }
        d.ellipse(cx - r * 0.3, cy - r * 0.42, cx + r * 0.3, cy + r * 0.38, fill: black)
        runner(&d, cx, cy, r / 42, white)
    }

    static func renderSplash(version: String, flip: Bool = false) -> EinkBitmap {
        var d = EinkBitmap(width: W, height: H)
        drawLogo(&d, 61, 86, 52)
        big(&d, 61, 172, "WARWALKER", 21, 116, anchor: "ms")
        ptext(&d, 61, 179, "SCANNER", align: "c")
        hline(&d, 196, 1, 30, 92)
        if !version.isEmpty { ptext(&d, 61, 204, "v" + version, align: "c") }
        ptext(&d, 61, 228, "starting radios", align: "c")
        return flip ? d.rotated180() : d
    }

    // MARK: render

    /// One page ("compass", "map", "trip", "sats") as a 122 x 250 1-bit bitmap.
    static func render(_ m: EinkModel, page: String) -> EinkBitmap {
        var d = EinkBitmap(width: W, height: H)
        let p = pageOrder.contains(page) ? page : "compass"
        drawHeader(&d, m, p)
        switch p {
        case "map": pageMap(&d, m)
        case "trip": pageTrip(&d, m)
        case "sats": pageSats(&d, m)
        default: pageCompass(&d, m)
        }
        return m.flip ? d.rotated180() : d
    }
}
