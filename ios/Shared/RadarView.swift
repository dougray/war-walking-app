import SwiftUI

/// One contact on the radar: a newly found network, coloured by band, fading out.
public struct RadarBlip: Identifiable, Equatable {
    public var id: String
    /// Radians, clockwise from north.
    public var angle: Double
    /// 0 (centre) ... 1 (edge).
    public var radius: Double
    public var color: Color
    public var born: Date
    public var highlight: Bool

    public init(id: String, angle: Double, radius: Double, color: Color, born: Date = .now, highlight: Bool = false) {
        self.id = id; self.angle = angle; self.radius = radius; self.color = color; self.born = born; self.highlight = highlight
    }
}

/// WarWalker's signature radar scope: range rings, a rotating sweep (fast while
/// a run is active, slow and gentle when idle) and blips that ping in and fade.
/// Reduce Motion freezes the sweep; blips still appear and fade without the ping.
public struct RadarScope: View {
    public var active: Bool
    public var blips: [RadarBlip]
    public var lifetime: TimeInterval
    public var tint: Color
    /// Fewer rings / ticks for small sizes (watch).
    public var compact: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(active: Bool, blips: [RadarBlip] = [], lifetime: TimeInterval = 5, tint: Color = Theme.green, compact: Bool = false) {
        self.active = active; self.blips = blips; self.lifetime = lifetime; self.tint = tint; self.compact = compact
    }

    public static let activePeriod: TimeInterval = 3.2
    public static let idlePeriod: TimeInterval = 11

