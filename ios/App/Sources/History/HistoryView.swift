import SwiftUI
import SwiftData

struct HistoryView: View {
    @Query(sort: \RunRecord.startTime, order: .reverse) private var runs: [RunRecord]
    @Environment(AppSettings.self) private var settings
    /// Screenshots only (`-WWDemoData` plus `-WWOpenTargets` / `-WWOpenTarget` / `-WWOpenRun`).
    @State private var openTargets = DemoMode.isOn && ProcessInfo.processInfo.arguments.contains { $0 == "-WWOpenTargets" || $0 == "-WWOpenTarget" }
    @State private var openRun: UUID?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if runs.isEmpty {
                        ContentUnavailableView("No runs yet", systemImage: "figure.run",
                                               description: Text("Finished runs appear here, with their route, networks and WiGLE upload state."))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, 60)
                    } else {
                        UploadsCard(runs: runs)
                        overview
                        NavigationLink { TargetsView() } label: { targetsLink }
                            .buttonStyle(.plain)
                        CardHeader(title: "Runs", trailing: "\(runs.count)")
                    }
                    ForEach(runs) { run in
                        NavigationLink(value: run.id) { HistoryRow(run: run) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .wwScreen()
            .navigationTitle("History")
            .navigationDestination(for: UUID.self) { id in
                if let run = runs.first(where: { $0.id == id }) { RunDetailView(run: run) }
            }
            .navigationDestination(isPresented: $openTargets) { TargetsView() }
            .navigationDestination(item: $openRun) { id in
                if let run = runs.first(where: { $0.id == id }) { RunDetailView(run: run) }
            }
            .task {
                if DemoMode.isOn, ProcessInfo.processInfo.arguments.contains("-WWOpenRun") { openRun = runs.first?.id }
            }
        }
    }

    private var targetsLink: some View {
        let nets = runs.reduce(0) { $0 + $1.apDiscovered }
        return HStack(spacing: 12) {
            SettingsIcon(symbol: "scope", color: Color(hex: 0xC98A00))
            VStack(alignment: .leading, spacing: 2) {
                Text("Targets").font(.headline).foregroundStyle(Theme.text)
                Text("Every network on a map: where it is, how loud, when").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text(RunFormat.count(nets)).font(Theme.number(.subheadline)).foregroundStyle(Theme.gold)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Targets: every network on a map")
    }

    /// Totals across every run, with a gradient header strip.
    private var overview: some View {
        let dist = runs.reduce(0) { $0 + $1.distanceMeters }
        let nets = runs.reduce(0) { $0 + $1.apDiscovered }
        let pts = runs.reduce(Int64(0)) { $0 + $1.pointsEarned }
        return VStack(spacing: 0) {
            HStack {
                Label("All runs", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.heavy)).fontDesign(.rounded)
                Spacer()
                Text("\(RunFormat.count(Int(pts))) pts").font(Theme.number(.subheadline))
            }
            .foregroundStyle(Theme.bgTop)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.primaryGradient)
            HStack {
                StatTile(value: "\(runs.count)", label: "Runs")
                StatTile(value: RunFormat.distance(dist, unit: settings.unit, decimals: 1), label: "Distance")
                StatTile(value: RunFormat.count(nets), label: "Networks", color: Theme.green)
            }
            .padding(.vertical, 14)
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.green.opacity(0.35), lineWidth: 1))
        .shadow(color: Theme.green.opacity(0.18), radius: 16)
    }
}

