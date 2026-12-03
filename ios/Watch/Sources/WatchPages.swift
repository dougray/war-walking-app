import SwiftUI

// Sized with Dynamic Type text styles and minimumScaleFactor so the same
// layout reads on a 40 mm SE and a 49 mm Ultra. Colours: Shared/Theme.swift
// ("Night Radar") on a black background.

struct StartView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                RadarScope(active: false, compact: true)
                    .frame(width: 54, height: 54)
                Text("WarWalker").font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(Theme.text)
                ForEach(WatchActivity.allCases, id: \.self) { a in
                    Button {
                        WorkoutPrefsWatch.activity = a
                        model.start(a)
                    } label: {
                        Label("Start \(a.label.lowercased())", systemImage: a == .running ? "figure.run" : "figure.walk")
                            .font(.system(.body, design: .rounded).weight(.bold))
                            .foregroundStyle(a == .running ? Theme.bgTop : Theme.text)
                            .frame(maxWidth: .infinity)
                    }
                    .tint(a == .running ? Theme.green : Theme.cyan.opacity(0.35))
                    .buttonStyle(.borderedProminent)
                }
                Text(model.phoneReachable ? "Your iPhone starts scanning with it." : "Open WarWalker on your iPhone to scan.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                if let e = model.lastError { Text(e).font(.footnote).foregroundStyle(Theme.danger) }
            }
        }
    }
}

/// Page 1: distance, pace, time, heart rate.
struct RunPage: View {
    @Environment(WatchModel.self) private var model
    @State private var confirmStop = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 2) {
                Text(RunFormat.duration(model.elapsedSeconds))
                    .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                    .foregroundStyle(Theme.gold)
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6).lineLimit(1)
                metric(RunFormat.distanceValue(model.distance, unit: model.unit), model.unit.label.uppercased(), Theme.green)
                metric(RunFormat.pace(model.pace, unit: model.unit, suffix: false), "/\(model.unit.label.uppercased())", Theme.cyan)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(model.displayHeartRate.map(String.init) ?? "--")
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(Theme.text)
                    Image(systemName: "heart.fill").foregroundStyle(Theme.danger).font(.footnote)
                }
                .minimumScaleFactor(0.6).lineLimit(1)
                if model.phoneRunning, let notice = model.snapshot.notice {
                    Label(notice, systemImage: "iphone")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.gold)
                        .lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { confirmStop = true } label: { Image(systemName: "stop.fill").foregroundStyle(.white) }
                    .tint(Theme.danger)
            }
        }
        .confirmationDialog("End this run?", isPresented: $confirmStop) {
            Button("End run", role: .destructive) { model.stop() }
        }
        .navigationTitle("Run")
    }

    private func metric(_ value: String, _ unit: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit()).foregroundStyle(Theme.text)
            Text(unit).font(.footnote.weight(.bold)).foregroundStyle(color)
        }
        .minimumScaleFactor(0.6).lineLimit(1)
    }
}

/// Page 2: networks, new to you, per band, scanner link + GPS, with a small radar.
struct ScanPage: View {
    @Environment(WatchModel.self) private var model
    @State private var book = RadarBlipBook()
    @State private var lastPerBand: [String: Int] = [:]
    @State private var blipSeq = 0

