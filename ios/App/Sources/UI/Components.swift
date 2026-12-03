import SwiftUI
import UIKit

// Reusable "Night Radar" pieces. Colours come from Theme (Shared/Theme.swift).

// MARK: - Screen + list styling

extension View {
    /// The navy gradient behind a whole screen (List / Form / ScrollView).
    func wwScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
    }

    /// Dark card background for grouped List / Form rows. Apply to a Section.
    func wwRows() -> some View {
        self.listRowBackground(Theme.surface)
            .listRowSeparatorTint(Theme.stroke)
    }
}

enum ThemeAppearance {
    /// UIKit chrome that SwiftUI can't reach: rounded nav titles in Theme text colours.
    @MainActor static func apply() {
        func rounded(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.preferredFont(forTextStyle: style)
            let f = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
            let d = f.fontDescriptor.withDesign(.rounded) ?? f.fontDescriptor
            return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: d, size: base.pointSize))
        }
        let nav = UINavigationBar.appearance()
        nav.largeTitleTextAttributes = [.font: rounded(.largeTitle, .heavy), .foregroundColor: UIColor(Theme.text)]
        nav.titleTextAttributes = [.font: rounded(.headline, .bold), .foregroundColor: UIColor(Theme.text)]
        UISegmentedControl.appearance().selectedSegmentTintColor = UIColor(Theme.green.opacity(0.85))
        UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor: UIColor(Theme.bgTop)], for: .selected)
    }
}

// MARK: - Card

/// The standard surface: #111A2E, 1 pt stroke, 18 pt corners; `glow` adds the hero accent glow.
struct Card<Content: View>: View {
    var glow: Color? = nil
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(Theme.surface)
                    .overlay {
                        if let glow {
                            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                                .fill(RadialGradient(colors: [glow.opacity(0.14), .clear], center: .top,
                                                     startRadius: 0, endRadius: 320))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                            .strokeBorder(glow.map { $0.opacity(0.35) } ?? Theme.stroke, lineWidth: 1)
                    }
                    .shadow(color: (glow ?? .clear).opacity(0.25), radius: 18)
            }
    }
}

/// Uppercase tracked section header above a card.
struct CardHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            SectionLabel(title)
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(Theme.textSecondary) }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Buttons

/// Big pill button with a gradient fill and soft glow: green→cyan, or red→orange for stop.
struct GradientButtonStyle: ButtonStyle {
    enum Kind { case primary, danger }
    var kind: Kind = .primary
    var minHeight: CGFloat = 58
    var font: Font = .title3.weight(.heavy)