struct HistoryRow: View {
    let run: RunRecord
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Card(padding: 12) {
            HStack(alignment: .top, spacing: 12) {
                RouteSketch(points: run.routeSketch, lineWidth: 2)
                    .frame(width: 76, height: 76)
                    .background(SketchBackground())
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(run.displayTitle).font(.headline).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    }
                    Text(run.startTime.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        metric(RunFormat.distanceValue(run.distanceMeters, unit: settings.unit), settings.unit.label, Theme.text)
                        metric(RunFormat.count(run.apDiscovered), "nets", Theme.green)
                        metric(RunFormat.count(Int(run.pointsEarned)), "pts", Theme.gold)
                    }
                    HStack(spacing: 5) {
                        BandStat(band: .ghz24, count: run.wifi24)
                        BandStat(band: .ghz5, count: run.wifi5)
                        BandStat(band: .ghz6, count: run.wifi6)
                        BandStat(band: .ble, count: run.ble)
                    }
                    UploadBadge(run: run)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(run.displayTitle), \(run.startTime.formatted(date: .abbreviated, time: .shortened)), \(RunFormat.distance(run.distanceMeters, unit: settings.unit)), \(run.summary.line)")
    }

    private func metric(_ value: String, _ unit: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value).font(Theme.number(.title3)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            Text(unit).font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
        }
    }
}

struct UploadBadge: View {
    let run: RunRecord

    var body: some View {
        Group {
            if case .uploading(let p) = UploadCenter.shared.state(for: run) {
                Label("Uploading \(Int(p * 100))%", systemImage: "arrow.up.circle").foregroundStyle(Theme.cyan)
            } else if run.simulated {
                Label("Simulated, never uploaded", systemImage: "testtube.2").foregroundStyle(Theme.amber)
            } else if run.isUploaded {
                Label(run.newToWigle.map { "Synced to WiGLE · \($0) new to WiGLE" } ?? "Synced to WiGLE",
                      systemImage: "checkmark.icloud").foregroundStyle(Theme.green)
            } else if run.csvFileName == nil {
                Label("Nothing to upload", systemImage: "minus.circle").foregroundStyle(Theme.textSecondary)
            } else if run.syncError != nil {
                Label("Upload failed", systemImage: "exclamationmark.icloud").foregroundStyle(Theme.danger)
            } else {
                Label("Waiting to upload", systemImage: "icloud.and.arrow.up").foregroundStyle(Theme.cyan)
            }
        }
        .font(.caption.weight(.semibold))
    }
}

struct RunDetailView: View {
    @Bindable var run: RunRecord
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @State private var renaming = false
    @State private var newTitle = ""

