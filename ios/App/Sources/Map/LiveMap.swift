import SwiftUI
import CoreLocation

/// The next turn of the active route, for the map banner.
struct NextTurnInfo: Equatable {
    var turn: RouteTurn
    var distance: Double
}

/// Feeds the Run screen's map about once a second (MapLibre updates are
/// throttled to ~1 Hz no matter how fast networks arrive): your position and
/// heading, the run's track, the networks found (decimated), signal-coverage
/// hexagons, scanned/fresh streets nearby and the active route.
@MainActor
@Observable
final class RunMapModel {
    private(set) var overlays = MapOverlays(follow: true, followZoom: 15)
    private(set) var streets: [MapLine] = []
    private(set) var streetsKey = "none"
    private(set) var route: [LatLon] = []
    private(set) var nextTurn: NextTurnInfo?
    private(set) var networksOnMap = 0
    private(set) var puckFromScanner = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var lastStreets: Date?
    @ObservationIgnored private var lastStreetsCenter: LatLon?
    /// Hexagons are binned off the main thread, at most every `hexInterval` s (long runs have tens of thousands of observations).
    @ObservationIgnored private var hexTask: Task<Void, Never>?
    @ObservationIgnored private var lastHexAt = Date.distantPast
    @ObservationIgnored private var lastDotsAt = Date.distantPast
    static let hexInterval: TimeInterval = 5
    static let dotsInterval: TimeInterval = 2

    func start() {
        users += 1
        guard users == 1 else { return }
        LocationTracker.shared.beginPreview()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
        LocationTracker.shared.endPreview()
    }

    func refresh() {
        let engine = RunEngine.shared
        let settings = AppSettings.shared
        let loc = LocationTracker.shared
        let running = engine.phase == .running
        var o = overlays

        // Track and position.
        let track = running ? engine.mapTrack : []
        let fromScanner = running && !engine.scannerTrack.isEmpty && track.last == engine.scannerTrack.last
        puckFromScanner = fromScanner
        if fromScanner, let last = track.last {
            o.puck = LatLon(last.lat, last.lon)
            o.puckHeading = RunMapModel.courseOf(track)
        } else if let l = loc.latest {
            o.puck = LatLon(l.coordinate.latitude, l.coordinate.longitude)
            o.puckHeading = loc.heading ?? (l.course >= 0 && l.speed > 0.5 ? l.course : nil)
        } else if let last = track.last {
            o.puck = LatLon(last.lat, last.lon)
        }
        let thinned = MapDecimator.thin(track.map { LatLon($0.lat, $0.lon) }, max: 1500)
        o.track = thinned
        o.trackKey = "\(track.count)|\(track.last?.timestamp.timeIntervalSince1970 ?? 0)"

        // Networks.
        let sightings = running ? engine.sightings : []
        let observed = sightings.reduce(0) { $0 + $1.count }
        if settings.mapShowsNetworks {
            let key = "\(sightings.count)|\(observed)"
            if key != o.dotsKey, o.dotsKey == "off" || Date().timeIntervalSince(lastDotsAt) >= Self.dotsInterval || sightings.isEmpty {
                lastDotsAt = Date()
                let dots = sightings.map { s -> NetworkDot in
                    let e = s.estimate
                    return NetworkDot(key: s.key, lat: e.lat, lon: e.lon, band: s.band, rssi: s.bestRSSI, isNew: s.isNew)
                }
                o.dots = MapDecimator.decimate(dots)
                o.dotsKey = key
            }
        } else if o.dotsKey != "off" { o.dots = []; o.dotsKey = "off" }
        networksOnMap = sightings.count

        if settings.mapShowsCoverage {
            let key = "\(observed)"
            if key != o.hexKey, hexTask == nil,
               o.hexKey == "off" || sightings.isEmpty || Date().timeIntervalSince(lastHexAt) >= Self.hexInterval {
                lastHexAt = Date()
                let samples = sightings.flatMap { s in
                    s.observations.map { SignalHex.Sample(lat: $0.lat, lon: $0.lon, rssi: $0.rssi, band: s.band, key: s.key) }
                }
                if o.hexKey == "off" { o.hexes = []; o.hexKey = "pending" }
                hexTask = Task { [weak self] in
                    let cells = await Task.detached(priority: .utility) { SignalHex.cells(samples) }.value
                    guard let self else { return }
                    self.hexTask = nil
                    guard AppSettings.shared.mapShowsCoverage else { return }
                    self.overlays.hexes = cells
                    self.overlays.hexKey = key
                }
            }
        } else if o.hexKey != "off" { o.hexes = []; o.hexKey = "off" }
        overlays = o

        // Streets (every 10 s, or after moving 150 m) and the route.
        if let p = o.puck {
            Integrations.coverage.prepareArea(near: p)
            let due = lastStreets.map { Date().timeIntervalSince($0) > 10 } ?? true
            let moved = lastStreetsCenter.map { Geo.distance($0, p) > 150 } ?? true
            if settings.mapShowsStreets, due || moved || streetsKey == "off" {
                let fix = PhoneFix(timestamp: Date(), lat: p.lat, lon: p.lon, alt: 0, accuracy: 5)
                if let s = Integrations.coverage.streets(near: fix) {
                    streets = s.scanned.map { MapLine(points: $0.map { LatLon($0[0], $0[1]) }, kind: "scanned") }
                        + s.fresh.map { MapLine(points: $0.map { LatLon($0[0], $0[1]) }, kind: "fresh") }
                    let k = "\(s.scanned.count)|\(s.fresh.count)|\(s.scanned.first?.first ?? [])|\(s.fresh.first?.first ?? [])"
                    if k != streetsKey { streetsKey = k }
                    lastStreets = Date()
                    lastStreetsCenter = p
                }
            } else if !settings.mapShowsStreets, streetsKey != "off" {
                streets = []
                streetsKey = "off"
            }
        }
        let r = Integrations.coverage.activeRoute?.points.map { LatLon($0[0], $0[1]) } ?? []
        if r != route { route = r }
        if running, let p = o.puck, !r.isEmpty,
           let t = Integrations.coverage.nextTurn(at: PhoneFix(timestamp: Date(), lat: p.lat, lon: p.lon, alt: 0, accuracy: 5)) {
            nextTurn = NextTurnInfo(turn: t.turn, distance: t.distance)
        } else if nextTurn != nil {
            nextTurn = nil
        }
    }

