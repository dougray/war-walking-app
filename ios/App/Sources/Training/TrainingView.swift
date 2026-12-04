import SwiftUI
import SwiftData
import Charts

/// Training analysis, reached from Profile: fitness/fatigue/form, weekly volume,
/// best efforts, splits and heart-rate zones per run, personal heatmap and
/// segments. All computed on this phone.
struct TrainingView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \RunRecord.startTime, order: .reverse) private var runs: [RunRecord]
    @State private var model = TrainingModel()
    @State private var maxHrText = ""
    @State private var restHrText = ""

    private var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("-WWDemoData") }
    private var unitM: Double { settings.unit.metersPerUnit }
    private var unit: String { settings.unit.label }

    var body: some View {
        List {
            if model.loading && !model.hasRuns {
                HStack { ProgressView().tint(Theme.green); Text("Crunching your runs...") }
                    .listRowBackground(Theme.surface)
            } else if !model.hasRuns {
                Text("Finish a run to see splits, pace, training load and best efforts here. Everything is computed on this phone.")
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.surface)
            }
            if let today = model.result.fitness.last, model.hasRuns { fitnessSection(today).wwRows() }
            if model.result.weeks.contains(where: { $0.runs > 0 }) { weeklySection.wwRows() }
            if model.result.bests.contains(where: { $0.seconds != nil }) { bestsSection.wwRows() }
            if let r = model.selected { runSection(r).wwRows() }
            if !model.result.heat.isEmpty { heatmapSection.wwRows() }
            if !model.result.segments.isEmpty { segmentsSection.wwRows() }
            hrSection.wwRows()
        }
        .wwScreen()
        .navigationTitle("Training")
        .task(id: runs.count) { await model.load(runs: runs.filter { !$0.simulated }, demo: isDemo) }
        .onAppear {
            maxHrText = "\(model.profile.maxHr)"
            restHrText = "\(model.profile.restHr)"
        }
    }

    // MARK: Fitness

    private func fitnessSection(_ today: FitnessDay) -> some View {
        Section {
            HStack {
                StatTile(value: String(format: "%.0f", today.ctl), label: "Fitness (CTL 42d)", color: Theme.green)
                StatTile(value: String(format: "%.0f", today.atl), label: "Fatigue (ATL 7d)", color: Theme.danger)
                StatTile(value: String(format: "%+.0f", today.tsb), label: "Form (TSB)", emphasis: true, color: Theme.cyan)
            }
            .padding(.vertical, 4)
            Chart {
                ForEach(model.result.fitness, id: \.date) { d in
                    LineMark(x: .value("Day", d.date, unit: .day), y: .value("Load", d.ctl), series: .value("Series", "Fitness"))
                        .foregroundStyle(by: .value("Series", "Fitness"))
                    LineMark(x: .value("Day", d.date, unit: .day), y: .value("Load", d.atl), series: .value("Series", "Fatigue"))
                        .foregroundStyle(by: .value("Series", "Fatigue"))
                    LineMark(x: .value("Day", d.date, unit: .day), y: .value("Load", d.tsb), series: .value("Series", "Form"))
                        .foregroundStyle(by: .value("Series", "Form"))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.textSecondary.opacity(0.4))
            }
            .chartForegroundStyleScale(["Fitness": Theme.green, "Fatigue": Theme.danger, "Form": Theme.cyan])
            .chartLegend(position: .bottom)
            .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.stroke); AxisValueLabel().foregroundStyle(Theme.textSecondary) } }
            .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.stroke); AxisValueLabel().foregroundStyle(Theme.textSecondary) } }
            .frame(height: 170)
        } header: {
            SectionLabel("Fitness, fatigue, form")
        } footer: {
            Text("Last 90 days. Load is TRIMP from heart rate in Apple Health, or an estimate from moving time when there's none.")
        }
    }

    // MARK: Weekly volume

    private var weeklySection: some View {
        Section {
            Chart(model.result.weeks, id: \.weekStart) { w in
                BarMark(x: .value("Week", w.weekStart, unit: .weekOfYear), y: .value(unit, w.distance / unitM))
                    .foregroundStyle(LinearGradient(colors: [Theme.cyan, Theme.green], startPoint: .bottom, endPoint: .top))
                    .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.textSecondary)
                }
            }
            .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.stroke); AxisValueLabel().foregroundStyle(Theme.textSecondary) } }
            .frame(height: 130)
            if let w = model.result.weeks.last {
                Text("This week: \(String(format: "%.1f", w.distance / unitM)) \(unit), \(formatDuration(w.seconds)) moving, \(w.runs) \(w.runs == 1 ? "run" : "runs")")
                    .font(.callout)
            }
        } header: { SectionLabel("Weekly volume (\(unit))") }
    }

    // MARK: Best efforts

    private var bestsSection: some View {
        Section {
            ForEach(model.result.bests) { b in
                HStack {
                    Text(b.label)
                    Spacer()
                    if let s = b.seconds {
                        VStack(alignment: .trailing) {
                            Text(formatDuration(s)).font(Theme.number(.body)).foregroundStyle(Theme.green)
                            if let d = b.start { Text(d.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(.secondary) }
                        }
                    } else {
                        Text("--").foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        } header: { SectionLabel("Best efforts") }
    }

    // MARK: One run

    private func runSection(_ r: RunAnalysis) -> some View {
        Section {
            Picker("Run", selection: Binding(get: { model.selectedId ?? r.id }, set: { model.selectedId = $0 })) {
                ForEach(model.result.runs.prefix(40)) { run in
                    Text("\(run.title) · \(run.start.formatted(.dateTime.month(.abbreviated).day()))").tag(run.id)
                }
            }
            let pace = r.distance > 0 ? formatDuration(r.movingSeconds / (r.distance / unitM)) + " /\(unit)" : "--"
            Text("\(String(format: "%.2f", r.distance / unitM)) \(unit) · \(formatDuration(r.movingSeconds)) moving · \(pace)"
                 + (r.avgHr.map { " · avg \($0) bpm" } ?? ""))
                .font(.callout)
            Text(String(format: "Load %.0f", r.load) + (r.loadFromHr ? " (TRIMP)" : " (estimated, no heart rate)"))
                .font(.caption).foregroundStyle(.secondary)
            let splits = settings.unit == .mi ? r.splitsMi : r.splitsKm
            if !splits.isEmpty {
                VStack(spacing: 4) {
                    HStack {
                        Text(unit.uppercased()).frame(width: 60, alignment: .leading)
                        Text("Pace").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Climb")
                    }
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(splits, id: \.index) { s in
                        HStack {
                            Text(s.distance < unitM - 1 ? String(format: "%d (%.2f)", s.index, s.distance / unitM) : "\(s.index)")
                                .frame(width: 60, alignment: .leading)
                            Text("\(formatDuration(s.pace(per: unitM))) /\(unit)").monospacedDigit()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "+%.0f m", s.elevationGain)).foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
            if let zones = r.hrZones {
                let floors = model.profile.zoneFloors
                Chart(Array(zones.enumerated()), id: \.offset) { i, secs in
                    BarMark(x: .value("Minutes", secs / 60), y: .value("Zone", "Z\(i + 1) \(floors[i])+"))
                        .foregroundStyle(zoneColor(i))
                        .annotation(position: .trailing) { Text(formatDuration(secs)).font(.caption2) }
                }
                .chartXAxisLabel("minutes")
                .frame(height: 150)
            }
        } header: {
            SectionLabel("Run")
        } footer: {
            if r.hrZones != nil { Text("Heart-rate zones use max \(model.profile.maxHr) bpm.") }
        }
    }

    private func zoneColor(_ i: Int) -> Color {
        [Theme.textSecondary, Theme.band24, Theme.green, Theme.bandBLE, Theme.danger][min(i, 4)]
    }

    // MARK: Heatmap + segments

    private var heatmapSection: some View {
        Section {
            let heat = model.result.heat.map { HeatPoint(at: LatLon($0.lat, $0.lon), weight: Double($0.count)) }
            OSMMapView(dark: colorScheme == .dark,
                       streets: model.result.segments.map { MapLine(points: $0.points, kind: "segment") },
                       streetsKey: "segments-\(model.result.segments.count)",
                       heat: heat, heatMax: Double(max(model.result.heat.map(\.count).max() ?? 1, 2)), heatRadiusScale: 0.25,
                       fit: BBox.of(heat.map(\.at)), fitKey: "heat-\(heat.count)")
                .frame(height: 260)
                .listRowInsets(EdgeInsets())
        } header: {
            SectionLabel("Personal heatmap")
        } footer: {
            Text("Every run on this phone; brighter = run more often. Yellow lines are your personal segments.")
        }
    }

    private var segmentsSection: some View {
        Section {
            ForEach(model.result.segments.prefix(10)) { s in
                HStack {
                    Text("Segment \(s.number) · \(String(format: "%.2f", s.length / unitM)) \(unit)")
                    Spacer()
                    Text("\(s.efforts.count)x · best \(s.best.map { formatDuration($0.seconds) } ?? "--")").bold().foregroundStyle(Theme.mapRoute)
                }
            }
        } header: {
            SectionLabel("Personal segments")
        } footer: {
            Text("Stretches you've run in the same direction on two or more runs, with your best time on each.")
        }
    }

    // MARK: Heart rate

    private var hrSection: some View {
        Section {
            HStack {
                TextField("Max HR", text: $maxHrText).keyboardType(.numberPad)
                TextField("Rest HR", text: $restHrText).keyboardType(.numberPad)
                Button("Save") {
                    let m = min(max(Int(maxHrText) ?? model.profile.maxHr, 120), 230)
                    let r = min(max(Int(restHrText) ?? model.profile.restHr, 30), m - 10)
                    model.profile = HrProfile(maxHr: m, restHr: r)
                    maxHrText = "\(m)"; restHrText = "\(r)"
                    Task { await model.load(runs: runs, demo: isDemo) }
                }
            }
            Button("Allow heart rate from Apple Health") {
                Task {
                    await TrainingHeartRate.requestAccess()
                    await model.load(runs: runs, demo: isDemo)
                }
            }
        } header: {
            SectionLabel("Heart-rate profile (max / resting)")
        } footer: {
            Text("Zones and training load use heart rate Apple Health has for each run (from your watch or a strap). WarWalker only reads it.")
        }
    }
}
