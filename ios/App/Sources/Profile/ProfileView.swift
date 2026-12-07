import SwiftUI
import SwiftData
import Charts

struct ProfileView: View {
    @Query(sort: \RunRecord.endTime, order: .reverse) private var allRuns: [RunRecord]
    /// Simulated runs (demo scanner, Mac stand-in) never count in streaks, points or totals.
    private var runs: [RunRecord] { allRuns.filter { !$0.simulated } }
    @Environment(AppSettings.self) private var settings

    enum WigleState {
        case notSignedIn, loading, loaded(WigleUserStats), failed(String)
    }
    @State private var wigle: WigleState = .loading
    /// `-WWOpenTraining` opens Training on launch (screenshots).
    @State private var openTraining = ProcessInfo.processInfo.arguments.contains("-WWOpenTraining")

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    streakAndPoints
                    WeeklyGoalCard(runs: runs, streak: streak)
                    CardHeader(title: "Last 7 days (points)")
                    Card { sevenDayChart }
                    CardHeader(title: "All time")
                    Card { totals }
                    NavigationLink { TrainingView() } label: { trainingLink }
                        .buttonStyle(.plain)
                    CardHeader(title: "WiGLE standing").id("wigle")
                    Card { wigleCard }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .task {
                if let id = DemoScroll.target {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            }
            .wwScreen()
            .navigationTitle("Profile")
            .navigationDestination(isPresented: $openTraining) { TrainingView() }
            .refreshable { await loadWigle() }
            .task { await loadWigle() }
        }
    }

    private var streak: Int { Scoring.currentStreak(endTimes: runs.map(\.endTime)) }

    /// Hero: streak with a flame and total points, on the accent gradient.
    private var streakAndPoints: some View {
        let points = Int(runs.reduce(Int64(0)) { $0 + $1.pointsEarned })
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.title2)
                        .foregroundStyle(LinearGradient(colors: [Theme.gold, Theme.dangerEnd, Theme.danger],
                                                        startPoint: .top, endPoint: .bottom))
                        .shadow(color: Theme.dangerEnd.opacity(0.7), radius: 8)
                    Text("\(streak)")
                        .font(Theme.number(.largeTitle))
                        .foregroundStyle(Theme.text)
                        .contentTransition(.numericText())
                }
                Text("DAY STREAK").font(.caption.weight(.heavy)).tracking(1.4).foregroundStyle(Theme.gold)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 56)
            VStack(alignment: .trailing, spacing: 4) {
                Text(RunFormat.count(points))
                    .font(Theme.number(.title))
                    .foregroundStyle(Theme.primaryGradient)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text("POINTS").font(.caption.weight(.heavy)).tracking(1.4).foregroundStyle(Theme.green)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.dangerEnd.opacity(0.22), Theme.green.opacity(0.12)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [Theme.gold.opacity(0.6), Theme.green.opacity(0.5)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .shadow(color: Theme.dangerEnd.opacity(0.2), radius: 18)
        }
        .padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(streak) day streak, \(RunFormat.count(points)) points")
    }

    private var sevenDayChart: some View {
        let days = Scoring.lastSevenDays(runs.map { (end: $0.endTime, points: $0.pointsEarned) })
        return VStack(alignment: .leading, spacing: 8) {
            Chart(days, id: \.day) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Points", d.points))
                    .foregroundStyle(LinearGradient(colors: [Theme.cyan, Theme.green], startPoint: .bottom, endPoint: .top))
                    .cornerRadius(5)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated)).foregroundStyle(Theme.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(v, format: .number.notation(.compactName)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
            .frame(height: 150)
            Text("Points per day, worked out on this phone: verified steps x networks found. WiGLE has no idea about steps.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityLabel("Points per day, last 7 days: " + days.map {
            "\($0.day.formatted(.dateTime.weekday(.abbreviated))) \($0.points)"
        }.joined(separator: ", "))
    }

    private var totals: some View {
        let dist = runs.reduce(0) { $0 + $1.distanceMeters }
        let nets = runs.reduce(0) { $0 + $1.apDiscovered }
        let fresh = runs.reduce(0) { $0 + $1.newToYou }
        let time = runs.reduce(0) { $0 + $1.movingSeconds }
        return VStack(spacing: 16) {
            HStack {
                StatTile(value: "\(runs.count)", label: "Runs")
                StatTile(value: RunFormat.distance(dist, unit: settings.unit, decimals: 1), label: "Distance")
                StatTile(value: RunFormat.duration(time), label: "Moving time")
            }
            Rectangle().fill(Theme.stroke).frame(height: 1)
            HStack {
                StatTile(value: RunFormat.count(nets), label: "Networks logged", color: Theme.green)
                StatTile(value: RunFormat.count(fresh), label: "New to you", color: Theme.gold)
            }
        }
    }

    private var trainingLink: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: "chart.xyaxis.line", color: Color(hex: 0x2F8CFF))
            VStack(alignment: .leading, spacing: 2) {
                Text("Training").font(.headline).foregroundStyle(Theme.text)
                Text("Splits, fitness, best efforts").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Training: splits, fitness, best efforts")
    }

    @ViewBuilder private var wigleCard: some View {
        switch wigle {
        case .notSignedIn:
            VStack(alignment: .leading, spacing: 10) {
                Label("Connect your WiGLE account", systemImage: "key.fill").font(.headline).foregroundStyle(Theme.amber)
                Text("Add your WiGLE API Name and Token to upload runs and see your rank, totals and this month's count here. Free at wigle.net; the key stays in this phone's Keychain.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                Button("Add WiGLE key in Settings") { AppNavigation.shared.tab = .settings }
                    .buttonStyle(TintedButtonStyle(tint: Theme.amber))
            }
        case .loading:
            HStack { ProgressView().tint(Theme.green); Text("Loading WiGLE stats...").foregroundStyle(Theme.textSecondary) }
        case .failed(let m):
            VStack(alignment: .leading, spacing: 8) {
                Text(m).foregroundStyle(Theme.danger)
                Button("Try again") { Task { await loadWigle() } }.buttonStyle(TintedButtonStyle(tint: Theme.danger))
            }
        case .loaded(let stats):
            if let s = stats.statistics {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Signed in as \(s.userName ?? stats.user ?? WigleCredentials.username ?? "you")", systemImage: "checkmark.seal.fill")
                            .font(.headline).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                    }
                    HStack {
                        StatTile(value: "#\(RunFormat.count(s.rank ?? stats.rank ?? 0))", label: "Global rank", emphasis: true, color: Theme.cyan)
                        StatTile(value: "#\(RunFormat.count(s.monthRank ?? stats.monthRank ?? 0))", label: "Month rank", emphasis: true, color: Theme.green)
                    }
                    Rectangle().fill(Theme.stroke).frame(height: 1)
                    HStack {
                        StatTile(value: RunFormat.count(s.discoveredWiFiGPS ?? s.discoveredWiFi ?? 0), label: "Wi-Fi found", color: Theme.band24)
                        StatTile(value: RunFormat.count(s.discoveredBtGPS ?? s.discoveredBt ?? 0), label: "BT found", color: Theme.bandBLE)
                        StatTile(value: RunFormat.count(s.discoveredCellGPS ?? s.discoveredCell ?? 0), label: "Cell found", color: Theme.band6)
                    }
                    monthCompare(month: s.eventMonthCount ?? 0, prev: s.eventPrevMonthCount ?? 0)
                    let fromRuns = runs.compactMap(\.newToWigle).reduce(0, +)
                    if fromRuns > 0 {
                        Label("\(RunFormat.count(fromRuns)) new to WiGLE from your WarWalker runs", systemImage: "sparkles")
                            .font(.callout.weight(.semibold)).foregroundStyle(Theme.gold)
                    }
                    Link(destination: URL(string: "https://wigle.net/stats")!) {
                        Label("Leaderboards on wigle.net/stats", systemImage: "arrow.up.right.square")
                            .font(.callout.weight(.semibold)).foregroundStyle(Theme.cyan)
                    }
                }
            } else {
                Text("WiGLE didn't return any statistics for this account yet.").foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func monthCompare(month: Int, prev: Int) -> some View {
        let top = max(month, prev, 1)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach([("This month", month, Theme.green), ("Last month", prev, Theme.textSecondary)], id: \.0) { label, value, color in
                HStack(spacing: 8) {
                    Text(label).font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 78, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(color.opacity(0.85)).frame(width: max(4, g.size.width * Double(value) / Double(top)))
                    }
                    .frame(height: 8)
                    Text(RunFormat.count(value)).font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(Theme.text)
                        .frame(minWidth: 52, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Networks this month \(month), last month \(prev)")
    }

    private func loadWigle() async {
        if DemoMode.isOn {
            // Screenshots only: a made-up account.
            wigle = .loaded(WigleUserStats(success: true, rank: 4_812, monthRank: 377, user: "demo-walker",
                statistics: .init(rank: 4_812, monthRank: 377, userName: "demo-walker", discoveredWiFiGPS: 48_210,
                                  discoveredWiFi: 49_002, discoveredCellGPS: 312, discoveredCell: 318, discoveredBtGPS: 21_544,
                                  discoveredBt: 22_010, eventMonthCount: 3_904, eventPrevMonthCount: 2_611)))
            return
        }
        guard let name = WigleCredentials.apiName, let token = WigleCredentials.apiToken,
              !name.isEmpty, !token.isEmpty else { wigle = .notSignedIn; return }
        wigle = .loading
        switch await WigleClient().userStats(name: name, token: token) {
        case .success(let s): wigle = .loaded(s)
        case .failure(let e): wigle = .failed("Couldn't load your WiGLE stats. " + e.friendlyMessage)
        }
    }
}
