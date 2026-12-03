import SwiftUI
import MapLibre

/// Map rendering: MapLibre Native (open source, no API key) with OpenFreeMap's
/// styles, which are built from OpenStreetMap data and free with no key or
/// usage limit. Attribution (OpenFreeMap, OpenMapTiles, OpenStreetMap
/// contributors) stays on. Same source as Android.
enum MapStyleURL {
    static let dark = URL(string: "https://tiles.openfreemap.org/styles/dark")!
    static let light = URL(string: "https://tiles.openfreemap.org/styles/positron")!
}

/// Line colours shared by the map layers and their legends (Theme's map tokens).
enum MapColors {
    static let scanned = UIColor(Theme.mapScanned)   // #3DFFA2
    static let fresh = UIColor(Theme.mapFresh)       // #FF4D6D
    static let route = UIColor(Theme.mapRoute)       // #FFC94D
    static let segment = UIColor(Theme.mapRoute)
    static let track = UIColor(Theme.green)
    static let gold = UIColor(Theme.gold)
    static let bg = UIColor(Theme.bgTop)
    static func band(_ b: RadioBand) -> UIColor { UIColor(b.tint) }
}

/// The extra layers the Run, History, summary and Targets maps draw. Each
/// list comes with a key that changes when the list does, so MapLibre sources
/// are only rebuilt when something actually changed.
struct MapOverlays {
    /// The run's track (radar green).
    var track: [LatLon] = []
    var trackKey = ""
    /// Networks (band-coloured dots, gold ring when new to you).
    var dots: [NetworkDot] = []
    var dotsKey = ""
    /// Signal-coverage hexagons, coloured by best RSSI.
    var hexes: [SignalHex.Cell] = []
    var hexKey = ""
    /// Where one selected target was heard (small rings) and its estimate.
    var observations: [TargetObservation] = []
    var selected: LatLon?
    var selectedKey = ""
    /// Your position (puck with a heading arrow when known).
    var puck: LatLon?
    var puckHeading: Double?
    /// Keep the camera on the puck.
    var follow = false
    /// Bump to re-centre on the puck now.
    var recenter = 0
    /// Zoom used when following.
    var followZoom = 16.0
}

/// One polyline on the map; `kind` picks its colour ("scanned", "fresh", "segment").
struct MapLine: Equatable {
    var points: [LatLon]
    var kind: String
}

/// A weighted point for a heatmap layer.
struct HeatPoint: Equatable {
    var at: LatLon
    var weight: Double
}

