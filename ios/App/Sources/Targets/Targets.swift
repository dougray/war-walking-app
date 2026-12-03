// Plotting and tracking networks ("targets"): idea and layer approach adapted
// from Pocket Nomad's heard-radios map layers (Map/HeardRadios.swift).
// Pocket Nomad: SPDX-License-Identifier: Apache-2.0.

import SwiftUI
import SwiftData
import Charts

/// One network across every run (or the run in progress): estimated position
/// from its sightings (RSSI-weighted centroid), first/last seen, best signal.
struct TargetSummary: Equatable, Sendable {
    var key: String
    var mac: String
    var name: String
    var band: RadioBand
    var auth: String
    var channel: Int
    var firstSeen: Date
    var lastSeen: Date
    var bestRSSI: Int
    var sightings: Int
    var runs: Int
    var isNewToYou: Bool
    var observations: [TargetObservation]
    var estimate: LatLon

    var isOpen: Bool { AuthMode.isOpen(auth, band: band) }
    var displayName: String { name.isEmpty ? (band == .ble ? "(unnamed device)" : "(hidden network)") : name }
    var dot: NetworkDot { NetworkDot(key: key, lat: estimate.lat, lon: estimate.lon, band: band, rssi: bestRSSI, isNew: isNewToYou) }

    init(sighting s: RunAccumulator.Sighting) {
        key = s.key; mac = s.mac; name = s.name; band = s.band; auth = s.authMode; channel = s.channel
        firstSeen = s.firstSeen; lastSeen = s.lastSeen; bestRSSI = s.bestRSSI; sightings = s.count; runs = 1
        isNewToYou = s.isNew; observations = s.observations; estimate = s.estimate
    }

    /// A stored per-run sighting as plain values (SwiftData objects stay on the main actor).
    struct Row: Sendable {
        var key, mac, name, auth: String
        var band: RadioBand
        var channel, bestRSSI, count: Int
        var firstSeen, lastSeen: Date
        var isNew: Bool
        var position: LatLon
        var observations: [TargetObservation]

        init(_ n: NetworkSighting) {
            key = n.key; mac = n.mac; name = n.name; auth = n.authMode; band = n.band; channel = n.channel
            bestRSSI = n.bestRSSI; count = n.sightingCount; firstSeen = n.firstSeen; lastSeen = n.lastSeen ?? n.firstSeen
            isNew = n.isNewToYou; position = n.position; observations = n.observations
        }

        init(key: String, mac: String, name: String, auth: String, band: RadioBand, channel: Int, bestRSSI: Int,
             count: Int, firstSeen: Date, lastSeen: Date, isNew: Bool, position: LatLon, observations: [TargetObservation]) {
            self.key = key; self.mac = mac; self.name = name; self.auth = auth; self.band = band; self.channel = channel
            self.bestRSSI = bestRSSI; self.count = count; self.firstSeen = firstSeen; self.lastSeen = lastSeen
            self.isNew = isNew; self.position = position; self.observations = observations
        }
    }

    /// Most observations kept per target across runs.
    static let maxObservations = 200

    /// Merges every run's sighting of each network into one target.
    static func aggregate(_ rows: [Row]) -> [TargetSummary] {
        Dictionary(grouping: rows, by: \.key).values.compactMap { group -> TargetSummary? in
            guard let first = group.first else { return nil }
            var obs = group.flatMap { r in r.observations.isEmpty
                ? [TargetObservation(lat: r.position.lat, lon: r.position.lon, rssi: r.bestRSSI, t: r.firstSeen)] : r.observations }
            obs.sort { $0.t < $1.t }
            if obs.count > maxObservations {
                let step = Double(obs.count) / Double(maxObservations)
                obs = (0..<maxObservations).map { obs[Int(Double($0) * step)] }
            }
            let latest = group.max { $0.lastSeen < $1.lastSeen } ?? first
            return TargetSummary(key: first.key, mac: first.mac,
                                 name: group.sorted { $0.lastSeen > $1.lastSeen }.first { !$0.name.isEmpty }?.name ?? "",
                                 band: first.band, auth: latest.auth, channel: latest.channel,
                                 firstSeen: group.map(\.firstSeen).min() ?? first.firstSeen,
                                 lastSeen: group.map(\.lastSeen).max() ?? first.lastSeen,
                                 bestRSSI: group.map(\.bestRSSI).max() ?? first.bestRSSI,
                                 sightings: group.reduce(0) { $0 + max($1.count, 1) }, runs: group.count,
                                 isNewToYou: group.contains { $0.isNew }, observations: obs,
                                 estimate: TargetEstimator.estimate(obs) ?? first.position)
        }
    }