    func setFollow(_ on: Bool) {
        guard overlays.follow != on else { return }
        overlays.follow = on
    }

    func recenter() {
        overlays.follow = true
        overlays.recenter += 1
    }

    /// Direction of travel from the last ~20 m of a track.
    static func courseOf(_ track: [PhoneFix]) -> Double? {
        guard let last = track.last else { return nil }
        for f in track.reversed().dropFirst() {
            let a = LatLon(f.lat, f.lon), b = LatLon(last.lat, last.lon)
            if Geo.distance(a, b) > 20 { return Geo.bearing(a, b) }
        }
        return nil
    }
}

// MARK: - Map card on the Run screen

struct LiveMapCard: View {
    let model: RunMapModel
    @Environment(RunEngine.self) private var engine
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fullScreen = ProcessInfo.processInfo.arguments.contains("-WWMapFull")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                OSMMapView(streets: model.streets, streetsKey: model.streetsKey, route: model.route,
                           overlays: model.overlays, interactive: false, reduceMotion: reduceMotion)
                    .accessibilityHidden(true)
                HStack {
                    MapChip(text: engine.phase == .running ? "LIVE MAP" : "MAP", dot: engine.phase == .running)
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 34, height: 34)
                        .background(Theme.bgTop.opacity(0.8), in: Circle())
                        .overlay(Circle().strokeBorder(Theme.stroke))
                }
                .padding(10)
                if let t = model.nextTurn {
                    // Clear of MapLibre's attribution button (bottom right).
                    VStack { Spacer(); NextTurnBanner(info: t, unit: settings.unit).padding(10).padding(.trailing, 30) }
                }
            }
            .frame(height: 230)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, topTrailingRadius: Theme.cornerRadius))
            MapLegendRow(networks: model.networksOnMap)
                .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { fullScreen = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the map full screen")
        .accessibilityAddTraits(.isButton)
        .fullScreenCover(isPresented: $fullScreen) { RunMapFullScreen(model: model) }
    }

    private var accessibilityText: String {
        var s = "Live map"
        if let p = model.overlays.puck { s += ", you are at " + Coordinates.spoken(lat: p.lat, lon: p.lon) }
        if engine.phase == .running { s += ", \(model.networksOnMap) networks plotted" }
        if let t = model.nextTurn { s += ", next turn " + NextTurnBanner.text(t, unit: settings.unit) }
        return s
    }
}