/// A MapLibre map with WarWalker's overlay layers: street coverage, a heatmap
/// (WiGLE density on Routes, your runs on Training), a planned route and a start pin.
struct OSMMapView: UIViewRepresentable {
    var dark = true
    var streets: [MapLine] = []
    /// Changes when `streets` does (comparing thousands of lines every update would be slow).
    var streetsKey = ""
    var heat: [HeatPoint] = []
    /// Heat weight that maps to full intensity.
    var heatMax: Double = 10
    /// 1 for ~250 m WiGLE cells; smaller for the fine personal heatmap.
    var heatRadiusScale: Double = 1
    var route: [LatLon] = []
    var start: LatLon?
    /// Camera: fitted to this box whenever `fitKey` changes.
    var fit: BBox?
    var fitKey = ""
    var showsUserLocation = false
    var onLongPress: ((LatLon) -> Void)?
    var overlays = MapOverlays()
    /// False: the map ignores touches (a card inside a scroll view).
    var interactive = true
    /// The user dragged the map (turn follow-me off).
    var onUserPan: (() -> Void)?
    /// A network dot was tapped (its key).
    var onTapDot: ((String) -> Void)?
    /// Respect Reduce Motion: no animated camera moves.
    var reduceMotion = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: dark ? MapStyleURL.dark : MapStyleURL.light)
        view.delegate = context.coordinator
        view.logoView.isHidden = true
        view.attributionButton.isHidden = false
        view.allowsRotating = false
        view.showsUserLocation = showsUserLocation
        let c = start ?? fit?.center ?? LatLon(39, -98)
        view.setCenter(CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon), zoomLevel: start != nil || fit != nil ? 14 : 3, animated: false)
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPress(_:)))
        view.addGestureRecognizer(press)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        // Don't steal MapLibre's own double-tap zoom.
        for g in view.gestureRecognizers ?? [] { if let t = g as? UITapGestureRecognizer, t.numberOfTapsRequired == 2 { tap.require(toFail: t) } }
        view.addGestureRecognizer(tap)
        view.isUserInteractionEnabled = interactive
        if let p = overlays.puck, overlays.follow {
            view.setCenter(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), zoomLevel: overlays.followZoom, animated: false)
        }
        view.accessibilityLabel = "Map"
        return view
    }

    func updateUIView(_ view: MLNMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(view)
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: OSMMapView
        private var styleReady = false
        private var streetsKey: String?
        private var heatKey: String?
        private var routeKey: String?
        private var startKey: String?
        private var fitKey: String?
        private var darkShown: Bool?
        private var trackKey: String?
        private var dotsKey: String?
        private var hexKey: String?
        private var selKey: String?
        private var puckKey: String?
        private var recenterSeen = 0
        private var lastFollowCenter: LatLon?

        init(_ parent: OSMMapView) { self.parent = parent }

        func sync(_ view: MLNMapView) {
            if darkShown != nil && darkShown != parent.dark {
                styleReady = false
                view.styleURL = parent.dark ? MapStyleURL.dark : MapStyleURL.light
            }
            darkShown = parent.dark
            if parent.fitKey != fitKey, let box = parent.fit {
                fitKey = parent.fitKey
                fitCamera(view, box)
            }
            view.isUserInteractionEnabled = parent.interactive
            syncCamera(view)
            guard styleReady, let style = view.style else { return }
            syncHeat(style)
            syncHexes(style)
            syncStreets(style)
            syncRoute(style)
            syncTrack(style)
            syncDots(style)
            syncSelection(style)
            syncStart(style)
            syncPuck(style)
        }

        /// Follow-me: keep the puck centred (no animation with Reduce Motion).
        private func syncCamera(_ view: MLNMapView) {
            let o = parent.overlays
            guard let p = o.puck else { return }
            let force = o.recenter != recenterSeen
            recenterSeen = o.recenter
            guard o.follow || force else { lastFollowCenter = nil; return }
            if !force, let last = lastFollowCenter, Geo.distance(last, p) < 1 { return }
            let first = lastFollowCenter == nil
            lastFollowCenter = p
            let c = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
            if first || force {
                view.setCenter(c, zoomLevel: max(view.zoomLevel, o.followZoom), animated: !parent.reduceMotion && view.bounds.width > 0)
            } else {
                view.setCenter(c, animated: !parent.reduceMotion)
            }
        }

        private func point(_ p: LatLon, _ attrs: [String: Any] = [:]) -> MLNPointFeature {
            let f = MLNPointFeature()
            f.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
            f.attributes = attrs
            return f
        }

        private func syncTrack(_ style: MLNStyle) {
            let o = parent.overlays
            guard o.trackKey != trackKey else { return }
            trackKey = o.trackKey
            let source = replace(style, source: "ww-track", features: o.track.count > 1 ? [polyline(o.track)] : [])
            guard style.layer(withIdentifier: "ww-track") == nil else { return }
            let glow = MLNLineStyleLayer(identifier: "ww-track-glow", source: source)
            glow.lineColor = NSExpression(forConstantValue: MapColors.track)
            glow.lineWidth = NSExpression(forConstantValue: 9)
            glow.lineOpacity = NSExpression(forConstantValue: 0.18)
            glow.lineJoin = NSExpression(forConstantValue: "round")
            glow.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(glow)
            let layer = MLNLineStyleLayer(identifier: "ww-track", source: source)
            layer.lineColor = NSExpression(forConstantValue: MapColors.track)
            layer.lineWidth = NSExpression(forConstantValue: 3.5)
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(layer)
        }

        private func syncDots(_ style: MLNStyle) {
            let o = parent.overlays
            guard o.dotsKey != dotsKey else { return }
            dotsKey = o.dotsKey
            let features: [MLNShape & MLNFeature] = o.dots.map {
                point(LatLon($0.lat, $0.lon), ["k": $0.key, "b": $0.band.rawValue, "n": $0.isNew ? 1 : 0])
            }
            let source = replace(style, source: "ww-dots", features: features)
            guard style.layer(withIdentifier: "ww-dots") == nil else { return }
            let layer = MLNCircleStyleLayer(identifier: "ww-dots", source: source)
            layer.circleColor = NSExpression(format: "TERNARY(b == '2.4', %@, TERNARY(b == '5', %@, TERNARY(b == '6', %@, %@)))",
                                             MapColors.band(.ghz24), MapColors.band(.ghz5), MapColors.band(.ghz6), MapColors.band(.ble))
            layer.circleRadius = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                                              [11: 1.6, 15: 3.2, 18: 6])
            layer.circleStrokeColor = NSExpression(format: "TERNARY(n == 1, %@, %@)", MapColors.gold, MapColors.bg)
            layer.circleStrokeWidth = NSExpression(format: "TERNARY(n == 1, 1.6, 0.6)")
            layer.circleOpacity = NSExpression(forConstantValue: 0.92)
            style.addLayer(layer)
        }

        private func syncHexes(_ style: MLNStyle) {
            let o = parent.overlays
            guard o.hexKey != hexKey else { return }
            hexKey = o.hexKey
            let features: [MLNShape & MLNFeature] = o.hexes.map { cell in
                var coords = cell.corners.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                let f = MLNPolygonFeature(coordinates: &coords, count: UInt(coords.count))
                f.attributes = ["r": cell.bestRSSI, "c": cell.networks]
                return f
            }
            let source = replace(style, source: "ww-hex", features: features)
            guard style.layer(withIdentifier: "ww-hex") == nil else { return }
            let layer = MLNFillStyleLayer(identifier: "ww-hex", source: source)
            // Weak red -> amber -> cyan -> strong radar green.
            layer.fillColor = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:(r, 'linear', nil, %@)", [
                -95: UIColor(Theme.danger), -82: UIColor(Theme.amber), -70: UIColor(Theme.cyan), -55: UIColor(Theme.green),
            ])
            layer.fillOpacity = NSExpression(forConstantValue: 0.32)
            layer.fillOutlineColor = NSExpression(forConstantValue: UIColor(Theme.bgTop).withAlphaComponent(0.5))
            style.addLayer(layer)
        }

        private func syncSelection(_ style: MLNStyle) {
            let o = parent.overlays
            guard o.selectedKey != selKey else { return }
            selKey = o.selectedKey
            var features: [MLNShape & MLNFeature] = o.observations.map { point(LatLon($0.lat, $0.lon), ["r": $0.rssi, "s": 0]) }
            if let sel = o.selected {
                // Spokes from each sighting to the estimate.
                for ob in o.observations { features.append(polyline([LatLon(ob.lat, ob.lon), sel], attributes: ["s": 2])) }
                features.append(point(sel, ["s": 1]))
            }
            let source = replace(style, source: "ww-sel", features: features)
            guard style.layer(withIdentifier: "ww-sel") == nil else { return }
            let spokes = MLNLineStyleLayer(identifier: "ww-sel-spokes", source: source)
            spokes.predicate = NSPredicate(format: "s == 2")
            spokes.lineColor = NSExpression(forConstantValue: MapColors.gold)
            spokes.lineWidth = NSExpression(forConstantValue: 1)
            spokes.lineOpacity = NSExpression(forConstantValue: 0.45)
            spokes.lineDashPattern = NSExpression(forConstantValue: [2, 2])
            style.addLayer(spokes)
            let obs = MLNCircleStyleLayer(identifier: "ww-sel-obs", source: source)
            obs.predicate = NSPredicate(format: "s == 0")
            obs.circleRadius = NSExpression(forConstantValue: 5)
            obs.circleColor = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:(r, 'linear', nil, %@)", [
                -95: UIColor(Theme.danger), -80: UIColor(Theme.amber), -65: UIColor(Theme.cyan), -50: UIColor(Theme.green),
            ])
            obs.circleOpacity = NSExpression(forConstantValue: 0.85)
            obs.circleStrokeColor = NSExpression(forConstantValue: MapColors.bg)
            obs.circleStrokeWidth = NSExpression(forConstantValue: 1)
            style.addLayer(obs)
            let pin = MLNCircleStyleLayer(identifier: "ww-sel", source: source)
            pin.predicate = NSPredicate(format: "s == 1")
            pin.circleRadius = NSExpression(forConstantValue: 9)
            pin.circleColor = NSExpression(forConstantValue: MapColors.gold)
            pin.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            pin.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
            style.addLayer(pin)
        }

        private func syncPuck(_ style: MLNStyle) {
            let o = parent.overlays
            let key = o.puck.map { String(format: "%.6f,%.6f,%.0f", $0.lat, $0.lon, o.puckHeading ?? -1) } ?? ""
            guard key != puckKey else { return }
            puckKey = key
            if style.image(forName: "ww-puck") == nil {
                style.setImage(PuckImage.make(arrow: false), forName: "ww-puck")
                style.setImage(PuckImage.make(arrow: true), forName: "ww-puck-dir")
            }
            var features: [MLNShape & MLNFeature] = []
            if let p = o.puck {
                features.append(point(p, ["h": o.puckHeading ?? 0, "i": o.puckHeading == nil ? "ww-puck" : "ww-puck-dir"]))
            }
            let source = replace(style, source: "ww-puck", features: features)
            guard style.layer(withIdentifier: "ww-puck") == nil else { return }
            let layer = MLNSymbolStyleLayer(identifier: "ww-puck", source: source)
            layer.iconImageName = NSExpression(forKeyPath: "i")
            layer.iconRotation = NSExpression(forKeyPath: "h")
            layer.iconRotationAlignment = NSExpression(forConstantValue: "map")
            layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            style.addLayer(layer)
        }

        private func fitCamera(_ view: MLNMapView, _ box: BBox) {
            let apply = {
                if box.north - box.south < 1e-6 && box.east - box.west < 1e-6 {
                    view.setCenter(CLLocationCoordinate2D(latitude: box.south, longitude: box.west), zoomLevel: 15, animated: false)
                } else {
                    let b = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: box.south, longitude: box.west),
                                                ne: CLLocationCoordinate2D(latitude: box.north, longitude: box.east))
                    view.setVisibleCoordinateBounds(b, edgePadding: UIEdgeInsets(top: 40, left: 24, bottom: 40, right: 24), animated: false)
                }
            }
            if view.bounds.width > 0 { apply() } else { DispatchQueue.main.async(execute: apply) }
        }

        private func replace(_ style: MLNStyle, source id: String, features: [MLNShape & MLNFeature]) -> MLNShapeSource {
            if let s = style.source(withIdentifier: id) as? MLNShapeSource {
                s.shape = MLNShapeCollectionFeature(shapes: features)
                return s
            }
            let s = MLNShapeSource(identifier: id, shape: MLNShapeCollectionFeature(shapes: features), options: nil)
            style.addSource(s)
            return s
        }

        private func polyline(_ pts: [LatLon], attributes: [String: Any] = [:]) -> MLNPolylineFeature {
            var coords = pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let f = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
            f.attributes = attributes
            return f
        }

        private func syncHeat(_ style: MLNStyle) {
            let key = "\(parent.heat.count)|\(parent.heat.first?.at.lat ?? 0)|\(parent.heat.reduce(0) { $0 + $1.weight })|\(parent.heatMax)"
            guard key != heatKey else { return }
            heatKey = key
            let features: [MLNShape & MLNFeature] = parent.heat.map { h in
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: h.at.lat, longitude: h.at.lon)
                f.attributes = ["w": h.weight]
                return f
            }
            let source = replace(style, source: "ww-heat", features: features)
            guard style.layer(withIdentifier: "ww-heat") == nil else { return }
            let layer = MLNHeatmapStyleLayer(identifier: "ww-heat", source: source)
            layer.heatmapWeight = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:(w, 'linear', nil, %@)",
                                               [0: 0.05, max(parent.heatMax, 1): 1])
            // Radius roughly matches the data spacing (WiGLE cells are ~250 m) so cells blend.
            layer.heatmapRadius = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'exponential', 2, %@)",
                                               [10: 3 * parent.heatRadiusScale, 14: 40 * parent.heatRadiusScale, 17: 320 * parent.heatRadiusScale])
            layer.heatmapIntensity = NSExpression(forConstantValue: 1.6)
            layer.heatmapOpacity = NSExpression(forConstantValue: 0.65)
            layer.heatmapColor = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($heatmapDensity, 'linear', nil, %@)", [
                0: UIColor.clear,
                0.1: UIColor(red: 1, green: 0.79, blue: 0.30, alpha: 0.35),   // amber #FFC94D
                0.5: UIColor(red: 1, green: 0.54, blue: 0.36, alpha: 0.6),    // #FF8A5B
                1: UIColor(red: 1, green: 0.30, blue: 0.43, alpha: 0.85),     // red #FF4D6D
            ])
            style.addLayer(layer)
        }

        private func syncStreets(_ style: MLNStyle) {
            guard parent.streetsKey != streetsKey else { return }
            streetsKey = parent.streetsKey
            let source = replace(style, source: "ww-streets", features: parent.streets.map { polyline($0.points, attributes: ["s": $0.kind]) })
            guard style.layer(withIdentifier: "ww-streets") == nil else { return }
            let layer = MLNLineStyleLayer(identifier: "ww-streets", source: source)
            layer.lineColor = NSExpression(format: "TERNARY(s == 'scanned', %@, TERNARY(s == 'segment', %@, %@))",
                                           MapColors.scanned, MapColors.segment, MapColors.fresh)
            layer.lineWidth = NSExpression(format: "TERNARY(s == 'segment', 3.5, 2.2)")
            layer.lineOpacity = NSExpression(forConstantValue: 0.8)
            layer.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(layer)
        }

        private func syncRoute(_ style: MLNStyle) {
            let key = "\(parent.route.count)|\(parent.route.first?.lat ?? 0)|\(parent.route.last?.lon ?? 0)"
            guard key != routeKey else { return }
            routeKey = key
            let features: [MLNShape & MLNFeature] = parent.route.count > 1 ? [polyline(parent.route)] : []
            let source = replace(style, source: "ww-route", features: features)
            guard style.layer(withIdentifier: "ww-route") == nil else { return }
            let layer = MLNLineStyleLayer(identifier: "ww-route", source: source)
            layer.lineColor = NSExpression(forConstantValue: MapColors.route)
            layer.lineWidth = NSExpression(forConstantValue: 5)
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(layer)
        }

        private func syncStart(_ style: MLNStyle) {
            let key = parent.start.map { "\($0.lat),\($0.lon)" } ?? ""
            guard key != startKey else { return }
            startKey = key
            var features: [MLNShape & MLNFeature] = []
            if let s = parent.start {
                let f = MLNPointFeature()
                f.coordinate = CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon)
                features.append(f)
            }
            let source = replace(style, source: "ww-start", features: features)
            guard style.layer(withIdentifier: "ww-start") == nil else { return }
            let layer = MLNCircleStyleLayer(identifier: "ww-start", source: source)
            layer.circleRadius = NSExpression(forConstantValue: 8)
            layer.circleColor = NSExpression(forConstantValue: UIColor.white)
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.black)
            layer.circleStrokeWidth = NSExpression(forConstantValue: 2)
            style.addLayer(layer)
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view = g.view as? MLNMapView, let onTap = parent.onTapDot else { return }
            let p = g.location(in: view)
            let rect = CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28)
            let hits = view.visibleFeatures(in: rect, styleLayerIdentifiers: ["ww-dots"])
            // Nearest dot to the finger.
            let best = hits.min { a, b in
                let pa = view.convert(a.coordinate, toPointTo: view), pb = view.convert(b.coordinate, toPointTo: view)
                return hypot(pa.x - p.x, pa.y - p.y) < hypot(pb.x - p.x, pb.y - p.y)
            }
            if let key = best?.attribute(forKey: "k") as? String { onTap(key) }
        }

        nonisolated func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            MainActor.assumeIsolated {
                if reason.contains(.gesturePan) || reason.contains(.gesturePinch) { parent.onUserPan?() }
            }
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let view = g.view as? MLNMapView else { return }
            let c = view.convert(g.location(in: view), toCoordinateFrom: view)
            parent.onLongPress?(LatLon(c.latitude, c.longitude))
        }

        nonisolated func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            MainActor.assumeIsolated {
                styleReady = true
                streetsKey = nil; heatKey = nil; routeKey = nil; startKey = nil
                trackKey = nil; dotsKey = nil; hexKey = nil; selKey = nil; puckKey = nil
                sync(mapView)
            }
        }
    }
}