    var body: some View {
        List {
            Section { RunMapPanel(run: run) }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            Section { RunSummaryCard(run: run) }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            Section { WigleUploadPanel(run: run, onOpenSettings: { AppNavigation.shared.tab = .settings }) }
                header: { SectionLabel("WiGLE") }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            Section {
                let splits = TrackMath.splits(for: sortedFixes, unitMeters: settings.unit.metersPerUnit)
                if splits.isEmpty {
                    Text("Splits appear for runs longer than one \(settings.unit == .km ? "kilometre" : "mile").")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(splits.enumerated()), id: \.offset) { i, s in
                    HStack {
                        Text("\(settings.unit.label) \(i + 1)")
                        Spacer()
                        Text(RunFormat.duration(Int(s))).font(Theme.number(.body, weight: .bold))
                    }
                }
            } header: { SectionLabel("Splits (\(settings.unit.label))") }
            .wwRows()
            Section {
                ShareCardButton(run: run)
                if let name = run.csvFileName, FileManager.default.fileExists(atPath: RunFiles.url(for: name).path) {
                    ShareLink(item: RunFiles.url(for: name)) {
                        Label("Share CSV (\(run.rowsLogged) rows)", systemImage: "square.and.arrow.up")
                    }
                }
                if let log = run.logFileName, FileManager.default.fileExists(atPath: RunFiles.url(for: log).path) {
                    NavigationLink { RunLogView(run: run, url: RunFiles.url(for: log)) } label: {
                        Label("Run log", systemImage: "doc.text.magnifyingglass")
                    }
                }
            } header: { SectionLabel("Files") }
            .wwRows()
            StravaRunSection(run: run).wwRows()
            Section {
                LabeledContent("Session", value: run.sessionName)
                if let s = run.scannerName { LabeledContent("Scanner", value: s + (run.scannerModel.map { " (\($0))" } ?? "")) }
                LabeledContent("Rows logged", value: RunFormat.count(run.rowsLogged))
                LabeledContent("Rows without location (dropped)", value: RunFormat.count(run.rowsDropped))
                if !run.marks.isEmpty { LabeledContent("Marks", value: "\(run.marks.count)") }
            } header: { SectionLabel("Details") }
            .wwRows()
        }
        .wwScreen()
        .navigationTitle(run.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Rename") { newTitle = run.title ?? ""; renaming = true }
        }
        .alert("Rename run", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Save") {
                let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                run.title = t.isEmpty ? nil : t
                try? context.save()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var sortedFixes: [PhoneFix] {
        run.track.sorted { $0.timestamp < $1.timestamp }.map {
            PhoneFix(timestamp: $0.timestamp, lat: $0.lat, lon: $0.lon, alt: $0.alt, accuracy: $0.horizontalAccuracy)
        }
    }

}

/// The end-of-run card: gradient header, route, networks, new to you, fresh ground, pace.
struct RunSummaryCard: View {
    let run: RunRecord
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.displayTitle).font(.headline.weight(.heavy)).fontDesign(.rounded).lineLimit(1)
                    Text(run.startTime.formatted(date: .abbreviated, time: .shortened)).font(.caption.weight(.semibold)).opacity(0.75)
                }
                Spacer()
                Text("\(RunFormat.count(Int(run.pointsEarned))) pts").font(Theme.number(.headline))
            }
            .foregroundStyle(Theme.bgTop)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Theme.primaryGradient)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    StatTile(value: RunFormat.distanceValue(run.distanceMeters, unit: settings.unit),
                             label: "Distance (\(settings.unit.label))", emphasis: true)
                    StatTile(value: RunFormat.duration(run.movingSeconds), label: "Moving time", emphasis: true)
                    StatTile(value: RunFormat.pace(RunFormat.paceSecondsPerKm(distance: run.distanceMeters,
                                                                              movingSeconds: run.movingSeconds),
                                                   unit: settings.unit, suffix: false),
                             label: "Pace /\(settings.unit.label)", emphasis: true)
                }
                HStack {
                    StatTile(value: RunFormat.count(run.apDiscovered), label: "Networks", color: Theme.green)
                    StatTile(value: RunFormat.count(run.newToYou), label: "New to you", color: Theme.gold)
                    StatTile(value: run.freshFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "--", label: "Fresh ground", color: Theme.cyan)
                    StatTile(value: run.newToWigle.map { RunFormat.count($0) } ?? "--", label: "New to WiGLE", color: Theme.green)
                }
                HStack(spacing: 8) {
                    BandChip(band: .ghz24, count: run.wifi24)
                    BandChip(band: .ghz5, count: run.wifi5)
                    BandChip(band: .ghz6, count: run.wifi6)
                    BandChip(band: .ble, count: run.ble)
                }
                let s = run.summary
                Text(s.line).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                if let note = s.note { Text(note).font(.caption).foregroundStyle(Theme.textSecondary) }
            }
            .padding(14)
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.green.opacity(0.35), lineWidth: 1))
    }
}

/// The "Uploads" card at the top of History: how many runs still owe WiGLE an
/// upload, and Upload all now.
struct UploadsCard: View {
    let runs: [RunRecord]
    @Environment(\.modelContext) private var context
    private var center: UploadCenter { .shared }