/// Small pill on top of a map.
struct MapChip: View {
    let text: String
    var dot = false

    var body: some View {
        HStack(spacing: 6) {
            if dot { PulsingDot(color: Theme.green, pulsing: true) }
            Text(text).font(.caption2.weight(.heavy)).tracking(1.2)
        }
        .foregroundStyle(dot ? Theme.green : Theme.text)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.bgTop.opacity(0.8), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.stroke))
    }
}

/// Track / streets / network legend under a map.
struct MapLegendRow: View {
    var networks: Int? = nil
    var showsStreets = true

    var body: some View {
        HStack(spacing: 12) {
            legend(Theme.green, "Track", line: true)
            if showsStreets {
                legend(Theme.mapScanned.opacity(0.6), "Scanned", line: true)
                legend(Theme.mapFresh, "Fresh", line: true)
            }
            HStack(spacing: 4) {
                Circle().fill(Theme.band24).frame(width: 8, height: 8).overlay(Circle().strokeBorder(Theme.gold, lineWidth: 1.5))
                Text("New").font(.caption2.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            if let n = networks, n > 0 {
                Text("\(RunFormat.count(n)) nets").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(Theme.green)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Legend: green line is your track, red streets are fresh, gold rings are networks new to you")
    }

    private func legend(_ c: Color, _ t: String, line: Bool) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(c).frame(width: 14, height: 3)
            Text(t).font(.caption2.weight(.semibold)).foregroundStyle(Theme.textSecondary)
        }
    }
}

struct NextTurnBanner: View {
    let info: NextTurnInfo
    let unit: DistanceUnit

    static func symbol(_ dir: String) -> String {
        switch dir {
        case "left", "sharp-left": return "arrow.turn.up.left"
        case "right", "sharp-right": return "arrow.turn.up.right"
        case "slight-left": return "arrow.up.left"
        case "slight-right": return "arrow.up.right"
        case "u-turn": return "arrow.uturn.down"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    static func distance(_ m: Double, unit: DistanceUnit) -> String {
        unit == .km ? (m < 1000 ? "\(Int(m.rounded())) m" : String(format: "%.1f km", m / 1000))
                    : (m < 300 ? "\(Int((m * 3.28084 / 10).rounded() * 10)) ft" : String(format: "%.2f mi", m / 1609.344))
    }

    static func text(_ info: NextTurnInfo, unit: DistanceUnit) -> String {
        let dir = info.turn.dir.replacingOccurrences(of: "-", with: " ")
        return "\(dir) in \(distance(info.distance, unit: unit))" + (info.turn.street.map { " onto \($0)" } ?? "")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Self.symbol(info.turn.dir))
                .font(.title3.weight(.heavy))
                .foregroundStyle(Theme.bgTop)
                .frame(width: 38, height: 38)
                .background(Theme.mapRoute, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.distance(info.distance, unit: unit)).font(Theme.number(.headline)).foregroundStyle(Theme.text)
                Text(info.turn.street ?? info.turn.dir.replacingOccurrences(of: "-", with: " ").capitalized)
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Theme.bgTop.opacity(0.88), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.mapRoute.opacity(0.5)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next turn: " + Self.text(info, unit: unit))
    }
}

/// Layer switches shared by every map (Settings keeps them).
struct MapLayerMenu: View {
    @Environment(AppSettings.self) private var settings
    var showsStreetsOption = true

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Toggle(isOn: $settings.mapShowsNetworks) { Label("Networks", systemImage: "circle.grid.cross") }
            Toggle(isOn: $settings.mapShowsCoverage) { Label("Signal coverage", systemImage: "hexagon") }
            if showsStreetsOption {
                Toggle(isOn: $settings.mapShowsStreets) { Label("Scanned / fresh streets", systemImage: "road.lanes") }
            }
        } label: {
            MapRoundButton(symbol: "square.3.layers.3d")
        }
        .accessibilityLabel("Map layers")
    }
}

struct MapRoundButton: View {
    let symbol: String
    var tint: Color = Theme.text

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.bold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(Theme.bgTop.opacity(0.85), in: Circle())
            .overlay(Circle().strokeBorder(Theme.stroke))
    }
}