    init(key: String, mac: String, name: String, band: RadioBand, auth: String, channel: Int, firstSeen: Date,
         lastSeen: Date, bestRSSI: Int, sightings: Int, runs: Int, isNewToYou: Bool,
         observations: [TargetObservation], estimate: LatLon) {
        self.key = key; self.mac = mac; self.name = name; self.band = band; self.auth = auth; self.channel = channel
        self.firstSeen = firstSeen; self.lastSeen = lastSeen; self.bestRSSI = bestRSSI; self.sightings = sightings
        self.runs = runs; self.isNewToYou = isNewToYou; self.observations = observations; self.estimate = estimate
    }
}

/// Sorting and filtering for the Targets list (pure, tested).
enum TargetQuery {
    enum Sort: String, CaseIterable, Identifiable {
        case newest, strongest, nearest, mostSeen
        var id: String { rawValue }
        var label: String {
            switch self {
            case .newest: return "Newest"
            case .strongest: return "Strongest"
            case .nearest: return "Nearest"
            case .mostSeen: return "Most seen"
            }
        }
    }

    struct Filter: Equatable {
        var bands: Set<RadioBand> = Set(RadioBand.allCases)
        var newOnly = false
        var openOnly = false
        var search = ""
    }

    static func apply(_ targets: [TargetSummary], filter f: Filter, sort: Sort, from here: LatLon?) -> [TargetSummary] {
        let q = f.search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = targets.filter { t in
            f.bands.contains(t.band) && (!f.newOnly || t.isNewToYou) && (!f.openOnly || t.isOpen)
                && (q.isEmpty || t.name.lowercased().contains(q) || t.mac.lowercased().contains(q))
        }
        switch sort {
        case .newest: return shown.sorted { ($0.lastSeen, $0.key) > ($1.lastSeen, $1.key) }
        case .strongest: return shown.sorted { ($0.bestRSSI, $1.key) > ($1.bestRSSI, $0.key) }
        case .mostSeen: return shown.sorted { ($0.sightings, $1.key) > ($1.sightings, $0.key) }
        case .nearest:
            guard let here else { return shown.sorted { ($0.lastSeen, $0.key) > ($1.lastSeen, $1.key) } }
            return shown.map { ($0, Geo.distance(here, $0.estimate)) }.sorted { $0.1 < $1.1 }.map(\.0)
        }
    }
}

// MARK: - Targets screen