/// The "you are here" puck: radar-green dot with a white rim, plus a heading
/// arrow when the direction is known. Drawn once, registered as style images.
enum PuckImage {
    static func make(arrow: Bool) -> UIImage {
        let size = CGSize(width: 44, height: 44)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let center = CGPoint(x: 22, y: 22)
            if arrow {
                c.setFillColor(UIColor(Theme.green).withAlphaComponent(0.35).cgColor)
                c.move(to: CGPoint(x: 22, y: 1))
                c.addLine(to: CGPoint(x: 32, y: 16))
                c.addLine(to: CGPoint(x: 12, y: 16))
                c.closePath()
                c.fillPath()
                c.setFillColor(UIColor(Theme.green).cgColor)
                c.move(to: CGPoint(x: 22, y: 4))
                c.addLine(to: CGPoint(x: 28, y: 13))
                c.addLine(to: CGPoint(x: 16, y: 13))
                c.closePath()
                c.fillPath()
            }
            c.setFillColor(UIColor(Theme.green).withAlphaComponent(0.22).cgColor)
            c.fillEllipse(in: CGRect(x: center.x - 13, y: center.y - 13, width: 26, height: 26))
            c.setFillColor(UIColor.white.cgColor)
            c.fillEllipse(in: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16))
            c.setFillColor(UIColor(Theme.green).cgColor)
            c.fillEllipse(in: CGRect(x: center.x - 5.5, y: center.y - 5.5, width: 11, height: 11))
        }
    }
}
