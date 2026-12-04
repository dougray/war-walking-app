import SwiftUI

struct RunView: View {
    @Environment(RunEngine.self) private var engine
    @Environment(ScannerManager.self) private var scanner
    @Environment(AppSettings.self) private var settings
    @Environment(LocationTracker.self) private var location

    @State private var book = RadarBlipBook()
    @State private var mapModel = RunMapModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if scanner.demoActive { DemoScannerBanner() }
                    hero
                    startStopButton
                    LiveMapCard(model: mapModel)
                    CardHeader(title: "GPS", trailing: settings.coordinateFormat == .dmm ? "deg + min" : "decimal")
                    Card { GPSStatusCard() }
                    ScannerStatusRow().padding(14).background(cardBackground)
                    CardHeader(title: "This run")
                    Card { statsGrid }
                    CardHeader(title: "Networks by band", trailing: RunFormat.count(engine.networksTotal) + " total")
                    Card {
                        HStack(spacing: 4) {
                            // A lite scanner (2.4 GHz + BLE) has no 5 / 6 GHz gauges to show.
                            ForEach(scannerProfile.visibleBands, id: \.self) {
                                BandGauge(band: $0, count: engine.count($0), total: engine.networksTotal)
                            }
                        }
                    }
                    CardHeader(title: "Live networks", trailing: engine.liveNetworks.isEmpty ? nil : "newest first")
                    liveList
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .wwScreen()
            .navigationTitle("Run")
        }
        .onAppear {
            book.prime(engine.liveNetworks.map(\.key))
            mapModel.start()
            DemoSummary.showIfAsked(engine: engine)
        }
        .onDisappear { mapModel.stop() }
        .sheet(isPresented: Bindable(engine).showsSummary) {
            RunSummarySheet()
                .presentationBackground(Theme.bgBottom)
        }
        .alert(AlwaysPrompt.title, isPresented: Bindable(engine).showsAlwaysPrompt) {
            Button("Continue") { AlwaysPrompt.asked = true; location.requestAlways() }
            Button("Not now", role: .cancel) { AlwaysPrompt.asked = true }
        } message: {
            Text(AlwaysPrompt.message)
        }
        .onChange(of: engine.networksTotal) { old, new in
            if new < old { book.reset() }
            for n in engine.liveNetworks.prefix(12) {
                book.add(id: n.key, color: n.band.tint, strength: Double(min(max(n.rssi + 95, 0), 60)) / 60,
                         highlight: n.isNewToYou, active: engine.phase == .running)
            }
        }
    }

    private var scannerProfile: ScannerProfile {
        DemoRun.isActive ? .full : ScannerProfile(hello: scanner.hello)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
            .fill(Theme.surface)
            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    // MARK: Hero: radar + headline numbers

    private var isRunning: Bool { engine.phase == .running }

    private var hero: some View {
        Card(glow: Theme.green) {
            VStack(spacing: 14) {
                HStack {
                    HStack(spacing: 8) {
                        PulsingDot(color: isRunning ? Theme.green : Theme.textSecondary, pulsing: isRunning)
                        Text(engine.phase == .saving ? "SAVING" : (isRunning ? "SCANNING" : "READY"))
                            .font(.caption.weight(.heavy)).tracking(1.6)
                            .foregroundStyle(isRunning ? Theme.green : Theme.textSecondary)
                    }
                    Spacer()
                    if isRunning {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(RunFormat.duration(engine.startedAt.map { Int(ctx.date.timeIntervalSince($0)) } ?? 0))
                                .font(Theme.number(.subheadline, weight: .bold))
                                .foregroundStyle(Theme.text)
                                .contentTransition(.numericText())
                        }
                    }
                }
                ZStack {
                    RadarScope(active: isRunning, blips: book.blips)
                        .frame(maxWidth: 270)
                    if !isRunning {
                        VStack(spacing: 2) {
                            Text("Ready").font(.system(.title2, design: .rounded).weight(.heavy)).foregroundStyle(Theme.text)
                            Text(scanner.isReady ? "Scanner linked" : "Tap Start run")
                                .font(.caption).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Theme.bgTop.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(isRunning
                    ? "Radar: scanning, \(RunFormat.count(engine.networksTotal)) networks found"
                    : "Radar: ready")
                HStack(alignment: .top, spacing: 0) {
                    StatTile(value: RunFormat.count(engine.networksTotal), label: "Networks", emphasis: true, color: Theme.green)
                    StatTile(value: RunFormat.count(engine.newToYou), label: "New to you", emphasis: true, color: Theme.gold)
                    StatTile(value: engine.freshFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "--",
                             label: "Fresh ground", emphasis: true, color: Theme.cyan)
                }
                .animation(.snappy, value: engine.networksTotal)
            }
        }
    }

    @ViewBuilder private var startStopButton: some View {
        switch engine.phase {
        case .idle:
            Button {
                location.requestPermission()
                engine.start()
            } label: {
                Label("Start run", systemImage: "play.fill")
            }
            .buttonStyle(GradientButtonStyle(kind: .primary))
            if let msg = engine.lastMessage {
                Button { engine.showsSummary = true } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(msg).font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.leading)
                        if engine.lastFinishedRunID != nil {
                            Text("Last run's summary and WiGLE upload").font(.callout.weight(.semibold)).foregroundStyle(Theme.green)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .disabled(engine.lastFinishedRunID == nil)
            }
            if !scanner.isReady && !DemoRun.isActive {
                Text(scanner.isPaired
                     ? "The scanner isn't connected. The run still records your route, and networks start arriving when it connects."
                     : "No scanner paired: pair one in Settings to log networks. A run without it only records your route.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary).padding(.horizontal, 4)
            }
        case .running:
            Button(role: .destructive) {
                Task { await engine.stop() }
            } label: {
                Label("Stop run", systemImage: "stop.fill")
            }
            .buttonStyle(GradientButtonStyle(kind: .danger))
            if engine.simulatedScanner {
                Label("Simulated networks: this run will not be uploaded.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.amber)
            }
        case .saving:
            Button { engine.showsSummary = true } label: {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.green)
                    Text("Finishing the run: see summary").foregroundStyle(Theme.text)
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(cardBackground)
            }
            .buttonStyle(.plain)
        }
    }

    private var statsGrid: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let elapsed = engine.startedAt.map { Int(ctx.date.timeIntervalSince($0)) } ?? 0
            VStack(spacing: 16) {
                HStack {
                    StatTile(value: RunFormat.distanceValue(engine.distance, unit: settings.unit),
                             label: "Distance (\(settings.unit.label))", emphasis: true)
                    StatTile(value: RunFormat.duration(elapsed), label: "Time", emphasis: true)
                }
                Rectangle().fill(Theme.stroke).frame(height: 1)
                HStack {
                    StatTile(value: RunFormat.pace(engine.pace, unit: settings.unit, suffix: false),
                             label: "Pace /\(settings.unit.label)")
                    StatTile(value: engine.heartRate.map(String.init) ?? "--", label: "Heart rate",
                             color: engine.heartRate == nil ? Theme.text : Theme.danger)
                    StatTile(value: engine.liveSteps.map { RunFormat.count($0) } ?? "--", label: "Steps")
                }
            }
            .animation(.snappy, value: elapsed)
        }
    }

    // MARK: Live list

    private var liveList: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                if engine.liveNetworks.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.title3).foregroundStyle(Theme.green.opacity(0.7))
                        Text(isRunning
                             ? "Waiting for the scanner's first networks..."
                             : "Start a run to see networks as the scanner finds them.")
                            .font(.callout).foregroundStyle(Theme.textSecondary)
                    }
                    .padding(16)
                }
                let shown = Array(engine.liveNetworks.prefix(100))
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, n in
                    LiveNetworkRow(network: n)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    if i < shown.count - 1 {
                        Rectangle().fill(Theme.stroke).frame(height: 1).padding(.leading, 56)
                    }
                }
            }
        }
    }
}

