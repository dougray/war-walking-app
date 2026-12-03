import Foundation
import CoreGraphics

/// A 1-bit canvas with the drawing primitives of Pillow's ImageDraw, ported so
/// the Mac preview puts down the same pixels as the Pi's renderer
/// (pi/warwalker_scanner/pages.py): integer Bresenham lines, Pillow's wide-line
/// quads and scanline polygons, its integer ellipse walker, rounded rectangles
/// built from pie slices + rectangles, and bitmap text from `EinkFonts`.
/// Nothing is anti-aliased. Colours are Pillow's mode "1" values: 0 = black (ink), 1 = white.
struct EinkBitmap {
    static let black = 0, white = 1

    let width: Int
    let height: Int
    private(set) var pixels: [UInt8]

    init(width: Int, height: Int, fill: Int = EinkBitmap.white) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: UInt8(fill), count: width * height)
    }

    subscript(x: Int, y: Int) -> Int { Int(pixels[y * width + x]) }

    // MARK: points and spans

    @inline(__always) mutating func set(_ x: Int, _ y: Int, _ c: Int) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        pixels[y * width + x] = UInt8(c)
    }

    /// Pillow truncates float coordinates toward zero.
    mutating func point(_ x: Double, _ y: Double, _ c: Int) { set(Int(x), Int(y), c) }

    mutating func points(_ pts: [(Double, Double)], _ c: Int) { for p in pts { point(p.0, p.1, c) } }

    mutating func hline(_ x0: Int, _ y: Int, _ x1: Int, _ c: Int) {
        guard y >= 0, y < height else { return }
        var a = x0, b = x1
        if a > b { swap(&a, &b) }
        a = max(a, 0); b = min(b, width - 1)
        guard a <= b else { return }
        for x in a...b { pixels[y * width + x] = UInt8(c) }
    }

    // MARK: rectangles

    mutating func rectangle(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double,
                            fill: Int? = nil, outline: Int? = nil, width w: Int = 1) {
        let ax = Int(x0), ay = Int(y0), bx = Int(x1), by = Int(y1)
        if let f = fill {
            guard ay <= by else { return }
            for y in ay...by { hline(ax, y, bx, f) }
        }
        if let o = outline, o != fill, w > 0 {
            for i in 0..<w {
                hline(ax, ay + i, bx, o)
                hline(ax, by - i, bx, o)
                // Pillow's side lines run from y0 + w down to y1 - w (only the first pixel when reversed)
                segment(bx - i, ay + w, bx - i, max(ay + w, by - w), o)
                segment(ax + i, ay + w, ax + i, max(ay + w, by - w), o)
            }
        }
    }

    // MARK: lines

    /// Pillow's `line()` for one integer segment (Bresenham; the end point of a
    /// sloped segment is not drawn, horizontal/vertical ones are inclusive).
    mutating func segment(_ x0i: Int, _ y0i: Int, _ x1: Int, _ y1: Int, _ c: Int) {
        var x0 = x0i, y0 = y0i
        var dx = x1 - x0, dy = y1 - y0
        let xs = dx < 0 ? -1 : 1, ys = dy < 0 ? -1 : 1
        dx = abs(dx); dy = abs(dy)
        if dx == 0 {
            for y in min(y0, y1)...max(y0, y1) { set(x0, y, c) }
        } else if dy == 0 {
            hline(x0, y0, x1, c)
        } else if dx > dy {
            let n = dx
            dy += dy
            var e = dy - dx
            dx += dx
            for _ in 0...n {
                set(x0, y0, c)
                if e >= 0 { y0 += ys; e -= dx }
                e += dy
                x0 += xs
            }
        } else {
            let n = dy
            dx += dx
            var e = dx - dy
            dy += dy
            for _ in 0...n {
                set(x0, y0, c)
                if e >= 0 { x0 += xs; e -= dy }
                e += dx
                y0 += ys
            }
        }
    }

    private static func roundUp(_ f: Double) -> Int { f >= 0 ? Int(floor(f + 0.5)) : -Int(floor(abs(f) + 0.5)) }
    private static func roundDown(_ f: Double) -> Int { f >= 0 ? Int(ceil(f - 0.5)) : -Int(ceil(abs(f) - 0.5)) }

    /// Pillow's ImagingDrawWideLine: a 4-vertex polygon around the segment.
    mutating func wideSegment(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ c: Int, _ w: Int) {
        let dx = Double(x1 - x0), dy = Double(y1 - y0)
        if dx == 0 && dy == 0 { set(x0, y0, c); return }
        let big = hypot(dx, dy)
        let small = Double(w - 1) / 2
        let rmax = Double(Self.roundUp(small)) / big, rmin = Double(Self.roundDown(small)) / big
        let dxmin = Self.roundDown(rmin * dy), dxmax = Self.roundDown(rmax * dy)
        let dymin = Self.roundDown(rmin * dx), dymax = Self.roundDown(rmax * dx)
        fillPolygonInt([(x0 - dxmin, y0 + dymax), (x1 - dxmin, y1 + dymax), (x1 + dxmax, y1 - dymin),
                        (x0 + dxmax, y0 - dymin)], c)
    }

    /// ImageDraw.line(xy, fill, width, joint).
    mutating func line(_ pts: [(Double, Double)], _ c: Int, width w: Int = 1, curve: Bool = false) {
        guard pts.count >= 2 else { if let p = pts.first { point(p.0, p.1, c) }; return }
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            if w <= 1 { segment(Int(a.0), Int(a.1), Int(b.0), Int(b.1), c) }
            else { wideSegment(Int(a.0), Int(a.1), Int(b.0), Int(b.1), c, w) }
        }
        if curve && w > 4 && pts.count > 2 {
            for i in 1..<(pts.count - 1) {
                let p = pts[i]
                func ang(_ s: (Double, Double), _ e: (Double, Double)) -> Double {
                    var a = atan2(e.0 - s.0, s.1 - e.1) * 180 / .pi
                    a = a.truncatingRemainder(dividingBy: 360); if a < 0 { a += 360 }
                    return a
                }
                let a0 = ang(pts[i - 1], p), a1 = ang(p, pts[i + 1])
                if a0 == a1 { continue }
                let flipped = (a1 > a0 && a1 - 180 > a0) || (a1 < a0 && a1 + 180 > a0)
                let (s, e) = flipped ? (a1 + 90, a0 + 90) : (a0 - 90, a1 - 90)
                let hw = Double(w) / 2
                pieslice(p.0 - hw + 1, p.1 - hw + 1, p.0 + hw - 1, p.1 + hw - 1, s - 90, e - 90, c)
            }
        }
    }

    // MARK: polygons

    private static func roundUpF(_ f: Float) -> Int { f >= 0 ? Int(floorf(f + 0.5)) : -Int(floorf(abs(f) + 0.5)) }
    private static func roundDownF(_ f: Float) -> Int { f >= 0 ? Int(ceilf(f - 0.5)) : -Int(ceilf(abs(f) - 0.5)) }

    /// Pillow's polygon_generic scanline fill over integer vertices.
    mutating func fillPolygonInt(_ v: [(Int, Int)], _ c: Int) {
        struct Edge { var x0, y0, xmin, xmax, ymin, ymax: Int; var dx: Float }
        guard v.count >= 2 else { return }
        var all: [Edge] = []
        func add(_ a: (Int, Int), _ b: (Int, Int)) {
            all.append(Edge(x0: a.0, y0: a.1, xmin: min(a.0, b.0), xmax: max(a.0, b.0), ymin: min(a.1, b.1),
                            ymax: max(a.1, b.1), dx: a.1 == b.1 ? 0 : Float(b.0 - a.0) / Float(b.1 - a.1)))
        }
        for i in 0..<(v.count - 1) { add(v[i], v[i + 1]) }
        if v.last! != v.first! { add(v.last!, v.first!) }
        var ymin = height - 1, ymax = 0
        var edges: [Edge] = []
        for e in all {
            ymin = min(ymin, e.ymin); ymax = max(ymax, e.ymax)
            if e.ymin == e.ymax { hline(e.xmin, e.ymin, e.xmax, c); continue }
            edges.append(e)
        }
        ymin = max(ymin, 0); ymax = min(ymax, height)
        var y = ymin
        while y <= ymax {
            var xx = [Float](repeating: 0, count: edges.count * 2)
            var j = 0
            for i in 0..<edges.count {
                let cur = edges[i]
                guard y >= cur.ymin && y <= cur.ymax else { continue }
                xx[j] = Float(y - cur.y0) * cur.dx + Float(cur.x0)
                j += 1
                if y == cur.ymax && y < ymax {
                    xx[j] = xx[j - 1]  // needed to draw consistent polygons
                    j += 1
                } else if cur.dx != 0 && j % 2 == 1 && xx[j - 1].rounded() == xx[j - 1] {
                    // connect discontiguous corners
                    for k in 0..<i {
                        let other = edges[k]
                        if (cur.dx > 0 && other.dx <= 0) || (cur.dx < 0 && other.dx >= 0) { continue }
                        if xx[j - 1] == Float(y - other.y0) * other.dx + Float(other.x0) {
                            let off = y == ymax ? -1 : 1
                            let adj = Float(y + off - cur.y0) * cur.dx + Float(cur.x0)
                            let adjO = Float(y + off - other.y0) * other.dx + Float(other.x0)
                            if y == cur.ymax {
                                xx[k] = cur.dx > 0 ? max(adj, adjO) + 1 : min(adj, adjO) - 1
                            } else {
                                xx[k] = cur.dx > 0 ? min(adj, adjO) : max(adj, adjO) + 1
                            }
                            break
                        }
                    }
                }
            }
            xx = Array(xx[0..<j])
            xx.sort()
            var i = 1
            while i < xx.count {
                let xe = Self.roundDownF(xx[i])
                let xs = Self.roundUpF(xx[i - 1])
                if xe >= xs { hline(xs, y, xe, c) }
                i += 2
            }
            y += 1
        }
    }

    static func vertex(_ f: Double) -> Int { Int(f) }

    /// ImageDraw.polygon over float vertices (made whole the way Pillow does).
    mutating func polygon(_ pts: [(Double, Double)], fill: Int? = nil, outline: Int? = nil) {
        let v = pts.map { (Self.vertex($0.0), Self.vertex($0.1)) }
        if let f = fill { fillPolygonInt(v, f) }
        if let o = outline, o != fill {
            for i in 0..<v.count {
                let a = v[i], b = v[(i + 1) % v.count]
                segment(a.0, a.1, b.0, b.1, o)
            }
        }
    }

    // MARK: ellipses (Pillow's integer ellipse walker)

    private struct Quarter {
        var a = 0, b = 0, cx = 0, cy = 0, ex = 0, ey = 0
        var a2: Int64 = 0, b2: Int64 = 0, a2b2: Int64 = 0
        var finished = false
        init(_ a: Int, _ b: Int) {
            if a < 0 || b < 0 { finished = true; return }
            self.a = a; self.b = b; cx = a; cy = b % 2; ex = a % 2; ey = b
            a2 = Int64(a) * Int64(a); b2 = Int64(b) * Int64(b); a2b2 = a2 * b2
        }
        func delta(_ x: Int, _ y: Int) -> Int64 { abs(a2 * Int64(y) * Int64(y) + b2 * Int64(x) * Int64(x) - a2b2) }
        mutating func next() -> (Int, Int)? {
            if finished { return nil }
            let r = (cx, cy)
            if cx == ex && cy == ey { finished = true } else {
                var nx = cx, ny = cy + 2
                var nd = delta(nx, ny)
                if nx > 1 {
                    var d = delta(cx - 2, cy + 2)
                    if nd > d { nx = cx - 2; ny = cy + 2; nd = d }
                    d = delta(cx - 2, cy)
                    if nd > d { nx = cx - 2; ny = cy }
                }
                cx = nx; cy = ny
            }
            return r
        }
    }

    /// Spans (x0, y, x1) in doubled coordinates relative to the centre.
    private static func ellipseSpans(_ a: Int, _ b: Int, _ w: Int) -> [(Int, Int, Int)] {
        var out: [(Int, Int, Int)] = []
        var so = Quarter(a, b)
        let leftmost = a % 2
        guard w >= 1, let first = so.next() else { return out }
        var pr = first.0, py = first.1
        var si = Quarter(a - 2 * (w - 1), b - 2 * (w - 1))
        var pl = leftmost
        var finished = false
        while !finished {
            let y = py
            var l = pl
            let r = pr
            var nxt: (Int, Int)?
            repeat { nxt = so.next() } while nxt != nil && nxt!.1 <= y
            if let n = nxt { pr = n.0; py = n.1 } else { finished = true }
            var ni: (Int, Int)?
            while true {
                ni = si.next()
                guard let n = ni, n.1 <= y else { break }
                l = n.0
            }
            pl = ni == nil ? leftmost : ni!.0
            if (l > 0 || l < r) && y > 0 { out.append((l == 0 ? 2 : l, y, r)) }
            if y > 0 { out.append((-r, y, -l)) }
            if l > 0 || l < r { out.append((l == 0 ? 2 : l, -y, r)) }
            out.append((-r, -y, -l))
        }
        return out
    }

    private mutating func ellipseRaw(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ c: Int, fill: Bool, width w: Int,
                                     clip: Clip? = nil) {
        let a = x1 - x0, b = y1 - y0
        guard a >= 0, b >= 0 else { return }
        for (X0, Y, X1) in Self.ellipseSpans(a, b, fill ? a + b : w) {
            for (s0, s1) in clip?.apply(X0, Y, X1) ?? [(X0, X1)] where s0 <= s1 {
                hline(x0 + (s0 + a) / 2, y0 + (Y + b) / 2, x0 + (s1 + a) / 2, c)
            }
        }
    }

    mutating func ellipse(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double,
                          fill: Int? = nil, outline: Int? = nil, width w: Int = 1) {
        let a = Int(x0), b = Int(y0), c = Int(x1), d = Int(y1)
        if let f = fill { ellipseRaw(a, b, c, d, f, fill: true, width: 1) }
        if let o = outline, o != fill, w > 0 { ellipseRaw(a, b, c, d, o, fill: false, width: w) }
    }

    /// Pillow's span clipping for pie slices and arcs: half-planes A*x + B*y + C >= 0 in the
    /// doubled, centre-relative coordinates of the ellipse walker, combined with AND or OR.
    struct Clip {
        var planes: [(Double, Double, Double)]
        var and: Bool

        static func normalize(_ al0: Double, _ ar0: Double) -> (Double, Double) {
            var al = al0, ar = ar0
            if ar - al >= 360 { return (0, 360) }
            al = fmod(al < 0 ? 360 - fmod(-al, 360) : al, 360)
            ar = al + fmod(ar < al ? 360 - fmod(al - ar, 360) : ar - al, 360)
            return (al, ar)
        }

        func one(_ p: (Double, Double, Double), _ x0i: Int, _ y: Int, _ x1i: Int) -> (Int, Int) {
            var x0 = x0i, x1 = x1i
            let (A, B, C) = p
            let eps = 1e-9
            if abs(A) < eps {
                if B * Double(y) + C < -eps { return (1, 0) }
            } else {
                let ix = -(B * Double(y) + C) / A
                if A * Double(x0) + B * Double(y) + C < eps { x0 = Int(lround(max(Double(x0), ix))) }
                if A * Double(x1) + B * Double(y) + C < eps { x1 = Int(lround(min(Double(x1), ix))) }
            }
            return (x0, x1)
        }

        func apply(_ x0: Int, _ y: Int, _ x1: Int) -> [(Int, Int)] {
            if planes.isEmpty { return [(x0, x1)] }
            if and {
                var s = (x0, x1)
                for p in planes where s.0 <= s.1 { s = one(p, s.0, y, s.1) }
                return [s]
            }
            return planes.map { one($0, x0, y, x1) }
        }
    }

    static func pieClip(_ a: Int, _ b: Int, _ start: Double, _ end: Double) -> Clip {
        let (al, ar) = Clip.normalize(start, end)
        if ar == al + 360 { return Clip(planes: [], and: true) }
        let l = al * .pi / 180, r = ar * .pi / 180
        let A = Double(a), B = Double(b)
        return Clip(planes: [(-B * sin(l), A * cos(l), 0), (B * sin(r), -A * cos(r), 0)], and: ar - al < 180)
    }

    static func arcClip(_ a: Int, _ b: Int, _ start: Double, _ end: Double) -> Clip {
        let (al, ar) = Clip.normalize(start, end)
        if ar == al + 360 { return Clip(planes: [], and: true) }
        let A = Double(a), B = Double(b)
        let l = al * .pi / 180, r = ar * .pi / 180
        let lc = (-A * sin(l), B * cos(l), (A * A - B * B) * sin(2 * l) / 2)
        let rc = (A * sin(r), -B * cos(r), (B * B - A * A) * sin(2 * r) / 2)
        return Clip(planes: [lc, rc], and: ar - al < 180)
    }

    mutating func pieslice(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ start: Double, _ end: Double, _ c: Int) {
        let a = Int(x0), b = Int(y0), cc = Int(x1), d = Int(y1)
        ellipseRaw(a, b, cc, d, c, fill: true, width: 1, clip: Self.pieClip(cc - a, d - b, start, end))
    }

    mutating func arc(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ start: Double, _ end: Double,
                      _ c: Int, width w: Int = 1) {
        let a = Int(x0), b = Int(y0), cc = Int(x1), d = Int(y1)
        ellipseRaw(a, b, cc, d, c, fill: false, width: w, clip: Self.arcClip(cc - a, d - b, start, end))
    }

    /// ImageDraw.rounded_rectangle (all four corners), as in Pillow's ImageDraw.py.
    mutating func roundedRect(_ fx0: Double, _ fy0: Double, _ fx1: Double, _ fy1: Double, radius: Double,
                              fill: Int? = nil, outline: Int? = nil, width w: Int = 1) {
        var d = min(fx1 - fx0, fy1 - fy0, radius * 2)
        let x0 = fx0.rounded(.toNearestOrEven), y0 = fy0.rounded(.toNearestOrEven)
        let x1 = fx1.rounded(.toNearestOrEven), y1 = fy1.rounded(.toNearestOrEven)
        let fullX = d >= x1 - x0 - 1
        if fullX { d = x1 - x0 }
        let fullY = d >= y1 - y0 - 1
        if fullY { d = y1 - y0 }
        if fullX && fullY { ellipse(fx0, fy0, fx1, fy1, fill: fill, outline: outline, width: w); return }
        if d == 0 { rectangle(fx0, fy0, fx1, fy1, fill: fill, outline: outline, width: w); return }
        let r = floor(d / 2)
        func corners(_ pie: Bool, _ c: Int) {
            let parts: [(Double, Double, Double, Double, Double, Double)]
            if fullX {
                parts = [(x0, y0, x0 + d, y0 + d, 180, 360), (x0, y1 - d, x0 + d, y1, 0, 180)]
            } else if fullY {
                parts = [(x0, y0, x0 + d, y0 + d, 90, 270), (x1 - d, y0, x1, y0 + d, 270, 90)]
            } else {
                parts = [(x0, y0, x0 + d, y0 + d, 180, 270), (x1 - d, y0, x1, y0 + d, 270, 360),
                         (x1 - d, y1 - d, x1, y1, 0, 90), (x0, y1 - d, x0 + d, y1, 90, 180)]
            }
            for p in parts {
                if pie { pieslice(p.0, p.1, p.2, p.3, p.4, p.5, c) } else { arc(p.0, p.1, p.2, p.3, p.4, p.5, c, width: w) }
            }
        }
        if let f = fill {
            corners(true, f)
            if fullX { rectangle(x0, y0 + r + 1, x1, y1 - r - 1, fill: f) }
            else if x1 - r - 1 >= x0 + r + 1 { rectangle(x0 + r + 1, y0, x1 - r - 1, y1, fill: f) }
            if !fullX && !fullY {
                rectangle(x0, y0 + r + 1, x0 + r, y1 - r - 1, fill: f)
                rectangle(x1 - r, y0 + r + 1, x1, y1 - r - 1, fill: f)
            }
        }
        if let o = outline, o != fill, w > 0 {
            corners(false, o)
            let wd = Double(w)
            if !fullX {
                rectangle(x0 + r + 1, y0, x1 - r - 1, y0 + wd - 1, fill: o)
                rectangle(x0 + r + 1, y1 - wd + 1, x1 - r - 1, y1, fill: o)
            }
            if !fullY {
                rectangle(x0, y0 + r + 1, x0 + wd - 1, y1 - r - 1, fill: o)
                rectangle(x1 - wd + 1, y0 + r + 1, x1, y1 - r - 1, fill: o)
            }
        }
    }

    // MARK: text

    /// Text the way Pillow draws it with fontmode "1". anchor: l/m/r + a/s/m.
    mutating func text(_ x: Double, _ y: Double, _ s: String, _ font: EinkFont, _ c: Int, anchor: String = "la") {
        let chars = Array(s.unicodeScalars)
        guard !chars.isEmpty else { return }
        let glyphs = chars.map { font.glyph($0) }
        var total = 0
        for (i, g) in glyphs.enumerated() {
            total += g.advance
            if i + 1 < chars.count { total += font.kerning(chars[i], chars[i + 1]) }
        }
        let a = Array(anchor)
        let h = a.first ?? "l", v = a.count > 1 ? a[1] : "a"
        let sx: Int = h == "m" ? -(((total >> 1) + 32) >> 6) * 64 : (h == "r" ? -total : 0)
        let sy: Int = v == "a" ? font.shiftTop : (v == "m" ? font.shiftMid : 0)
        let ix = Int(x), iy = Int(y)
        let fx = x - Double(ix), fy = y - Double(iy)
        var pen = sx + Int(fx * 64)
        let dy = fy > 0.5 ? 1 : 0
        let bmax = glyphs.map(\.boxTop).max() ?? 0
        let tmax = glyphs.map(\.bitmapTop).max() ?? 0
        for (i, g) in glyphs.enumerated() {
            let gx = ix + ((pen + 32) >> 6) + g.inkX
            let gy = iy + sy + dy - bmax + tmax - g.bitmapTop + g.blankRows
            for (r, row) in g.rows.enumerated() where row != 0 {
                for k in 0..<g.w where (row >> UInt64(k)) & 1 == 1 { set(gx + k, gy + r, c) }
            }
            pen += g.advance
            if i + 1 < chars.count { pen += font.kerning(chars[i], chars[i + 1]) }
        }
    }

    // MARK: compositing and output

    mutating func paste(_ other: EinkBitmap, x: Int, y: Int) {
        for yy in 0..<other.height { for xx in 0..<other.width { set(x + xx, y + yy, other[xx, yy]) } }
    }

    func rotated180() -> EinkBitmap {
        var out = self
        out.pixels = pixels.reversed()
        return out
    }

    /// Black-on-white grayscale image, `scale` device pixels per e-ink pixel (nearest neighbour).
    func cgImage(scale: Int = 1) -> CGImage? {
        let w = width * scale, h = height * scale
        var bytes = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h { for x in 0..<w where pixels[(y / scale) * width + x / scale] == 0 { bytes[y * w + x] = 0 } }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

// MARK: - Fonts

struct EinkGlyph {
    var advance = 0      // 1/64 px
    var inkX = 0
    var blankRows = 0
    var boxTop = 0
    var bitmapTop = -1000
    var boxLeft = 0
    var boxRight = 0
    var w = 0
    var rows: [UInt64] = []
}

/// One strike of the Pi's fonts (see EinkGlyphs.swift).
final class EinkFont {
    let name: String
    let shiftTop: Int
    let shiftMid: Int
    fileprivate(set) var glyphs: [UInt32: EinkGlyph] = [:]
    fileprivate(set) var kern: [UInt64: Int] = [:]

    init(name: String, shiftTop: Int, shiftMid: Int) {
        self.name = name; self.shiftTop = shiftTop; self.shiftMid = shiftMid
    }

    func glyph(_ c: Unicode.Scalar) -> EinkGlyph {
        glyphs[c.value] ?? glyphs[63] ?? EinkGlyph()  // unknown characters draw as '?'
    }

    func kerning(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Int { kern[UInt64(a.value) << 32 | UInt64(b.value)] ?? 0 }

    /// Pillow's textbbox width (r - l) for anchor "la".
    func width(_ s: String) -> Int {
        let chars = Array(s.unicodeScalars)
        var pen = 0, lo = 0, hi = 0
        for (i, c) in chars.enumerated() {
            let g = glyph(c)
            lo = min(lo, ((pen + 32) >> 6) + g.boxLeft)
            hi = max(hi, ((pen + 32) >> 6) + g.boxRight)
            pen += g.advance
            if i + 1 < chars.count { pen += kerning(c, chars[i + 1]) }
        }
        return hi - lo
    }
}

enum EinkFonts {
    static let all: [String: EinkFont] = parse(EinkGlyphData.table)

    /// "px" (Spleen 6x12), "px8", "px5", "cond<size>" (DejaVu Sans Condensed Bold), "cond13s2" (haloed).
    static func font(_ name: String) -> EinkFont {
        all[name] ?? all["px"]!
    }

    static func cond(_ size: Int) -> EinkFont { font("cond\(min(26, max(9, size)))") }

    private static func parse(_ table: String) -> [String: EinkFont] {
        var out: [String: EinkFont] = [:]
        var cur: EinkFont?
        for line in table.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard let tag = f.first else { continue }
            if tag == "g", let font = cur, f.count >= 12 {
                var g = EinkGlyph()
                let n = f[1...10].map { Int($0) ?? 0 }
                g.advance = n[1]; g.inkX = n[2]; g.blankRows = n[3]; g.boxTop = n[4]; g.bitmapTop = n[5]
                g.boxLeft = n[6]; g.boxRight = n[7]; g.w = n[8]
                if f.count > 11, f[11] != "-" { g.rows = f[11].split(separator: ",").map { UInt64($0, radix: 16) ?? 0 } }
                font.glyphs[UInt32(n[0])] = g
            } else if tag == "k", let font = cur, f.count == 4 {
                font.kern[UInt64(Int(f[1]) ?? 0) << 32 | UInt64(Int(f[2]) ?? 0)] = Int(f[3]) ?? 0
            } else if f.count == 3 {
                let font = EinkFont(name: String(tag), shiftTop: Int(f[1]) ?? 0, shiftMid: Int(f[2]) ?? 0)
                out[font.name] = font
                cur = font
            }
        }
        return out
    }
}
