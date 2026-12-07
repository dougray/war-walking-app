import SwiftUI
import SwiftData

/// Which tab is showing; lets a sheet or card jump to Settings.
@MainActor
@Observable
final class AppNavigation {
    static let shared = AppNavigation()
    var tab: RootView.Tab = RootView.initialTab
}

/// The end-of-run sheet: a map of the run with its track and networks, the
/// stats, and the WiGLE upload live (progress, transaction id, WiGLE's
/// processing result, or the error with Retry).
struct RunSummarySheet: View {
    @Environment(RunEngine.self) private var engine

    var body: some View {
        // Re-keyed when the run is saved, so the query below picks it up.
        RunSummaryContent(runID: engine.lastFinishedRunID).id(engine.lastFinishedRunID)
    }
}

private struct RunSummaryContent: View {
    @Environment(RunEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Query private var runs: [RunRecord]

    init(runID: UUID?) {
        let id = runID ?? UUID()
        _runs = Query(filter: #Predicate<RunRecord> { $0.id == id })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let run = runs.first {
                        RunMapPanel(run: run, height: 250, showsChips: false)
                        RunStatsCard(run: run)
                        ShareCardButton(run: run).buttonStyle(.borderedProminent).tint(Theme.green).foregroundStyle(Theme.bgTop)
                            .frame(maxWidth: .infinity)
                        CardHeader(title: "WiGLE")
                        WigleUploadPanel(run: run, onOpenSettings: { dismiss(); AppNavigation.shared.tab = .settings })
                        if engine.phase == .idle, let m = engine.lastMessage, engine.lastFinishedRunID == run.id {
                            Text(m).font(.footnote).foregroundStyle(Theme.textSecondary).padding(.horizontal, 4)
                        }
                    } else {
                        VStack(spacing: 14) {
                            ProgressView().tint(Theme.green).scaleEffect(1.3)
                            Text("Saving your run...").font(.headline).foregroundStyle(Theme.text)
                            Text("Checking steps in Apple Health and writing the scan file.")
                                .font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 60)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .wwScreen()
            .navigationTitle(runs.first?.displayTitle ?? "Run finished")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
        }
    }
}

/// Distance, time, pace, networks, new, fresh and per-band chips.
struct RunStatsCard: View {
    let run: RunRecord
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Card(glow: Theme.green) {
            VStack(spacing: 14) {
                HStack {
                    StatTile(value: RunFormat.distanceValue(run.distanceMeters, unit: settings.unit),
                             label: "Distance (\(settings.unit.label))", emphasis: true)
                    StatTile(value: RunFormat.duration(run.movingSeconds), label: "Moving time", emphasis: true)
                    StatTile(value: RunFormat.count(Int(run.pointsEarned)), label: "Points", emphasis: true, color: Theme.gold)
                }
                HStack {
                    StatTile(value: RunFormat.count(run.apDiscovered), label: "Networks", color: Theme.green)
                    StatTile(value: RunFormat.count(run.newToYou), label: "New to you", color: Theme.gold)
                    StatTile(value: run.newToWigle.map { RunFormat.count($0) } ?? "--", label: "New to WiGLE", color: Theme.cyan)
                }
                HStack(spacing: 8) {
                    BandChip(band: .ghz24, count: run.wifi24)
                    BandChip(band: .ghz5, count: run.wifi5)
                    BandChip(band: .ghz6, count: run.wifi6)
                    BandChip(band: .ble, count: run.ble)
                }
                let s = run.summary
                Text(s.line).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
                if let note = s.note { Text(note).font(.caption).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }
}

/// A run's WiGLE upload, live. Used by the end-of-run sheet and History.
struct WigleUploadPanel: View {
    @Bindable var run: RunRecord
    var onOpenSettings: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(RunEngine.self) private var engine
    @State private var checking = false
    private var center: UploadCenter { .shared }

    var body: some View {
        let state = center.state(for: run)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                switch state {
                case .simulated:
                    row("testtube.2", Theme.amber, "Simulated run", "It used a simulated scanner's made-up networks, so it never goes to WiGLE, Strava or Apple Health.")
                case .nothingToUpload:
                    row("minus.circle", Theme.textSecondary, "Nothing to upload", "No networks with a location were logged on this run.")
                case .uploading(let p):
                    row("icloud.and.arrow.up", Theme.cyan, "Uploading to WiGLE...", "\(RunFormat.count(run.rowsLogged)) rows, \(RunFormat.count(run.apDiscovered)) networks")
                    ProgressView(value: p).tint(Theme.cyan)
                        .accessibilityValue("\(Int(p * 100)) percent")
                case .uploaded(let t):
                    row("checkmark.icloud.fill", Theme.green, "Uploaded to WiGLE", "Transaction \(t)")
                    if let s = WigleFollowUp.statusText(percentDone: run.wiglePercentDone, newToWigle: run.newToWigle) {
                        Label(s, systemImage: run.newToWigle == nil ? "hourglass" : "sparkles")
                            .font(.callout.weight(.semibold)).foregroundStyle(run.newToWigle == nil ? Theme.textSecondary : Theme.gold)
                    } else {
                        Text("WiGLE processes uploads in the background; the \"new to WiGLE\" count appears here when it's done.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    HStack {
                        if run.newToWigle == nil && WigleCredentials.hasCredentials {
                            Button {
                                Task { checking = true; await center.followUp(context: context); checking = false }
                            } label: {
                                if checking { ProgressView() } else { Text("Check WiGLE results") }
                            }
                            .buttonStyle(TintedButtonStyle(tint: Theme.cyan))
                            .disabled(checking)
                        }
                        Link("Your uploads on wigle.net", destination: URL(string: "https://wigle.net/uploads")!)
                            .font(.callout.weight(.semibold)).foregroundStyle(Theme.cyan)
                    }
                case .failed(let e):
                    row("exclamationmark.icloud.fill", Theme.danger, "Upload failed", e)
                    uploadButton("Retry upload", force: true)
                    Text("The scan file stays on the phone until WiGLE takes it.").font(.caption).foregroundStyle(Theme.textSecondary)
                case .needsKey:
                    row("key.fill", Theme.amber, "Add your WiGLE key to upload",
                        "Paste the API Name and Token from wigle.net > Account > API in Settings. The scan file waits on the phone.")
                    if let onOpenSettings {
                        Button("Open WiGLE settings", action: onOpenSettings).buttonStyle(TintedButtonStyle(tint: Theme.amber))
                    }
                case .waitingForWiFi:
                    row("wifi", Theme.cyan, "Waiting for Wi-Fi", "Wi-Fi-only uploads are on (Settings > WiGLE). It uploads when you're on Wi-Fi.")
                    uploadButton("Upload now on cellular", force: true)
                case .waiting:
                    if engine.phase == .saving && engine.lastFinishedRunID == run.id && AppSettings.shared.autoUpload {
                        row("icloud.and.arrow.up", Theme.cyan, "Upload starting...", "Sending the scan file to WiGLE.")
                        ProgressView().tint(Theme.cyan)
                    } else {
                        row("icloud.and.arrow.up", Theme.cyan, "Ready to upload", AppSettings.shared.autoUpload
                            ? "It will upload automatically when it can." : "Automatic upload is off (Settings > WiGLE).")
                        uploadButton("Upload to WiGLE now", force: true)
                    }
                }
            }
        }
        .animation(.snappy, value: state)
    }

    private func row(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color).frame(width: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Theme.text)
                Text(detail).font(.callout).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func uploadButton(_ title: String, force: Bool) -> some View {
        Button {
            Task { await center.upload(run, context: context, force: force) }
        } label: {
            Label(title, systemImage: "icloud.and.arrow.up")
        }
        .buttonStyle(GradientButtonStyle(kind: .primary, minHeight: 46, font: .headline.weight(.heavy)))
    }
}