struct TargetsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var all: [TargetSummary] = []
    @State private var loading = true
    @State private var filter = TargetQuery.Filter()
    @State private var sort: TargetQuery.Sort = .newest
    @State private var selectedKey: String?
    @State private var fitKey = "all"
    @State private var detail: TargetSummary?

    private var here: LatLon? {
        LocationTracker.shared.latest.map { LatLon($0.coordinate.latitude, $0.coordinate.longitude) }
    }

    private var shown: [TargetSummary] { TargetQuery.apply(all, filter: filter, sort: sort, from: here) }
    private var selected: TargetSummary? { selectedKey.flatMap { k in all.first { $0.key == k } } }

    var body: some View {
        let list = shown
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12, pinnedViews: []) {
                    map(list).id("top")
                    if let t = selected { selectedCard(t) }
                    controls
                    CardHeader(title: "\(RunFormat.count(list.count)) targets", trailing: sort.label.lowercased() + " first")
                    if loading {
                        HStack { ProgressView().tint(Theme.green); Text("Plotting networks...").foregroundStyle(Theme.textSecondary) }
                    } else if list.isEmpty {
                        Text(all.isEmpty ? "Networks you log show up here, each placed where it was heard loudest."
                                         : "No networks match these filters.")
                            .font(.callout).foregroundStyle(Theme.textSecondary).padding(.horizontal, 4)
                    }
                    ForEach(list.prefix(300), id: \.key) { t in
                        Button {
                            selectedKey = t.key
                            fitKey = "sel-" + t.key
                            withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo("top", anchor: .top) }
                        } label: { TargetRow(target: t, here: here, selected: t.key == selectedKey) }
                            .buttonStyle(.plain)
                    }
                    if list.count > 300 {
                        Text("Showing the first 300. Search or filter to find others.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .wwScreen()
        .navigationTitle("Targets")
        .searchable(text: $filter.search, prompt: "Name or MAC address")
        .navigationDestination(item: $detail) { TargetDetailView(target: $0) }
        .task { await load() }
    }

    private func map(_ list: [TargetSummary]) -> some View {
        var o = MapOverlays()
        if settings.mapShowsNetworks {
            o.dots = MapDecimator.decimate(list.map(\.dot))
            o.dotsKey = "\(list.count)|\(list.first?.key ?? "")|\(sort.rawValue)"
        } else { o.dotsKey = "off" }
        if settings.mapShowsCoverage {
            let samples = list.flatMap { t in t.observations.map { SignalHex.Sample(lat: $0.lat, lon: $0.lon, rssi: $0.rssi, band: t.band, key: t.key) } }
            o.hexes = SignalHex.cells(samples)
            o.hexKey = "\(samples.count)|\(filter.bands.count)"
        } else { o.hexKey = "off" }
        if let t = selected {
            o.observations = t.observations
            o.selected = t.estimate
            o.selectedKey = t.key
        }
        let box: BBox? = selected.map { t in BBox.of(t.observations.map { LatLon($0.lat, $0.lon) } + [t.estimate])?.expand(40) }
            ?? BBox.of(list.prefix(2000).map(\.estimate))
        return ZStack(alignment: .topTrailing) {
            OSMMapView(fit: box ?? nil, fitKey: fitKey + "|\(all.count)", overlays: o,
                       onTapDot: { k in selectedKey = k; fitKey = "sel-" + k }, reduceMotion: reduceMotion)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke))
                .accessibilityLabel("Map of \(list.count) networks")
            VStack(spacing: 8) {
                MapLayerMenu(showsStreetsOption: false)
                if selectedKey != nil {
                    Button { selectedKey = nil; fitKey = "all-\(Date().timeIntervalSince1970)" } label: {
                        MapRoundButton(symbol: "arrow.up.left.and.down.right.magnifyingglass")
                    }
                    .accessibilityLabel("Show all targets")
                }
            }
            .padding(10)
        }
    }

    private func selectedCard(_ t: TargetSummary) -> some View {
        Card(padding: 12) {
            HStack(spacing: 12) {
                BandIcon(band: t.band)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(t.displayName).font(.headline).foregroundStyle(Theme.text).lineLimit(1)
                        if t.isNewToYou { NewBadge() }
                    }
                    Text("\(t.sightings) sightings · best \(t.bestRSSI) dBm · last \(t.lastSeen.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("Details") { detail = t }.buttonStyle(TintedButtonStyle())
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Sort", selection: $sort) {
                ForEach(TargetQuery.Sort.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(RadioBand.allCases, id: \.self) { b in
                        FilterChip(title: b.shortLabel == "BLE" ? "BLE" : b.shortLabel + " GHz", tint: b.tint,
                                   on: filter.bands.contains(b)) {
                            if filter.bands.contains(b) { if filter.bands.count > 1 { filter.bands.remove(b) } } else { filter.bands.insert(b) }
                        }
                    }
                    FilterChip(title: "New to me", tint: Theme.gold, on: filter.newOnly) { filter.newOnly.toggle() }
                    FilterChip(title: "Open Wi-Fi", tint: Theme.danger, on: filter.openOnly) { filter.openOnly.toggle() }
                }
            }
        }
    }

    private func load() async {
        let rows = ((try? context.fetch(FetchDescriptor<NetworkSighting>())) ?? []).map(TargetSummary.Row.init)
        let result = await Task.detached(priority: .userInitiated) { TargetSummary.aggregate(rows) }.value
        all = result
        loading = false
        // Screenshots only: `-WWDemoData -WWOpenTarget` opens the first target's detail.
        if DemoMode.isOn, ProcessInfo.processInfo.arguments.contains("-WWOpenTarget") { detail = shown.first }
    }
}

extension TargetSummary: Hashable {
    func hash(into h: inout Hasher) { h.combine(key) }
}