// MARK: - Full screen

struct RunMapFullScreen: View {
    let model: RunMapModel
    @Environment(RunEngine.self) private var engine
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedKey: String?

    var body: some View {
        ZStack {
            OSMMapView(streets: model.streets, streetsKey: model.streetsKey, route: model.route,
                       overlays: overlays, interactive: true,
                       onUserPan: { model.setFollow(false) },
                       onTapDot: { selectedKey = $0 },
                       reduceMotion: reduceMotion)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    Button { dismiss() } label: { MapRoundButton(symbol: "xmark") }
                        .accessibilityLabel("Close map")
                    Spacer()
                    VStack(spacing: 10) {
                        MapLayerMenu()
                        if let center = model.overlays.puck {
                            OfflineMapButton(center: center)
                        }
                    }
                }
                if let t = model.nextTurn { NextTurnBanner(info: t, unit: settings.unit) }
                Spacer()
                HStack(alignment: .bottom) {
                    GPSMiniReadout(puck: model.overlays.puck, fromScanner: model.puckFromScanner)
                    Spacer()
                    Button { model.recenter() } label: {
                        MapRoundButton(symbol: model.overlays.follow ? "location.fill" : "location", tint: Theme.green)
                    }
                    .accessibilityLabel(model.overlays.follow ? "Following your position" : "Re-centre on your position")
                }
                MapLegendRow(networks: model.networksOnMap)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.bgTop.opacity(0.85), in: Capsule())
                    .padding(.bottom, 30) // MapLibre's attribution button sits below
            }
            .padding(16)
        }
        .background(Theme.bgTop)
        .sheet(item: Binding(get: { selectedTarget.map(IdentifiedTarget.init) }, set: { if $0 == nil { selectedKey = nil } })) { t in
            TargetDetailView(target: t.target, live: true)
                .presentationDetents([.medium, .large])
                .presentationBackground(Theme.bgBottom)
        }
    }

    private var overlays: MapOverlays {
        var o = model.overlays
        if let t = selectedTarget {
            o.observations = t.observations
            o.selected = t.estimate
            o.selectedKey = t.key + "|\(t.sightings)"
        }
        return o
    }

    private var selectedTarget: TargetSummary? {
        guard let k = selectedKey, let s = engine.sightings.first(where: { $0.key == k }) else { return nil }
        return TargetSummary(sighting: s)
    }
}

struct IdentifiedTarget: Identifiable {
    let target: TargetSummary
    var id: String { target.key }
}

/// Lower-left position readout on the full-screen map.
struct GPSMiniReadout: View {
    let puck: LatLon?
    let fromScanner: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if let p = puck {
            VStack(alignment: .leading, spacing: 2) {
                Text(fromScanner ? "SCANNER GPS" : "PHONE GPS").font(.caption2.weight(.heavy)).tracking(1.1)
                    .foregroundStyle(fromScanner ? Theme.cyan : Theme.green)
                Text(Coordinates.format(lat: p.lat, lon: p.lon, as: settings.coordinateFormat))
                    .font(.caption.monospaced().weight(.semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.bgTop.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((fromScanner ? "Scanner GPS: " : "Phone GPS: ") + Coordinates.spoken(lat: p.lat, lon: p.lon))
        }
    }
}
