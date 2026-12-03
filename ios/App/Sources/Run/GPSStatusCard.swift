import SwiftUI
import CoreLocation

/// Both GPS sources side by side: the phone's (fix, ± m, position, speed and
/// heading when moving) and the scanner's (fix type, satellites, ± m), with a
/// "TAGGING ROWS" marker on the one locating networks right now.
struct GPSStatusCard: View {
    @Environment(LocationTracker.self) private var location
    @Environment(ScannerManager.self) private var scanner
    @Environment(RunEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 12) {
                LocationPermissionPrompt()
                HStack(alignment: .top, spacing: 12) {
                    phoneColumn(now: ctx.date)
                    Rectangle().fill(Theme.stroke).frame(width: 1)
                    scannerColumn
                }
                if engine.phase == .running {
                    let rows = engine.rowsByFix
                    Text(rows.scanner + rows.phone == 0 ? "Rows are located by the \(settings.gpsPreference == .phone ? "phone" : "more accurate") GPS (Settings > GPS)."
                         : "Rows so far: \(RunFormat.count(rows.scanner)) by scanner GPS, \(RunFormat.count(rows.phone)) by phone GPS.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    // MARK: Phone

    private var phoneFix: CLLocation? { location.latest }

    private func phoneColumn(now: Date) -> some View {
        let fix = phoneFix
        let age = fix.map { now.timeIntervalSince($0.timestamp) } ?? .infinity
        let fresh = age < 15 && (fix?.horizontalAccuracy ?? -1) >= 0
        let color: Color = !location.canTrack ? Theme.danger : (fresh ? Theme.green : Theme.amber)
        return VStack(alignment: .leading, spacing: 5) {
            header("PHONE", symbol: "iphone", color: color, tagging: engine.phase == .running && engine.lastFixSource == .phone)
            if !location.canTrack {
                Text("No permission").font(.subheadline.weight(.bold)).foregroundStyle(Theme.danger)
            } else if let f = fix, fresh {
                Text("Fix ±\(Int(f.horizontalAccuracy.rounded())) m").font(.subheadline.weight(.bold)).foregroundStyle(Theme.text)
                coordinate(f.coordinate.latitude, f.coordinate.longitude)
                if f.speed > 0.5 {
                    Text(speedText(f.speed) + (f.course >= 0 ? String(format: " · %03.0f° %@", f.course, RunFormat.cardinal(f.course)) : ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                } else if let h = location.heading {
                    Text(String(format: "Facing %03.0f° %@", h, RunFormat.cardinal(h)))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                }
            } else {
                Text(fix == nil ? "Waiting for fix" : "Last fix \(Int(min(age, 5999)))s ago")
                    .font(.subheadline.weight(.bold)).foregroundStyle(Theme.amber)
                if let f = fix { coordinate(f.coordinate.latitude, f.coordinate.longitude) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phoneSpoken(fresh: fresh))
    }

    private func phoneSpoken(fresh: Bool) -> String {
        guard location.canTrack else { return "Phone GPS: no location permission" }
        guard let f = phoneFix, fresh else { return "Phone GPS: waiting for a fix" }
        return "Phone GPS: fix, plus or minus \(Int(f.horizontalAccuracy)) metres, " + Coordinates.spoken(lat: f.coordinate.latitude, lon: f.coordinate.longitude)
            + (engine.lastFixSource == .phone && engine.phase == .running ? ", locating networks" : "")
    }

    // MARK: Scanner

    private var scannerGPS: GPSFix? {
        if DemoRun.isActive { return GPSFix(fix: 3, sats: 9, lat: phoneFix?.coordinate.latitude, lon: phoneFix?.coordinate.longitude, acc: 4.2) }
        return scanner.isReady ? scanner.lastStatus?.gps : nil
    }

    /// A linked scanner built without GPS (lite): the phone geotags everything.
    private var scannerHasNoGPS: Bool {
        !DemoRun.isActive && scanner.isReady && !ScannerProfile(hello: scanner.hello).hasGPS
    }

    private var scannerColumn: some View {
        if scannerHasNoGPS { return AnyView(liteScannerColumn) }
        return AnyView(fullScannerColumn)
    }

    private var liteScannerColumn: some View {
        let profile = ScannerProfile(hello: scanner.hello)
        return VStack(alignment: .leading, spacing: 5) {
            header("SCANNER", symbol: "antenna.radiowaves.left.and.right", color: Theme.textSecondary, tagging: false)
            Text("No GPS on this scanner").font(.subheadline.weight(.bold)).foregroundStyle(Theme.text)
            Text(profile.liteSummary ?? "Phone GPS").font(.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Geotag source: \(profile.geotagSourceLabel ?? "Phone")").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scanner has no GPS. \(profile.liteSummary ?? ""). Geotag source: phone")
    }

    private var fullScannerColumn: some View {
        let g = scannerGPS
        let has = g?.hasFix ?? false
        let color: Color = g == nil ? Theme.textSecondary : (has ? Theme.cyan : Theme.amber)
        return VStack(alignment: .leading, spacing: 5) {
            header("SCANNER", symbol: "antenna.radiowaves.left.and.right", color: color,
                   tagging: engine.phase == .running && engine.lastFixSource == .scanner)
            if let g {
                Text(has ? "\(g.fix >= 3 ? "3D" : "2D") fix\(g.acc.map { " ±\(Int($0.rounded())) m" } ?? "")" : "No fix")
                    .font(.subheadline.weight(.bold)).foregroundStyle(has ? Theme.text : Theme.amber)
                Text("\(g.sats) satellites\(g.hdop.map { String(format: " · HDOP %.1f", $0) } ?? "")")
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                if has, let la = g.lat, let lo = g.lon { coordinate(la, lo) }
            } else {
                Text(scanner.isPaired ? "Not linked" : "No scanner").font(.subheadline.weight(.bold)).foregroundStyle(Theme.textSecondary)
                Text("Rows use the phone's fix").font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(g.map { "Scanner GPS: " + ($0.hasFix ? "fix, \($0.sats) satellites" : "no fix, \($0.sats) satellites")
            + (engine.lastFixSource == .scanner && engine.phase == .running ? ", locating networks" : "") } ?? "Scanner GPS: scanner not linked")
    }

    // MARK: Pieces

    private func header(_ title: String, symbol: String, color: Color, tagging: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption.weight(.bold))
                Text(title).font(.caption2.weight(.heavy)).tracking(1.2)
                Circle().fill(color).frame(width: 7, height: 7)
            }
            .foregroundStyle(color)
            if tagging {
                Text("TAGGING ROWS")
                    .font(.system(size: 9, weight: .heavy)).tracking(0.8)
                    .foregroundStyle(Theme.bgTop)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.green, in: Capsule())
            }
        }
    }

    private func coordinate(_ lat: Double, _ lon: Double) -> some View {
        Group {
            if settings.coordinateFormat == .dmm {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Coordinates.dmm(lat, isLat: true))
                    Text(Coordinates.dmm(lon, isLat: false))
                }
            } else {
                Text(Coordinates.format(lat: lat, lon: lon, as: .decimal))
            }
        }
        .font(.caption.monospaced().weight(.semibold))
        .foregroundStyle(Theme.text)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func speedText(_ mps: Double) -> String {
        settings.unit == .km ? String(format: "%.1f km/h", mps * 3.6) : String(format: "%.1f mph", mps * 2.236936)
    }
}

/// Asks for Location when it is missing, and for Always so a locked-phone run
/// survives iOS closing the app, with a button to the app's Settings page.
struct LocationPermissionPrompt: View {
    @Environment(LocationTracker.self) private var location
    @Environment(\.openURL) private var openURL
    @AppStorage("askedAlwaysLocation") private var askedAlways = false

    var body: some View {
        switch location.authorization {
        case .notDetermined:
            banner("Allow Location", "WarWalker needs your location to draw your route and place networks the scanner can't locate.",
                   button: "Allow Location", tint: Theme.amber) { location.requestPermission() }
        case .denied, .restricted:
            banner("Location is off for WarWalker", "Runs can't record a route, and rows without the scanner's own GPS fix are dropped.",
                   button: "Open Settings", tint: Theme.danger) { openSettings() }
        case .authorizedWhenInUse:
            banner("Set Location to Always for locked-phone runs",
                   "While Using keeps recording while the app stays open in your pocket. Always lets iOS restart WarWalker and pick the run back up if it closes the app mid-run.",
                   button: askedAlways ? "Open Settings" : "Allow Always", tint: Theme.cyan) {
                if askedAlways { openSettings() } else { askedAlways = true; location.requestAlways() }
            }
        default:
            EmptyView()
        }
    }

    private func openSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
    }

    private func banner(_ title: String, _ text: String, button: String, tint: Color, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "location.slash.fill").font(.subheadline.weight(.bold)).foregroundStyle(tint)
            Text(text).font(.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(TintedButtonStyle(tint: tint))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.35)))
    }
}