struct FilterChip: View {
    let title: String
    let tint: Color
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(on ? Theme.bgTop : tint)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(on ? tint : tint.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct BandIcon: View {
    let band: RadioBand
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(band.tint.opacity(0.16))
            Image(systemName: band.symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(band.tint)
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}

struct TargetRow: View {
    let target: TargetSummary
    let here: LatLon?
    var selected = false

    var body: some View {
        let t = target
        HStack(spacing: 12) {
            BandIcon(band: t.band)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(t.displayName).font(.body.weight(.semibold))
                        .foregroundStyle(t.name.isEmpty ? Theme.textSecondary : Theme.text).lineLimit(1)
                    if t.isNewToYou { NewBadge() }
                    if t.isOpen { Image(systemName: "lock.open.fill").font(.caption2).foregroundStyle(Theme.danger) }
                }
                Text(t.mac).font(.caption.monospaced()).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Text("\(t.sightings)x · last \(t.lastSeen.formatted(.relative(presentation: .named)))" +
                     (here.map { " · " + NextTurnBanner.distance(Geo.distance($0, t.estimate), unit: AppSettings.shared.unit) + " away" } ?? ""))
                    .font(.caption2).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                SignalBars(rssi: t.bestRSSI, tint: t.band.tint)
                Text("\(t.bestRSSI)").font(.caption2.monospacedDigit()).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(12)
        .background(selected ? Theme.surfaceRaised : Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? Theme.gold.opacity(0.6) : Theme.stroke))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(t.displayName), \(t.band.label), \(t.isNewToYou ? "new to you, " : "")\(t.isOpen ? "open network, " : "")best \(t.bestRSSI) dBm, seen \(t.sightings) times")
        .accessibilityHint("Shows it on the map")
    }
}

// MARK: - Target detail

struct TargetDetailView: View {
    let target: TargetSummary
    /// From the run in progress (not saved yet).
    var live = false
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let t = target
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    BandIcon(band: t.band).scaleEffect(1.3).padding(4)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(t.displayName).font(.title3.weight(.heavy)).fontDesign(.rounded).foregroundStyle(Theme.text)
                            if t.isNewToYou { NewBadge() }
                        }
                        HStack(spacing: 6) {
                            BandTag(band: t.band)
                            if t.isOpen { Label("Open", systemImage: "lock.open.fill").font(.caption.weight(.bold)).foregroundStyle(Theme.danger) }
                            if live { Text("THIS RUN").font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(Theme.green) }
                        }
                    }
                }
                .padding(.top, 12)
                map
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        fact(t.band == .ble ? "MAC" : "BSSID", t.mac, mono: true)
                        if t.band != .ble { fact("Security", AuthMode.short(t.auth, band: t.band)) }
                        if t.channel > 0 { fact("Channel", "\(t.channel)") }
                        fact("Estimated at", Coordinates.format(lat: t.estimate.lat, lon: t.estimate.lon, as: settings.coordinateFormat), mono: true)
                        fact("First seen", t.firstSeen.formatted(date: .abbreviated, time: .shortened))
                        fact("Last seen", t.lastSeen.formatted(date: .abbreviated, time: .shortened))
                        fact("Best signal", "\(t.bestRSSI) dBm")
                        fact("Sightings", "\(t.sightings)" + (t.runs > 1 ? " over \(t.runs) runs" : ""))
                    }
                }
                CardHeader(title: "Signal trend")
                Card { trend }
                Text("The position is an estimate: the average of where it was heard, weighted toward the loudest sightings. Gold lines join each sighting to the estimate.")
                    .font(.caption).foregroundStyle(Theme.textSecondary).padding(.horizontal, 4)
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .wwScreen()
        .navigationTitle(t.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var map: some View {
        let t = target
        var o = MapOverlays()
        o.dots = [t.dot]
        o.dotsKey = t.key
        o.observations = t.observations
        o.selected = t.estimate
        o.selectedKey = t.key + "|\(t.observations.count)"
        let box = BBox.of(t.observations.map { LatLon($0.lat, $0.lon) } + [t.estimate])?.expand(30)
        return OSMMapView(fit: box, fitKey: t.key, overlays: o, reduceMotion: reduceMotion)
            .frame(height: 240)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke))
            .accessibilityLabel("Map: \(t.observations.count) sightings around the estimated position")
    }

    @ViewBuilder private var trend: some View {
        let obs = target.observations
        if obs.count < 2 {
            Text("Heard once (\(target.bestRSSI) dBm). The trend shows after more sightings.")
                .font(.callout).foregroundStyle(Theme.textSecondary)
        } else {
            Chart(Array(obs.enumerated()), id: \.offset) { _, o in
                LineMark(x: .value("Time", o.t), y: .value("dBm", o.rssi))
                    .foregroundStyle(target.band.tint)
                    .interpolationMethod(.monotone)
                PointMark(x: .value("Time", o.t), y: .value("dBm", o.rssi))
                    .foregroundStyle(target.band.tint)
                    .symbolSize(18)
            }
            .chartYScale(domain: (min(obs.map(\.rssi).min() ?? -95, -90) - 2)...(max(obs.map(\.rssi).max() ?? -40, -45) + 2))
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel().foregroundStyle(Theme.textSecondary)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: obsSpanDays > 1 ? .dateTime.month().day() : .dateTime.hour().minute())
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(height: 150)
            .accessibilityLabel("Signal over time, from \(obs.map(\.rssi).min() ?? 0) to \(obs.map(\.rssi).max() ?? 0) dBm")
        }
    }

    private var obsSpanDays: Double {
        guard let a = target.observations.first?.t, let b = target.observations.last?.t else { return 0 }
        return b.timeIntervalSince(a) / 86_400
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.subheadline).foregroundStyle(Theme.textSecondary)
                .lineLimit(1).fixedSize()
            Spacer(minLength: 8)
            // Long values (coordinates, dates) shrink a little, then wrap; never cut off.
            Text(value).font(mono ? .subheadline.monospaced() : .subheadline.weight(.semibold))
                .foregroundStyle(Theme.text).multilineTextAlignment(.trailing).textSelection(.enabled)
                .lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }
}