    func makeBody(configuration: Configuration) -> some View {
        let glow = kind == .primary ? Theme.green : Theme.danger
        configuration.label
            .font(font)
            .fontDesign(.rounded)
            .foregroundStyle(kind == .primary ? Theme.bgTop : .white)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(kind == .primary ? Theme.primaryGradient : Theme.dangerGradient,
                        in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .shadow(color: glow.opacity(configuration.isPressed ? 0.2 : 0.45), radius: configuration.isPressed ? 6 : 16, y: 4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// Smaller tinted capsule button for secondary actions inside cards.
struct TintedButtonStyle: ButtonStyle {
    var tint: Color = Theme.green

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(tint.opacity(configuration.isPressed ? 0.28 : 0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Numbers

/// A big number with a small caption, used across Run / History / Profile.
struct StatTile: View {
    let value: String
    let label: String
    var emphasis = false
    var color: Color = Theme.text

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(emphasis ? Theme.number(.title) : Theme.number(.title3, weight: .bold))
                .foregroundStyle(color)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Bands

/// Count for one band: band-coloured capsule with a dot, count and label.
struct BandChip: View {
    let band: RadioBand
    let count: Int

    var body: some View {
        VStack(spacing: 4) {
            Text(RunFormat.count(count))
                .font(Theme.number(.headline))
                .foregroundStyle(Theme.text)
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.6)
            HStack(spacing: 4) {
                Circle().fill(band.tint).frame(width: 6, height: 6)
                Text(band.label).font(.caption2.weight(.bold)).foregroundStyle(band.tint)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(band.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(band.tint.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(band.label): \(RunFormat.count(count))")
    }
}

/// Ring gauge for one band: arc fill = share of all networks this run.
struct BandGauge: View {
    let band: RadioBand
    let count: Int
    let total: Int

    var body: some View {
        let share = total > 0 ? Double(count) / Double(total) : 0
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(band.tint.opacity(0.15), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: max(share, count > 0 ? 0.02 : 0))
                    .stroke(band.tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: band.tint.opacity(0.6), radius: 4)
                    .animation(.easeOut(duration: 0.5), value: share)
                Text(RunFormat.count(count))
                    .font(Theme.number(.subheadline))
                    .foregroundStyle(Theme.text)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.horizontal, 8)
            }
            .frame(width: 64, height: 64)
            Text(band.label).font(.caption2.weight(.bold)).foregroundStyle(band.tint)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(band.label): \(RunFormat.count(count)) networks")
    }
}

/// Small band label chip ("2.4", "5", "6", "BLE") in the band colour.
struct BandTag: View {
    let band: RadioBand

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: band.symbol).font(.system(size: 9, weight: .bold))
            Text(band.shortLabel).font(.caption2.weight(.heavy)).monospacedDigit()
        }
        .foregroundStyle(band.tint)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(band.tint.opacity(0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(band.tint.opacity(0.4), lineWidth: 0.5))
    }
}

/// A band-coloured chip with a number: used on history cards.
struct BandStat: View {
    let band: RadioBand
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(band.tint).frame(width: 6, height: 6)
            Text(RunFormat.count(count)).font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(band.tint.opacity(0.13), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(band.label) \(count)")
    }
}

/// Gold "NEW" badge.
struct NewBadge: View {
    var body: some View {
        Text("NEW")
            .font(.system(size: 10, weight: .black, design: .rounded))
            .tracking(0.6)
            .foregroundStyle(Theme.bgTop)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.gold, in: Capsule())
            .shadow(color: Theme.gold.opacity(0.5), radius: 4)
    }
}

/// Four signal bars from an RSSI in dBm.
struct SignalBars: View {
    let rssi: Int
    var tint: Color = Theme.green

    private var level: Int {
        switch rssi {
        case (-55)...: return 4
        case (-67)...: return 3
        case (-78)...: return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= level ? tint : Theme.stroke)
                    .frame(width: 3, height: CGFloat(3 + i * 3))
            }
        }
        .frame(height: 15, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

// MARK: - Status dot

/// Pulsing dot: green linked, amber searching, red lost. Still under Reduce Motion.
struct PulsingDot: View {
    let color: Color
    var pulsing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        ZStack {
            if pulsing && !reduceMotion {
                Circle()
                    .stroke(color.opacity(animate ? 0 : 0.7), lineWidth: 2)
                    .scaleEffect(animate ? 2.4 : 1)
            }
            Circle().fill(color).shadow(color: color.opacity(0.8), radius: 4)
        }
        .frame(width: 10, height: 10)
        .onAppear {
            guard pulsing && !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { animate = true }
        }
        .accessibilityHidden(true)
    }
}

/// Icon in a coloured rounded square, like iOS Settings.
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(
                LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Section header with a tinted icon square (Settings).
struct IconHeader: View {
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            SettingsIcon(symbol: symbol, color: color)
            SectionLabel(title)
        }
        .textCase(nil)
        .padding(.bottom, 2)
    }
}

// MARK: - Route sketch

/// Route sketch drawn from "lat,lon" pairs (no map tiles): glowing green line on dark.
struct RouteSketch: View {
    let points: [(lat: Double, lon: Double)]
    var lineWidth: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            if points.count >= 2 {
                let path = Self.path(points, in: geo.size.insetBy(8)).offsetBy(dx: 8, dy: 8)
                ZStack {
                    path.stroke(Theme.green.opacity(0.35), style: StrokeStyle(lineWidth: lineWidth * 3, lineCap: .round, lineJoin: .round))
                        .blur(radius: lineWidth * 1.5)
                    path.stroke(Theme.primaryGradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    if let first = points.first, let last = points.last {
                        let pts = Self.project([first, last], in: geo.size.insetBy(8), bounds: Self.bounds(points))
                        Circle().fill(Theme.green).frame(width: lineWidth * 3, height: lineWidth * 3)
                            .overlay(Circle().stroke(Theme.bgTop, lineWidth: 1.5))
                            .position(x: pts[0].x + 8, y: pts[0].y + 8)
                        Circle().fill(Theme.danger).frame(width: lineWidth * 3, height: lineWidth * 3)
                            .overlay(Circle().stroke(Theme.bgTop, lineWidth: 1.5))
                            .position(x: pts[1].x + 8, y: pts[1].y + 8)
                    }
                }
            } else {
                Text("No route recorded")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityLabel("Route sketch")
    }

    typealias Bounds = (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)

    static func bounds(_ pts: [(lat: Double, lon: Double)]) -> Bounds {
        (pts.map(\.lat).min() ?? 0, pts.map(\.lat).max() ?? 0, pts.map(\.lon).min() ?? 0, pts.map(\.lon).max() ?? 0)
    }

    /// Equirectangular projection scaled to fit, north up, aspect kept.
    static func project(_ pts: [(lat: Double, lon: Double)], in size: CGSize, bounds b: Bounds) -> [CGPoint] {
        let midLat = (b.minLat + b.maxLat) / 2 * .pi / 180
        let w = max((b.maxLon - b.minLon) * cos(midLat), 1e-9)
        let h = max(b.maxLat - b.minLat, 1e-9)
        let scale = min(size.width / w, size.height / h)
        let ox = (size.width - w * scale) / 2, oy = (size.height - h * scale) / 2
        return pts.map {
            CGPoint(x: ox + ($0.lon - b.minLon) * cos(midLat) * scale, y: oy + (b.maxLat - $0.lat) * scale)
        }
    }

    static func path(_ pts: [(lat: Double, lon: Double)], in size: CGSize) -> Path {
        let p = project(pts, in: size, bounds: bounds(pts))
        var path = Path()
        path.addLines(p)
        return path
    }
}

/// Dark grid tile behind a route sketch.
struct SketchBackground: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.bgTop)
            .overlay {
                Canvas { ctx, size in
                    var p = Path()
                    let step: CGFloat = 14
                    var x: CGFloat = step
                    while x < size.width { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: size.height)); x += step }
                    var y: CGFloat = step
                    while y < size.height { p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: size.width, y: y)); y += step }
                    ctx.stroke(p, with: .color(Theme.stroke.opacity(0.6)), lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

extension CGSize {
    func insetBy(_ d: CGFloat) -> CGSize { CGSize(width: max(0, width - 2 * d), height: max(0, height - 2 * d)) }
}