struct ScannerStatusRow: View {
    @Environment(ScannerManager.self) private var scanner
    @Environment(RunEngine.self) private var engine

    private enum Link { case linked, searching, lost }

    private var link: Link {
        if scanner.isReady || DemoRun.isActive { return .linked }
        switch scanner.state {
        case .connecting, .connected, .searching: return .searching
        default: return .lost
        }
    }

    private var linkColor: Color {
        switch link {
        case .linked: return Theme.green
        case .searching: return Theme.amber
        case .lost: return Theme.danger
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(linkColor.opacity(0.14)).frame(width: 42, height: 42)
                Image(systemName: link == .linked ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(linkColor)
            }
            .overlay(alignment: .topTrailing) { PulsingDot(color: linkColor, pulsing: link != .lost).offset(x: 2, y: -2) }
            VStack(alignment: .leading, spacing: 2) {
                Text(DemoRun.isActive ? "WarWalker-3F2A" : (scanner.connectedName ?? AppSettings.shared.pairedScannerName ?? "Scanner"))
                    .font(.headline).foregroundStyle(Theme.text)
                Text(DemoRun.isActive ? "Connected" : scanner.state.label)
                    .font(.caption.weight(.semibold)).foregroundStyle(linkColor)
                if !DemoRun.isActive, scanner.isReady, let lite = ScannerProfile(hello: scanner.hello).liteSummary {
                    Text(lite).font(.caption2).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Spacer()
            if let s = scanner.lastStatus, scanner.isReady {
                let profile = ScannerProfile(hello: scanner.hello)
                VStack(alignment: .trailing, spacing: 3) {
                    Label(s.bat.map { "\($0)%" } ?? "--", systemImage: batterySymbol(s))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.text)
                    if !profile.hasGPS {
                        // Lite scanner: no GPS is how it is built, not a fault.
                        Label("Phone GPS", systemImage: "iphone")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    } else {
                        Label(s.gps.hasFix ? "\(s.gps.sats) sats" : "No GPS fix",
                              systemImage: s.gps.hasFix ? "location.fill" : "location.slash")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(s.gps.hasFix ? Theme.text : Theme.amber)
                    }
                    if engine.marks > 0 {
                        Label("\(engine.marks) marks", systemImage: "flag.fill").font(.caption).foregroundStyle(Theme.gold)
                    }
                }
            } else if DemoRun.isActive {
                VStack(alignment: .trailing, spacing: 3) {
                    Label("78%", systemImage: "battery.75").font(.caption.monospacedDigit()).foregroundStyle(Theme.text)
                    Label("9 sats", systemImage: "location.fill").font(.caption.monospacedDigit()).foregroundStyle(Theme.text)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func batterySymbol(_ s: StatusEvent) -> String {
        if s.charging { return "battery.100.bolt" }
        switch s.bat ?? 0 {
        case 75...: return "battery.100"
        case 50..<75: return "battery.75"
        case 25..<50: return "battery.50"
        case 10..<25: return "battery.25"
        default: return "battery.0"
        }
    }
}

struct LiveNetworkRow: View {
    let network: LiveNetwork

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(network.band.tint.opacity(0.16))
                Image(systemName: network.band.symbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(network.band.tint)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(network.name.isEmpty ? "(hidden)" : network.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(network.name.isEmpty ? Theme.textSecondary : Theme.text)
                        .lineLimit(1)
                    if network.isNewToYou { NewBadge() }
                }
                HStack(spacing: 6) {
                    BandTag(band: network.band)
                    Text(network.mac)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                SignalBars(rssi: network.rssi, tint: network.band.tint)
                Text("\(network.rssi)").font(.caption2.monospacedDigit()).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(network.name.isEmpty ? "Hidden network" : network.name), \(network.band.label), \(network.isNewToYou ? "new to you, " : "")\(network.rssi) dBm")
    }
}

/// Run tab, while the built-in demo scanner is connected.
struct DemoScannerBanner: View {
    @Environment(ScannerManager.self) private var scanner

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "testtube.2").font(.headline).foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Demo scanner: made-up networks").font(.subheadline.weight(.bold)).foregroundStyle(Theme.text)
                Text("Runs are marked Simulated and never uploaded.").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 6)
            Button("Stop demo") { scanner.stopDemo() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(Theme.amber)
        }
        .padding(12)
        .background(Theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.amber.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
