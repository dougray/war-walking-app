// Offline street maps, adapted from Pocket Nomad's "Streets around me"
// (Map/StreetMaps.swift). Pocket Nomad: SPDX-License-Identifier: Apache-2.0.

import SwiftUI
import MapLibre

/// What an area download remembers about itself (stored as each pack's context).
struct OfflineAreaContext: Codable, Equatable {
    enum Kind: String, Codable { case wide, detail }
    var downloadID: UUID
    var kind: Kind
    var name: String
    var lat: Double
    var lon: Double
    var created: Date

    func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    static func decode(_ d: Data) -> OfflineAreaContext? { try? JSONDecoder().decode(OfflineAreaContext.self, from: d) }
}

/// "Download map for this area": the OSM dark style's tiles around a point,
/// kept in MapLibre's offline storage so the maps keep drawing streets with no
/// signal. Two packs per area like Pocket Nomad: wide (main roads, zoom 6-10,
/// 25 km) and detail (every street, zoom 11-14, 4 km; OpenFreeMap's vector
/// tiles stop at 14 and are over-zoomed past it). Only the tile requests go to
/// OpenFreeMap; your position isn't sent anywhere.
@MainActor
@Observable
final class OfflineMaps {
    static let shared = OfflineMaps()

    struct Area: Identifiable, Equatable {
        var id: UUID
        var name: String
        var created: Date
        var bytes: Int64
        var progress: Double
        var complete: Bool
        var downloading: Bool
    }

    static let wideRadiusKm = 25.0
    static let detailRadiusKm = 4.0

    private(set) var areas: [Area] = []
    private(set) var lastError: String?
    @ObservationIgnored private var packs: [MLNOfflinePack] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var packsObservation: NSKeyValueObservation?

    /// Starts watching MapLibre's offline storage.
    func start() {
        guard packsObservation == nil else { return }
        packsObservation = MLNOfflineStorage.shared.observe(\.packs, options: [.initial, .new]) { _, _ in
            Task { @MainActor in OfflineMaps.shared.reload() }
        }
        for name in [Notification.Name.MLNOfflinePackProgressChanged, .MLNOfflinePackError] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let message = (note.userInfo?[MLNOfflinePackUserInfoKey.error] as? NSError)?.localizedDescription
                MainActor.assumeIsolated {
                    if let message { OfflineMaps.shared.lastError = "Download problem: \(message)" }
                    OfflineMaps.shared.refresh()
                }
            })
        }
    }

    private func reload() {
        packs = (MLNOfflineStorage.shared.packs ?? []).filter { OfflineAreaContext.decode($0.context) != nil }
        for p in packs where p.state == .unknown { p.requestProgress() }
        refresh()
    }

    private func refresh() {
        let live = packs.filter { $0.state != .invalid }
        let pairs = live.compactMap { p in OfflineAreaContext.decode(p.context).map { (p, $0) } }
        areas = Dictionary(grouping: pairs, by: { $0.1.downloadID }).compactMap { id, group in
            guard let c = group.first?.1 else { return nil }
            let expected = group.reduce(UInt64(0)) { $0 + max($1.0.progress.countOfResourcesExpected, 1) }
            let done = group.reduce(UInt64(0)) { $0 + $1.0.progress.countOfResourcesCompleted }
            return Area(id: id, name: c.name, created: c.created,
                        bytes: Int64(group.reduce(UInt64(0)) { $0 + $1.0.progress.countOfBytesCompleted }),
                        progress: min(1, Double(done) / Double(expected)),
                        complete: group.count == 2 && group.allSatisfy { $0.0.state == .complete },
                        downloading: group.contains { $0.0.state == .active })
        }
        .sorted { $0.created > $1.created }
    }

    var isDownloading: Bool { areas.contains { $0.downloading } }

    func download(around center: LatLon, name: String) {
        start()
        lastError = nil
        let id = UUID()
        let base = OfflineAreaContext(downloadID: id, kind: .wide, name: name, lat: center.lat, lon: center.lon, created: Date())
        var detail = base
        detail.kind = .detail
        addPack(base, radiusKm: Self.wideRadiusKm, zooms: 6...10)
        addPack(detail, radiusKm: Self.detailRadiusKm, zooms: 11...14)
    }

    private func addPack(_ context: OfflineAreaContext, radiusKm: Double, zooms: ClosedRange<Int>) {
        let b = BBox.around(LatLon(context.lat, context.lon), radius: radiusKm * 1000)
        let bounds = MLNCoordinateBounds(sw: .init(latitude: b.south, longitude: b.west), ne: .init(latitude: b.north, longitude: b.east))
        let region = MLNTilePyramidOfflineRegion(styleURL: MapStyleURL.dark, bounds: bounds,
                                                 fromZoomLevel: Double(zooms.lowerBound), toZoomLevel: Double(zooms.upperBound))
        region.includesIdeographicGlyphs = false
        MLNOfflineStorage.shared.addPack(for: region, withContext: context.encoded()) { newPack, error in
            nonisolated(unsafe) let pack = newPack
            MainActor.assumeIsolated {
                if let error { OfflineMaps.shared.lastError = "Couldn't start the download: \(error.localizedDescription)" }
                pack?.resume()
            }
        }
    }

    func delete(_ area: Area) {
        for p in packs where OfflineAreaContext.decode(p.context)?.downloadID == area.id && p.state != .invalid {
            if p.state == .active { p.suspend() }
            MLNOfflineStorage.shared.removePack(p) { _ in
                MainActor.assumeIsolated { OfflineMaps.shared.reload() }
            }
        }
        areas.removeAll { $0.id == area.id }
    }
}