    var body: some View {
        let s = model.snapshot
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(RunFormat.count(s.networksTotal))
                        .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundStyle(Theme.green)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("+\(RunFormat.count(s.newToYou)) new")
                        .font(.system(.headline, design: .rounded).weight(.bold)).foregroundStyle(Theme.gold)
                        .minimumScaleFactor(0.7).lineLimit(1)
                }
                Spacer(minLength: 0)
                RadarScope(active: s.phase == .running, blips: book.blips, lifetime: model.demo ? 600 : 5, compact: true)
                    .frame(width: 54, height: 54)
                    .padding(.trailing, 8)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                GridRow { band(.ghz24, s); band(.ghz5, s) }
                GridRow { band(.ghz6, s); band(.ble, s) }
            }
            HStack(spacing: 10) {
                Label(s.scannerConnected ? "Linked" : "No link",
                      systemImage: s.scannerConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(s.scannerConnected ? Theme.green : Theme.danger)
                Label(s.scannerGPSFix ? "GPS" : "No GPS",
                      systemImage: s.scannerGPSFix ? "location.fill" : "location.slash")
                    .foregroundStyle(s.scannerGPSFix ? Theme.green : Theme.amber)
            }
            .font(.caption2.weight(.semibold)).labelStyle(.titleAndIcon).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .navigationTitle("Scan")
        .onAppear {
            lastPerBand = s.perBand
            if model.demo { seedDemoBlips() }
        }
        .onChange(of: s.perBand) { _, now in
            // One blip per band that grew since the last snapshot.
            for b in RadioBand.allCases where (now[b.rawValue] ?? 0) > (lastPerBand[b.rawValue] ?? 0) {
                blipSeq += 1
                book.add(id: "\(b.rawValue)-\(blipSeq)", color: b.tint, strength: Double.random(in: 0.1...0.9),
                         highlight: false, active: true)
            }
            lastPerBand = now
        }
    }

    /// Screenshots: a few blips so the radar isn't empty.
    private func seedDemoBlips() {
        book.lifetime = 600
        for (i, b) in [RadioBand.ghz24, .ghz5, .ble, .ghz6, .ghz24].enumerated() {
            book.add(id: "demo-\(i)", color: b.tint, strength: [0.3, 0.6, 0.45, 0.2, 0.75][i], highlight: false,
                     active: true, now: Date().addingTimeInterval(-Double(i) * 0.5))
        }
    }

    private func band(_ b: RadioBand, _ s: RunSnapshot) -> some View {
        HStack(spacing: 4) {
            Circle().fill(b.tint).frame(width: 6, height: 6)
            Text(b.shortLabel).font(.caption2.weight(.bold)).foregroundStyle(b.tint)
            Text(RunFormat.count(s.perBand[b.rawValue] ?? 0))
                .font(.system(.body, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.text)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}

/// Page 3: next turn, street, distance to it, % fresh so far.
struct RoutePage: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let s = model.snapshot
        VStack(spacing: 4) {
            if let turn = s.nextTurn {
                Image(systemName: TurnSymbol.systemImage(turn.dir))
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(Theme.mapRoute)
                    .shadow(color: Theme.mapRoute.opacity(0.5), radius: 6)
                    .frame(maxHeight: 56)
                Text(s.nextTurnDistance.map { distanceText($0) } ?? TurnSymbol.words(turn.dir))
                    .font(.system(.title2, design: .rounded).weight(.heavy).monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(turn.street ?? TurnSymbol.words(turn.dir))
                    .font(.headline).foregroundStyle(Theme.text)
                    .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.7)
            } else {
                Image(systemName: "map").font(.title).foregroundStyle(Theme.textSecondary)
                Text("No route").font(.headline).foregroundStyle(Theme.text)
                Text("Pick one in Routes on your iPhone.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            Text(s.freshFraction.map { "\(Int(($0 * 100).rounded()))% fresh" } ?? "-- fresh")
                .font(.footnote.weight(.bold)).foregroundStyle(Theme.green)
        }
        .frame(maxWidth: .infinity)
        .navigationTitle("Route")
    }

    private func distanceText(_ meters: Double) -> String {
        if model.unit == .mi {
            let feet = meters * 3.28084
            return feet < 1000 ? "\(Int((feet / 10).rounded()) * 10) ft" : RunFormat.distance(meters, unit: .mi, decimals: 1)
        }
        return meters < 1000 ? "\(Int((meters / 5).rounded()) * 5) m" : RunFormat.distance(meters, unit: .km, decimals: 1)
    }
}
