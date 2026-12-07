import SwiftUI
import SwiftData
import Foundation

/// Share card: a 1080x1350 image of a finished run (route, networks, distance,
/// time, points, streak) for Instagram, Messages and so on.
///
/// Privacy: the route is drawn on a plain night-radar grid with no map tiles and no
/// place names, and by default the first and last `trimMeters` of the route are cut
/// off so the card never shows where you start and finish (usually home).

/// Cuts the first and last `meters` (path distance) off a route.
enum RouteTrim {
    typealias Point = (lat: Double, lon: Double)

    static func metres(_ a: Point, _ b: Point) -> Double {
        let r = 6_371_000.0
        let dLat = (b.lat - a.lat) * .pi / 180
        let dLon = (b.lon - a.lon) * .pi / 180
        let la = a.lat * .pi / 180, lb = b.lat * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(la) * cos(lb) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    static func length(_ pts: [Point]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + metres($1.0, $1.1) }
    }

    /// Points whose path distance from the start AND from the end is at least `meters`.
    /// A route too short to keep anything after trimming gives `[]` (the card then
    /// shows no route rather than a sliver that could give the start away).
    static func trim(_ pts: [Point], meters: Double) -> [Point] {
        guard meters > 0 else { return pts }
        guard pts.count >= 2, length(pts) > meters * 2 else { return [] }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + metres(pts[i - 1], pts[i])) }
        let total = cum[cum.count - 1]
        return pts.indices.filter { cum[$0] >= meters && total - cum[$0] >= meters }.map { pts[$0] }
    }
}

/// Fits lat/lon into a rectangle (equirectangular, aspect preserved).
struct RouteProjector {
    let points: [CGPoint]

    init(_ route: [RouteTrim.Point], in size: CGSize, padding: CGFloat) {
        guard let first = route.first else { points = []; return }
        let midLat = (route.map(\.lat).min()! + route.map(\.lat).max()!) / 2
        let k = cos(midLat * .pi / 180)
        let xs = route.map { $0.lon * k }, ys = route.map { -$0.lat }
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let w = max(maxX - minX, 1e-9), h = max(maxY - minY, 1e-9)
        let availW = size.width - padding * 2, availH = size.height - padding * 2
        let scale = min(availW / w, availH / h)
        let offX = (size.width - w * scale) / 2, offY = (size.height - h * scale) / 2
        _ = first
        points = zip(xs, ys).map { CGPoint(x: offX + ($0 - minX) * scale, y: offY + ($1 - minY) * scale) }
    }
}

struct ShareCardData {
    var title: String
    var date: String
    var distance: String
    var unitLabel: String
    var duration: String
    var pace: String
    var networks: Int
    var newToYou: Int
    var points: Int
    var streak: Int
    var wifi24: Int
    var wifi5: Int
    var wifi6: Int
    var ble: Int
    var demo: Bool
    var route: [RouteTrim.Point]
}

extension ShareCardData {
    init(run: RunRecord, unit: DistanceUnit, streak: Int, trimMeters: Double, now: Date = Date()) {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        let sketch = run.routeSketch
        self.init(title: run.displayTitle,
                  date: f.string(from: run.startTime),
                  distance: RunFormat.distanceValue(run.distanceMeters, unit: unit),
                  unitLabel: unit.label,
                  duration: RunFormat.duration(run.movingSeconds),
                  pace: RunFormat.pace(RunFormat.paceSecondsPerKm(distance: run.distanceMeters, movingSeconds: run.movingSeconds),
                                       unit: unit),
                  networks: run.apDiscovered, newToYou: run.newToYou,
                  points: Int(run.pointsEarned), streak: streak,
                  wifi24: run.wifi24, wifi5: run.wifi5, wifi6: run.wifi6, ble: run.ble,
                  demo: run.simulated,
                  route: RouteTrim.trim(sketch.map { (lat: $0.lat, lon: $0.lon) }, meters: trimMeters))
    }
}

struct RunCardView: View {
    static let size = CGSize(width: 1080, height: 1350)
    let data: ShareCardData