    /// Sweep angle (radians, clockwise from north) at `date`.
    public static func sweepAngle(at date: Date, active: Bool) -> Double {
        let period = active ? activePeriod : idlePeriod
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        return t / period * 2 * .pi
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 30)) { ctx in
            Canvas { g, size in draw(g, size: size, now: ctx.date) }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func draw(_ g: GraphicsContext, size: CGSize, now: Date) {
        let R = min(size.width, size.height) / 2 - 1
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let disk = Path(ellipseIn: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
        func pt(_ a: Double, _ r: Double) -> CGPoint {
            CGPoint(x: c.x + CGFloat(sin(a) * r) * R, y: c.y - CGFloat(cos(a) * r) * R)
        }

        // Scope face
        g.fill(disk, with: .radialGradient(Gradient(colors: [tint.opacity(0.10), Theme.bgTop.opacity(0.9)]),
                                           center: c, startRadius: 0, endRadius: R))

        // Range rings + crosshair
        let rings: [Double] = compact ? [0.5, 1] : [0.25, 0.5, 0.75, 1]
        for r in rings {
            let rr = CGFloat(r) * R
            g.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                     with: .color(tint.opacity(r == 1 ? 0.45 : 0.16)), lineWidth: r == 1 ? 1.5 : 1)
        }
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - R, y: c.y)); cross.addLine(to: CGPoint(x: c.x + R, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - R)); cross.addLine(to: CGPoint(x: c.x, y: c.y + R))
        g.stroke(cross, with: .color(tint.opacity(0.10)), lineWidth: 1)
        if !compact {
            var ticks = Path()
            for i in 0..<72 {
                let a = Double(i) / 72 * 2 * .pi
                let inner = i % 6 == 0 ? 0.93 : 0.965
                ticks.move(to: pt(a, inner)); ticks.addLine(to: pt(a, 1))
            }
            g.stroke(ticks, with: .color(tint.opacity(0.28)), lineWidth: 1)
        }

        // Sweep: a trailing conic wedge and a bright leading edge.
        let sweep = reduceMotion ? (active ? 0.8 : 0.8) : Self.sweepAngle(at: now, active: active)
        let tail = 75.0 / 360.0
        let strength = active ? 0.55 : 0.30
        // Conic gradients start at 3 o'clock; our angles start at 12.
        let start = Angle(radians: sweep - .pi / 2 - tail * 2 * .pi)
        g.fill(disk, with: .conicGradient(Gradient(stops: [
            .init(color: tint.opacity(0), location: 0),
            .init(color: tint.opacity(strength), location: tail),
            .init(color: tint.opacity(0), location: tail + 0.0001),
            .init(color: tint.opacity(0), location: 1),
        ]), center: c, angle: start))
        var edge = Path()
        edge.move(to: c); edge.addLine(to: pt(sweep, 1))
        g.stroke(edge, with: .color(tint.opacity(active ? 0.35 : 0.2)), lineWidth: 5)
        g.stroke(edge, with: .color(tint.opacity(active ? 0.95 : 0.6)), lineWidth: 1.6)

        // Blips
        let dotR: CGFloat = compact ? 2.4 : 3.6
        for b in blips {
            let age = now.timeIntervalSince(b.born)
            guard age >= 0, age < lifetime else { continue }
            let fade = 1 - pow(age / lifetime, 2)
            let p = pt(b.angle, b.radius)
            if !reduceMotion && age < 0.9 {
                let k = age / 0.9
                let pr = dotR + CGFloat(k) * dotR * 3.5
                g.stroke(Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: 2 * pr, height: 2 * pr)),
                         with: .color(b.color.opacity(0.8 * (1 - k))), lineWidth: 1.5)
            }
            let gr = dotR * 2.6
            g.fill(Path(ellipseIn: CGRect(x: p.x - gr, y: p.y - gr, width: 2 * gr, height: 2 * gr)),
                   with: .radialGradient(Gradient(colors: [b.color.opacity(0.55 * fade), b.color.opacity(0)]),
                                         center: p, startRadius: 0, endRadius: gr))
            g.fill(Path(ellipseIn: CGRect(x: p.x - dotR, y: p.y - dotR, width: 2 * dotR, height: 2 * dotR)),
                   with: .color(b.color.opacity(fade)))
            if b.highlight {
                let hr = dotR + 2.2
                g.stroke(Path(ellipseIn: CGRect(x: p.x - hr, y: p.y - hr, width: 2 * hr, height: 2 * hr)),
                         with: .color(Theme.gold.opacity(0.9 * fade)), lineWidth: 1.2)
            }
        }

        // Centre: you.
        let cr: CGFloat = compact ? 2.5 : 4
        g.fill(Path(ellipseIn: CGRect(x: c.x - cr * 2, y: c.y - cr * 2, width: cr * 4, height: cr * 4)),
               with: .color(tint.opacity(0.25)))
        g.fill(Path(ellipseIn: CGRect(x: c.x - cr, y: c.y - cr, width: cr * 2, height: cr * 2)), with: .color(tint))
    }
}

/// Keeps the blips for a radar: new contacts appear where the sweep is now.
public struct RadarBlipBook {
    public private(set) var blips: [RadarBlip] = []
    private var seen: Set<String> = []
    public var lifetime: TimeInterval = 5
    public var limit = 40

    public init() {}

    /// Marks ids as already known (no blip), e.g. networks found before the view appeared.
    public mutating func prime(_ ids: [String]) { seen.formUnion(ids) }

    public mutating func reset() { blips.removeAll(); seen.removeAll() }

    /// Adds a blip for `id` if it is new. `strength` 0 (weak, at the rim) ... 1 (strong, near the centre).
    public mutating func add(id: String, color: Color, strength: Double, highlight: Bool, active: Bool, now: Date = .now) {
        guard seen.insert(id).inserted else { return }
        // Just behind the sweep line, jittered so bursts don't stack.
        var h = Hasher(); h.combine(id)
        let jitter = Double(abs(h.finalize()) % 1000) / 1000
        let angle = RadarScope.sweepAngle(at: now, active: active) - 0.05 - jitter * 0.35
        let radius = min(0.92, max(0.18, 1 - strength * 0.8 + (jitter - 0.5) * 0.1))
        blips.append(RadarBlip(id: id, angle: angle, radius: radius, color: color, born: now, highlight: highlight))
        blips.removeAll { now.timeIntervalSince($0.born) > lifetime }
        if blips.count > limit { blips.removeFirst(blips.count - limit) }
    }
}
