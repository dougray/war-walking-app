import SwiftUI

/// A finished run on a real OSM map: its track and its networks (band dots,
/// gold ring when new to you), fitted to the run, with band filter chips and
/// a link to each network's detail.
struct RunMapPanel: View {
    let run: RunRecord
    var height: CGFloat = 260
    var showsChips = true
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bands: Set<RadioBand> = Set(RadioBand.allCases)
    @State private var data: RunMapData?
    @State private var selected: TargetSummary?
    @State private var fullScreen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                map(interactive: false)
                    .frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke))
                    .contentShape(Rectangle())
                    .onTapGesture { fullScreen = true }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Map of this run: \(RunFormat.distance(run.distanceMeters, unit: settings.unit)) track, \(data?.targets.count ?? 0) networks plotted")
                    .accessibilityHint("Opens the map full screen")
                    .accessibilityAddTraits(.isButton)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.footnote.weight(.bold)).foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34)
                    .background(Theme.bgTop.opacity(0.8), in: Circle())
                    .padding(10)
                    .allowsHitTesting(false)
            }
            if showsChips { chips }
        }
        .task(id: run.id) { data = RunMapData(run: run) }
        .fullScreenCover(isPresented: $fullScreen) {
            NavigationStack {
                ZStack(alignment: .bottom) {
                    map(interactive: true).ignoresSafeArea(edges: .bottom)
                    VStack(spacing: 8) {
                        chips.padding(.horizontal, 12)
                        MapLegendRow(networks: data?.targets.count, showsStreets: false)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Theme.bgTop.opacity(0.85), in: Capsule())
                    }
                    .padding(.bottom, 40).padding(.horizontal, 12)
                }
                .navigationTitle(run.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { fullScreen = false } }
                    ToolbarItem(placement: .primaryAction) { MapLayerMenu(showsStreetsOption: false) }
                }
                .sheet(item: Binding(get: { selected.map(IdentifiedTarget.init) }, set: { if $0 == nil { selected = nil } })) { t in
                    NavigationStack { TargetDetailView(target: t.target) }
                        .presentationDetents([.medium, .large])
                        .presentationBackground(Theme.bgBottom)
                }
            }
        }
    }

    private func map(interactive: Bool) -> some View {
        var o = MapOverlays()
        let d = data
        o.track = d?.track ?? []
        o.trackKey = "\(run.id)|\(o.track.count)"
        let shown = (d?.targets ?? []).filter { bands.contains($0.band) }
        if settings.mapShowsNetworks {
            o.dots = MapDecimator.decimate(shown.map(\.dot))
            o.dotsKey = "\(run.id)|\(shown.count)|\(bands.map(\.rawValue).sorted())"
        } else { o.dotsKey = "off" }
        if settings.mapShowsCoverage {
            o.hexes = SignalHex.cells(d?.samples ?? [], bands: bands)
            o.hexKey = "\(run.id)|\(bands.map(\.rawValue).sorted())"
        } else { o.hexKey = "off" }
        if let s = selected, interactive {
            o.observations = s.observations
            o.selected = s.estimate
            o.selectedKey = s.key
        }
        return OSMMapView(fit: d?.box, fitKey: "\(run.id)|\(d == nil)", overlays: o, interactive: interactive,
                          onTapDot: { k in selected = d?.targets.first { $0.key == k } }, reduceMotion: reduceMotion)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RadioBand.allCases, id: \.self) { b in
                    let n = data?.targets.filter { $0.band == b }.count ?? 0
                    FilterChip(title: "\(b.shortLabel == "BLE" ? "BLE" : b.shortLabel + " GHz") · \(n)", tint: b.tint, on: bands.contains(b)) {
                        if bands.contains(b) { if bands.count > 1 { bands.remove(b) } } else { bands.insert(b) }
                    }
                }
            }
        }
    }
}

/// A run's map data, worked out once.
struct RunMapData {
    var track: [LatLon]
    var targets: [TargetSummary]
    var samples: [SignalHex.Sample]
    var box: BBox?

    @MainActor
    init(run: RunRecord) {
        let pts = run.track.sorted { $0.timestamp < $1.timestamp }.map { LatLon($0.lat, $0.lon) }
        track = MapDecimator.thin(pts.isEmpty ? RouteCodec.decode(run.routePoints).map { LatLon($0.lat, $0.lon) } : pts, max: 1500)
        targets = TargetSummary.aggregate(run.sightings.map(TargetSummary.Row.init))
        samples = targets.flatMap { t in
            t.observations.map { SignalHex.Sample(lat: $0.lat, lon: $0.lon, rssi: $0.rssi, band: t.band, key: t.key) }
        }
        box = BBox.of(track.isEmpty ? targets.map(\.estimate) : track)?.expand(60)
    }
}