    var body: some View {
        let states = runs.map { center.state(for: $0) }
        let summary = UploadQueueSummary(states)
        if !summary.isEmpty {
            NavigationLink { UploadsView() } label: {
                Card(glow: summary.failed > 0 ? Theme.danger : Theme.cyan) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: summary.failed > 0 ? "exclamationmark.icloud.fill" : "icloud.and.arrow.up.fill")
                                .font(.title2).foregroundStyle(summary.failed > 0 ? Theme.danger : Theme.cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.title).font(.headline).foregroundStyle(Theme.text)
                                Text(summary.detail).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
                        }
                        if summary.needsKey > 0 && !WigleCredentials.hasCredentials && !DemoMode.isOn {
                            Button("Add your WiGLE key") { AppNavigation.shared.tab = .settings }
                                .buttonStyle(TintedButtonStyle(tint: Theme.amber))
                        } else if summary.canUploadAll {
                            Button {
                                Task { await center.uploadAll(context: context) }
                            } label: {
                                Label(center.uploadingAll ? "Uploading..." : "Upload all now", systemImage: "icloud.and.arrow.up")
                            }
                            .buttonStyle(TintedButtonStyle(tint: Theme.cyan))
                            .disabled(center.uploadingAll)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .contain)
        }
    }
}

/// Every run still waiting for WiGLE, with its state and an upload button.
struct UploadsView: View {
    @Query(sort: \RunRecord.startTime, order: .reverse) private var runs: [RunRecord]
    @Environment(\.modelContext) private var context
    private var center: UploadCenter { .shared }

    var body: some View {
        let queued = runs.filter { center.state(for: $0).isQueued }
        let done = runs.filter { if case .uploaded = center.state(for: $0) { return true } else { return false } }.prefix(10)
        List {
            Section {
                if queued.isEmpty {
                    Label("Every run with networks is on WiGLE.", systemImage: "checkmark.icloud.fill").foregroundStyle(Theme.green)
                }
                ForEach(queued) { run in row(run) }
                if queued.count > 1 {
                    Button {
                        Task { await center.uploadAll(context: context) }
                    } label: { Label(center.uploadingAll ? "Uploading..." : "Upload all now", systemImage: "icloud.and.arrow.up") }
                        .disabled(center.uploadingAll)
                }
            } header: { SectionLabel("Waiting") } footer: {
                Text("Runs keep their scan file on the phone until WiGLE takes it. Failed uploads retry when the app opens.")
            }
            .wwRows()
            if !done.isEmpty {
                Section {
                    ForEach(Array(done)) { run in row(run) }
                } header: { SectionLabel("Recently uploaded") }
                .wwRows()
            }
        }
        .wwScreen()
        .navigationTitle("Uploads")
        .refreshable { await center.followUp(context: context) }
    }

    private func row(_ run: RunRecord) -> some View {
        let state = center.state(for: run)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.displayTitle).font(.headline).foregroundStyle(Theme.text)
                    Text("\(run.startTime.formatted(date: .abbreviated, time: .shortened)) · \(RunFormat.count(run.apDiscovered)) networks")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                switch state {
                case .failed, .waiting, .waitingForWiFi:
                    Button(state == .waitingForWiFi ? "Upload on cellular" : (state == .waiting ? "Upload" : "Retry")) {
                        Task { await center.upload(run, context: context) }
                    }
                    .buttonStyle(TintedButtonStyle(tint: Theme.cyan))
                default: EmptyView()
                }
            }
            UploadBadge(run: run)
            if case .uploading(let p) = state { ProgressView(value: p).tint(Theme.cyan) }
            if case .failed(let e) = state { Text(e).font(.caption).foregroundStyle(Theme.danger) }
            if let t = WigleFollowUp.statusText(percentDone: run.wiglePercentDone, newToWigle: run.newToWigle), run.isUploaded {
                Text(t).font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The run's plain-text diary, viewable and shareable.
struct RunLogView: View {
    let run: RunRecord
    let url: URL

    var body: some View {
        ScrollView {
            Text((try? String(contentsOf: url, encoding: .utf8)) ?? "The log is empty.")
                .font(.caption.monospaced())
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .wwScreen()
        .navigationTitle("Run log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: url) }
    }
}
