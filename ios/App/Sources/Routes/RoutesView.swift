import SwiftUI
import SwiftData

/// Routes tab: an OpenStreetMap map with your scanned / fresh streets, WiGLE
/// density for context and the planned loop; the route planner; city completion.
struct RoutesView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \RunRecord.startTime, order: .reverse) private var runs: [RunRecord]
    @State private var model = RoutesModel()
    @State private var showPlanner = false
    @State private var showCityPicker = false
    @State private var activeName: String?
    @State private var cityQuery = ""

    private var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("-WWDemoData") }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                map
                    .frame(maxWidth: .infinity)
                    .frame(height: 360)
                    .overlay(alignment: .top) { mapControls }
                    .overlay(alignment: .bottomTrailing) { legend }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        status
                        if !model.showCity {
                            routeCard
                            areaCard
                        }
                        cityCard
                        Text("Streets and boundaries: OpenStreetMap via the Overpass API, cached on this phone for 30 days. Map: OpenFreeMap. Press and hold the map to move the start.")
                            .font(.caption2).foregroundStyle(Theme.textSecondary)
                    }
                    .padding()
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Routes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showPlanner = true } label: {
                        Label("Plan a route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                }
            }
            .sheet(isPresented: $showPlanner) { planner }
            .sheet(isPresented: $showCityPicker) { cityPicker }
            .onAppear {
                model.context = context
                activeName = model.activeRoute?.name
                if isDemo {
                    model.wigle = DemoData.wigleCells(around: DemoData.routesStart)
                    model.runDemo(runs: runs)
                } else {
                    model.restoreActiveRouteIfNeeded()
                    if model.start != nil && model.area == nil { model.loadArea() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .wwCoverageChanged)) { _ in
                activeName = model.activeRoute?.name
                model.refreshCoverage()
            }
        }
    }

    // MARK: Map

    private var map: some View {
        let shown = model.shown
        return OSMMapView(dark: colorScheme == .dark,
                          streets: shown?.lines ?? [],
                          streetsKey: (model.showCity ? "city-" : "area-") + (shown?.key ?? "none"),
                          heat: model.showCity ? [] : model.wigleHeat,
                          heatMax: model.wigleMax,
                          route: model.showCity ? [] : (model.route?.points ?? []),
                          start: model.showCity ? nil : model.start,
                          fit: model.fitBox,
                          fitKey: model.fitKey + (model.showCity ? "-c" : "-a"),
                          showsUserLocation: LocationTracker.shared.canTrack,
                          onLongPress: { p in
                              model.showCity = false
                              model.setStart(p)
                          })
    }

    private var mapControls: some View {
        HStack {
            if model.cityView != nil {
                Picker("Show", selection: $model.showCity) {
                    Text("Area").tag(false)
                    Text("City").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            Spacer()
            Toggle(isOn: $model.showWigle) { Label("WiGLE", systemImage: "flame") }
                .toggleStyle(.button)
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
                .tint(model.showWigle ? Theme.bandBLE : Theme.surfaceRaised)
        }
        .padding(8)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            legendItem(MapColors.scanned, "Scanned")
            legendItem(MapColors.fresh, "Fresh")
            if !model.showCity { legendItem(MapColors.route, "Route") }
        }
        .font(.caption2)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .foregroundStyle(Theme.text)
        .background(Theme.bgTop.opacity(0.8), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.stroke, lineWidth: 1))
        .padding(.trailing, 8).padding(.bottom, 26)
    }

    private func legendItem(_ c: UIColor, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(Color(c)).frame(width: 14, height: 4)
            Text(label)
        }
    }

    // MARK: Cards

    @ViewBuilder private var status: some View {
        if let busy = model.busy {
            HStack(spacing: 8) { ProgressView(); Text(busy).font(.callout) }
        }
        if let e = model.error {
            Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.danger)
        }
        if let n = model.note {
            Text(n).font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder private var routeCard: some View {
        if let r = model.route {
            card {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(RunFormat.distance(r.length, unit: settings.unit, decimals: 1)) loop").font(Theme.number(.title2)).foregroundStyle(Theme.text)
                    Spacer()
                    Text("\(Int((r.freshFraction * 100).rounded()))% fresh").font(Theme.number(.headline)).foregroundStyle(Theme.mapFresh)
                }
                Text("\(model.mode.label) · \(r.turns.count) turns · about \(RunFormat.duration(Int(r.length * model.paceSecondsPerMeter(runs: runs))))")
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
                let isActive = activeName != nil && model.activeRoute?.points == r.points
                HStack {
                    if isActive {
                        Label("Following on your next run", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green)
                        Spacer()
                        Button("Stop") { model.clearActiveRoute() }.font(.callout)
                    } else {
                        Button { model.useRoute(unit: settings.unit) } label: { Label("Use this route", systemImage: "figure.run") }
                            .buttonStyle(GradientButtonStyle(minHeight: 40, font: .callout.weight(.bold)))
                        Button("Clear") { model.clearRoute() }.buttonStyle(TintedButtonStyle(tint: Theme.textSecondary))
                    }
                }
                Text("Your run sends it to the scanner's e-ink map and the watch's Route page, with a tap before each turn.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                SectionLabel("Turns")
                ForEach(Array(r.turns.enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 10) {
                        Image(systemName: TurnList.symbol(t.dir)).foregroundStyle(Theme.mapRoute).frame(width: 22)
                        Text(TurnList.describe(t)).font(.callout).foregroundStyle(Theme.text)
                        Spacer()
                        if i < r.turnOffsets.count {
                            Text(RunFormat.distance(r.turnOffsets[i], unit: settings.unit, decimals: 2))
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
        } else {
            card {
                Text("Find a route").font(.headline).foregroundStyle(Theme.text)
                Text(model.start == nil
                     ? "Press and hold the map to pick a start, or start from where you are."
                     : "A loop from the white pin through streets you haven't scanned yet.")
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
                HStack {
                    Button { showPlanner = true } label: {
                        Label("Plan a route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    .buttonStyle(GradientButtonStyle(minHeight: 40, font: .callout.weight(.bold)))
                    Button("Start here") { model.useMyLocation() }.buttonStyle(TintedButtonStyle())
                }
                HStack(spacing: 8) {
                    Text("Loop from here:").font(.caption).foregroundStyle(Theme.textSecondary)
                    ForEach(QuickPick.allCases) { pick in
                        Button(pick.label) { model.quickPick(pick, runs: runs) }
                            .buttonStyle(TintedButtonStyle(tint: Theme.green))
                            .disabled(model.busy != nil)
                    }
                }
                if let saved = model.activeRoute {
                    Label("Following \(saved.name) on your next run", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(Theme.green)
                }
            }
        }
    }

    @ViewBuilder private var areaCard: some View {
        if let a = model.area {
            card {
                Text("Your streets around here").font(.headline).foregroundStyle(Theme.text)
                completionRow(a.completion)
                if model.showWigle && !model.wigle.isEmpty {
                    Text("WiGLE density (orange glow) for \(model.wigle.count) blocks of ~250 m, cached on this phone. Up to 25 lookups a day with your WiGLE key.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else if model.showWigle {
                    Button("Fill in WiGLE density") { model.fillWigle() }.buttonStyle(TintedButtonStyle(tint: Theme.bandBLE))
                }
            }
        }
    }

    private var cityCard: some View {
        card {
            Text("City completion").font(.headline).foregroundStyle(Theme.text)
            if let c = model.city, let v = model.cityView {
                Text(c.name).font(.title3.bold()).foregroundStyle(Theme.text)
                completionRow(v.completion)
            } else {
                Text("Pick a city to see how much of it you've scanned, street by street.")
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
            Button(model.city == nil ? "Pick a city" : "Change city") { showCityPicker = true }.buttonStyle(TintedButtonStyle(tint: Theme.cyan))
        }
    }

    private func completionRow(_ c: Completion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "%.1f%% of streets scanned", c.fraction * 100))
                .font(Theme.number(.title3)).foregroundStyle(Theme.mapScanned)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.stroke)
                    Capsule().fill(Theme.primaryGradient)
                        .frame(width: max(8, geo.size.width * min(max(c.fraction, 0), 1)))
                        .shadow(color: Theme.green.opacity(0.5), radius: 4)
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityLabel("Streets scanned")
            .accessibilityValue(String(format: "%.0f percent", c.fraction * 100))
            Text("\(c.coveredSegments) of \(c.totalSegments) street segments · \(RunFormat.distance(c.coveredM, unit: settings.unit, decimals: 1)) of \(RunFormat.distance(c.totalM, unit: settings.unit, decimals: 1))")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    // MARK: Planner sheet

    private var planner: some View {
        NavigationStack {
            Form {
                Section("Start") {
                    if let s = model.start {
                        Text(String(format: "%.5f, %.5f", s.lat, s.lon)).font(.callout.monospacedDigit())
                    } else {
                        Text("No start yet. Press and hold the map, or use your location.").foregroundStyle(.secondary)
                    }
                    Button("Use my location") { model.useMyLocation() }
                }
                Section("Length") {
                    Picker("Target", selection: $model.target) {
                        Text("Distance").tag(RoutesModel.Target.distance)
                        Text("Time").tag(RoutesModel.Target.time)
                    }
                    .pickerStyle(.segmented)
                    if model.target == .distance {
                        let shown = model.targetKm * 1000 / settings.unit.metersPerUnit
                        Stepper(String(format: "%.1f %@", shown, settings.unit.label), value: $model.targetKm, in: 1...21, step: 0.5)
                    } else {
                        Stepper("\(Int(model.targetMinutes)) min", value: $model.targetMinutes, in: 10...180, step: 5)
                        Text("About \(RunFormat.distance(model.targetMeters(runs: runs), unit: settings.unit, decimals: 1)) at your usual pace.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Mode", selection: $model.mode) {
                        ForEach(RouteMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Mode") } footer: { Text(model.mode.explanation) }
            }
            .navigationTitle("Plan a route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showPlanner = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Find route") {
                        model.showCity = false
                        model.findRoute(runs: runs)
                        showPlanner = false
                    }
                    .disabled(model.start == nil)
                }
            }
        }
    }

    // MARK: City picker sheet

    private var cityPicker: some View {
        NavigationStack {
            List {
                Section {
                    Button { model.findCitiesHere() } label: { Label("City at the start point", systemImage: "location") }
                    HStack {
                        TextField("Search a city by name", text: $cityQuery)
                            .textInputAutocapitalization(.words)
                            .onSubmit { model.searchCities(cityQuery) }
                        Button("Search") { model.searchCities(cityQuery) }
                    }
                }
                if let busy = model.busy { HStack { ProgressView(); Text(busy) } }
                if let e = model.error { Text(e).foregroundStyle(.red) }
                Section {
                    ForEach(model.cities) { c in
                        Button {
                            model.selectCity(c)
                            showCityPicker = false
                        } label: {
                            VStack(alignment: .leading) {
                                Text(c.name).foregroundStyle(.primary)
                                if !c.subtitle.isEmpty { Text(c.subtitle).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } footer: {
                    Text("City boundaries come from OpenStreetMap. A big city's streets are a large one-time download, then cached for 30 days.")
                }
            }
            .navigationTitle("Pick a city")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showCityPicker = false } } }
        }
    }
}
