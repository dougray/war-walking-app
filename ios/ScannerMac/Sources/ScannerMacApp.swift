import SwiftUI
import AppKit

@main
struct ScannerMacApp: App {
    @State private var core = ScannerCore()

    init() {
        #if DEBUG
        // Debug aid: `WarWalkerScannerMac --export-eink <dir>` writes the Pi's demo screens
        // through this port (compare with pi/docs/screens) and quits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--export-eink"), i + 1 < args.count {
            for url in EinkDemo.export(to: URL(fileURLWithPath: args[i + 1])) { print(url.path) }
            exit(0)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup("WarWalker Scanner (Mac)") {
            ScannerMacView(core: core)
                .frame(minWidth: 980, minHeight: 680)
        }
    }
}

struct ScannerMacView: View {
    @Bindable var core: ScannerCore
    /// The Pi shows its boot splash while the radios start; so does the preview, briefly.
    @State private var splash = true

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 14) {
                controls
                SectionLabel("E-ink preview")
                HStack(alignment: .top, spacing: 16) {
                    ForEach(ScannerCore.Page.allCases) { p in
                        VStack(spacing: 8) {
                            // The panel itself stays black on white, like the real e-ink.
                            EinkScreen(core: core, page: p, splash: splash)
                                .padding(6)
                                .background(Color(hex: 0x1A1F2B), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(core.page == p ? Theme.green : Theme.stroke, lineWidth: core.page == p ? 2.5 : 1))
                                .shadow(color: core.page == p ? Theme.green.opacity(0.45) : .clear, radius: 12)
                                .onTapGesture { core.page = p }
                            Text(p.title.uppercased())
                                .font(.caption.weight(.bold)).tracking(1.2)
                                .foregroundStyle(core.page == p ? Theme.green : Theme.textSecondary)
                        }
                    }
                }
                .task {
                    try? await Task.sleep(for: .seconds(2.5))
                    withAnimation(.easeOut(duration: 0.3)) { splash = false }
                }
                Spacer()
            }
            .padding(18)
            .frame(minWidth: 860)

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("Commands from the phone")
                List(core.commandLog, id: \.self) {
                    Text($0).font(.caption.monospaced()).foregroundStyle(Theme.cyan)
                        .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
                .frame(minHeight: 160)
                SectionLabel("Rows sent (newest first)")
                List(core.recentRows) { r in
                    HStack(spacing: 10) {
                        bandChip(r.kind)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name.isEmpty ? "(hidden)" : r.name).lineLimit(1)
                                .foregroundStyle(r.name.isEmpty ? Theme.textSecondary : Theme.text)
                            Text("\(r.mac)  \(r.detail)").font(.caption2.monospaced()).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Text("\(r.rssi)").font(.caption.monospacedDigit()).foregroundStyle(Theme.text)
                        Image(systemName: r.located ? "location.fill" : "location.slash")
                            .foregroundStyle(r.located ? Theme.green : Theme.amber)
                    }
                    .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
            }
            .padding(18)
            .frame(minWidth: 340)
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.green)
        .preferredColorScheme(.dark)
    }

    private func bandChip(_ kind: String) -> some View {
        let band = RadioBand.allCases.first { $0.label == kind }
        let tint = band?.tint ?? Theme.textSecondary
        return Text(band?.shortLabel ?? kind)
            .font(.caption2.weight(.heavy)).monospacedDigit()
            .foregroundStyle(tint)
            .frame(width: 44)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 0.5))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                RadarScope(active: core.subscribers > 0, compact: true)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(core.localName).font(.system(.title2, design: .rounded).weight(.heavy)).foregroundStyle(Theme.text)
                    HStack(spacing: 6) {
                        Circle().fill(core.subscribers > 0 ? Theme.green : Theme.amber).frame(width: 8, height: 8)
                            .shadow(color: (core.subscribers > 0 ? Theme.green : Theme.amber).opacity(0.8), radius: 3)
                        Text(core.linkText + (core.subscribers > 0 ? " · phone connected" : " · waiting for the phone"))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
                Picker("Mode", selection: $core.mode) {
                    ForEach(ScannerCore.Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
            }
            HStack(spacing: 16) {
                Label(core.log.map { "Session \($0.session)" } ?? "No session (stopped)", systemImage: "record.circle")
                    .foregroundStyle(core.log == nil ? Theme.textSecondary : Theme.danger)
                Text("rows \(core.log?.rows ?? 0) · seq \(core.log?.lastSeq ?? 0)").monospacedDigit().foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Prev page") { core.nextPage(-1) }
                Button("Next page") { core.nextPage(1) }
                Button("MARK") { core.mark() }.disabled(core.log == nil).tint(Theme.gold)
                Button("New session") { core.newSession() }.buttonStyle(.borderedProminent)
                if let url = core.lastCSV {
                    Button("Show CSV") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
            if core.mode == .simulate {
                Label("Simulated networks (made-up, locally administered MACs). The phone marks these runs as simulated and never uploads them to WiGLE.",
                      systemImage: "testtube.2")
                    .font(.callout).foregroundStyle(Theme.amber)
            }
            if let note = core.wifiNote, core.mode == .real {
                Label(note, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.amber)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.green.opacity(0.3), lineWidth: 1))
    }
}