    var body: some View {
        ZStack {
            Theme.background
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.top, 70)
                routePanel.padding(.top, 36)
                hero.padding(.top, 40)
                stats.padding(.top, 34)
                bands.padding(.top, 30)
                Spacer(minLength: 0)
                footer.padding(.bottom, 56)
            }
            .padding(.horizontal, 64)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(data.title).font(.system(size: 54, weight: .heavy)).foregroundStyle(Theme.text).lineLimit(1)
                Text(data.date).font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if data.demo {
                Text("DEMO").font(.system(size: 28, weight: .heavy)).tracking(2)
                    .foregroundStyle(Theme.bgTop).padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Theme.amber, in: Capsule())
            }
        }
    }

    private var routePanel: some View {
        let size = CGSize(width: Self.size.width - 128, height: 470)
        return ZStack {
            RoundedRectangle(cornerRadius: 28).fill(Theme.surface)
            RoundedRectangle(cornerRadius: 28).stroke(Theme.stroke, lineWidth: 2)
            Canvas { ctx, sz in
                // radar grid
                var grid = Path()
                for i in 1..<8 {
                    let x = sz.width * CGFloat(i) / 8, y = sz.height * CGFloat(i) / 8
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: sz.height))
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: sz.width, y: y))
                }
                ctx.stroke(grid, with: .color(Theme.stroke.opacity(0.6)), lineWidth: 1)
                let pts = RouteProjector(data.route, in: sz, padding: 44).points
                guard pts.count >= 2 else { return }
                var p = Path(); p.addLines(pts)
                ctx.stroke(p, with: .color(Theme.green.opacity(0.28)), style: StrokeStyle(lineWidth: 18, lineCap: .round, lineJoin: .round))
                ctx.stroke(p, with: .color(Theme.green), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size.width, height: size.height)
            if data.route.count < 2 {
                Text("Route hidden for privacy").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var hero: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(RunFormat.count(data.networks)).font(.system(size: 150, weight: .heavy, design: .rounded)).foregroundStyle(Theme.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(data.networks == 1 ? "network" : "networks").font(.system(size: 40, weight: .heavy)).foregroundStyle(Theme.text)
                Text("found, \(RunFormat.count(data.newToYou)) new to me").font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if data.streak > 0 {
                VStack(spacing: 2) {
                    Text("🔥 \(data.streak)").font(.system(size: 52, weight: .heavy)).foregroundStyle(Theme.gold)
                    Text("DAY STREAK").font(.system(size: 20, weight: .heavy)).tracking(1.4).foregroundStyle(Theme.gold)
                }
            }
        }
    }

    private var stats: some View {
        HStack(spacing: 18) {
            stat(data.distance, data.unitLabel.uppercased())
            stat(data.duration, "TIME")
            stat(data.pace.replacingOccurrences(of: " /\(data.unitLabel)", with: ""), "PACE /\(data.unitLabel.uppercased())")
            if data.points > 0 { stat(RunFormat.count(data.points), "POINTS") }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 6) {
            Text(value).font(.system(size: 46, weight: .heavy, design: .rounded)).foregroundStyle(Theme.text)
                .minimumScaleFactor(0.6).lineLimit(1).padding(.horizontal, 12)
            Text(label).font(.system(size: 20, weight: .heavy)).tracking(1.2).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 22)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private var bands: some View {
        HStack(spacing: 16) {
            chip("2.4 GHz", data.wifi24, Theme.band24)
            chip("5 GHz", data.wifi5, Theme.band5)
            chip("6 GHz", data.wifi6, Theme.band6)
            chip("BLE", data.ble, Theme.bandBLE)
        }
    }

    private func chip(_ name: String, _ n: Int, _ c: Color) -> some View {
        HStack(spacing: 10) {
            Circle().fill(c).frame(width: 16, height: 16)
            Text("\(name) \(RunFormat.count(n))").font(.system(size: 24, weight: .bold)).foregroundStyle(Theme.text)
                .minimumScaleFactor(0.7).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        HStack {
            Text("WarWalker").font(.system(size: 38, weight: .heavy)).foregroundStyle(Theme.green)
            Spacer()
            Text("Listens only. Never connects.").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.textSecondary)
        }
    }
}

enum ShareCardRenderer {
    /// 1080x1350 px (scale 1), or nil if rendering fails.
    @MainActor
    static func image(_ data: ShareCardData) -> UIImage? {
        let r = ImageRenderer(content: RunCardView(data: data))
        r.scale = 1
        r.proposedSize = ProposedViewSize(RunCardView.size)
        return r.uiImage
    }
}

/// "Share run card": renders the card for a run and hands it to the share sheet.
/// Used on the run detail screen and the end-of-run sheet.
struct ShareCardButton: View {
    let run: RunRecord
    @Environment(AppSettings.self) private var settings
    @Query(sort: \RunRecord.endTime, order: .reverse) private var allRuns: [RunRecord]
    @State private var image: Image?

    var body: some View {
        Group {
            if let image {
                ShareLink(item: image, preview: SharePreview(run.displayTitle, image: image)) {
                    Label("Share run card", systemImage: "photo.on.rectangle.angled")
                }
            }
        }
        .task(id: "\(run.id)-\(settings.unit.rawValue)-\(settings.shareHidesEnds)-\(run.title ?? "")") { render() }
    }

    private func render() {
        let streak = run.simulated ? 0 : Scoring.currentStreak(endTimes: allRuns.filter { !$0.simulated }.map(\.endTime))
        let data = ShareCardData(run: run, unit: settings.unit, streak: streak,
                                 trimMeters: settings.shareHidesEnds ? AppSettings.shareTrimMeters : 0)
        if let ui = ShareCardRenderer.image(data) { image = Image(uiImage: ui) }
    }
}