/// Map button: download the streets around here for offline use.
struct OfflineMapButton: View {
    let center: LatLon
    @State private var asked = false
    private var store: OfflineMaps { .shared }

    var body: some View {
        Button { asked = true } label: {
            MapRoundButton(symbol: store.isDownloading ? "arrow.down.circle.dotted" : "arrow.down.to.line",
                           tint: store.isDownloading ? Theme.cyan : Theme.text)
        }
        .accessibilityLabel("Download map for this area")
        .confirmationDialog("Download map for this area?", isPresented: $asked, titleVisibility: .visible) {
            Button("Download") { store.download(around: center, name: "Around " + Coordinates.format(lat: center.lat, lon: center.lon, as: .decimal)) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Streets within about 4 km and main roads within 25 km, from OpenFreeMap (OpenStreetMap data), so the map works without signal. Manage downloads in Settings > Offline maps.")
        }
        .onAppear { store.start() }
    }
}

struct OfflineMapsSection: View {
    @Environment(LocationTracker.self) private var location
    private var store: OfflineMaps { .shared }

    var body: some View {
        Section {
            Button {
                if let c = center { store.download(around: c, name: "Around " + Coordinates.format(lat: c.lat, lon: c.lon, as: .decimal)) }
            } label: {
                Label("Download map for this area", systemImage: "arrow.down.to.line")
            }
            .disabled(center == nil)
            if center == nil {
                Text("Needs your location first (Run tab or Settings > GPS).").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            ForEach(store.areas) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: a.bytes, countStyle: .file))
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    }
                    if a.complete {
                        Label("Ready offline", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.green)
                    } else {
                        ProgressView(value: a.progress).tint(Theme.cyan)
                        Text(a.downloading ? "Downloading \(Int(a.progress * 100))%" : "Paused at \(Int(a.progress * 100))%")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                .swipeActions { Button("Delete", role: .destructive) { store.delete(a) } }
                .accessibilityElement(children: .combine)
            }
            if let e = store.lastError { Text(e).font(.callout).foregroundStyle(Theme.danger) }
        } header: {
            IconHeader(title: "Offline maps", symbol: "map.fill", color: Color(hex: 0x14B87A))
        } footer: {
            Text("Saves OpenStreetMap streets (via OpenFreeMap, free, no key) for the area around you so maps still draw with no signal. Swipe to delete. OpenFreeMap updates its map weekly; download again now and then to stay current.")
        }
        .onAppear { store.start() }
    }

    private var center: LatLon? {
        if let l = location.latest { return LatLon(l.coordinate.latitude, l.coordinate.longitude) }
        return DemoMode.isOn ? LatLon(30.2672, -97.7431) : nil
    }
}
