import SwiftUI

/// Weekly recap: a 1080x1350 card like the run card (same Night Radar look, no route, no places).
struct WeekCardView: View {
    static let size = CGSize(width: 1080, height: 1350)
    let week: WeekStats
    let goal: Int
    let streak: Int
    let unit: DistanceUnit
    let weekLabel: String

    var body: some View {
        ZStack {
            Theme.background
            VStack(alignment: .leading, spacing: 0) {
                Text("My week").font(.system(size: 60, weight: .heavy)).foregroundStyle(Theme.text).padding(.top, 80)
                Text(weekLabel).font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.textSecondary).padding(.top, 6)
                Text(RunFormat.count(week.networks)).font(.system(size: 260, weight: .heavy, design: .rounded))
                    .foregroundStyle(Theme.green).minimumScaleFactor(0.5).lineLimit(1).padding(.top, 70)
                Text(week.networks == 1 ? "network found" : "networks found")
                    .font(.system(size: 46, weight: .heavy)).foregroundStyle(Theme.text)
                Text("\(RunFormat.count(week.newToYou)) new to me").font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary).padding(.top, 4)
                if let p = week.progress(goal: goal) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Weekly goal").font(.system(size: 26, weight: .heavy)).foregroundStyle(Theme.gold)
                            Spacer()
                            Text("\(RunFormat.count(week.networks)) / \(RunFormat.count(goal))")
                                .font(.system(size: 26, weight: .heavy)).foregroundStyle(Theme.text)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.surface)
                                Capsule().fill(LinearGradient(colors: [Theme.cyan, Theme.green], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(24, g.size.width * p))
                            }
                        }.frame(height: 28)
                    }.padding(.top, 60)
                }
                HStack(spacing: 18) {
                    tile("\(week.runs)", week.runs == 1 ? "RUN" : "RUNS")
                    tile(RunFormat.distanceValue(week.distanceMeters, unit: unit), unit.label.uppercased())
                    tile(RunFormat.duration(week.movingSeconds), "TIME")
                    if streak > 0 { tile("🔥 \(streak)", "DAY STREAK") }
                }.padding(.top, 60)
                Spacer(minLength: 0)
                HStack {
                    Text("WarWalker").font(.system(size: 38, weight: .heavy)).foregroundStyle(Theme.green)
                    Spacer()
                    Text("Listens only. Never connects.").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }.padding(.bottom, 56)
            }
            .padding(.horizontal, 64)
        }
        .frame(width: Self.size.width, height: Self.size.height).clipped()
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 6) {
            Text(value).font(.system(size: 44, weight: .heavy, design: .rounded)).foregroundStyle(Theme.text)
                .minimumScaleFactor(0.6).lineLimit(1)
            Text(label).font(.system(size: 20, weight: .heavy)).tracking(1.2).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 22)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
    }
}

enum WeekCardRenderer {
    @MainActor
    static func image(week: WeekStats, goal: Int, streak: Int, unit: DistanceUnit, now: Date = Date(), calendar: Calendar = .current) -> UIImage? {
        var label = ""
        if let w = calendar.dateInterval(of: .weekOfYear, for: now) {
            let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMM d")
            label = "\(f.string(from: w.start)) – \(f.string(from: w.end.addingTimeInterval(-1)))"
        }
        let r = ImageRenderer(content: WeekCardView(week: week, goal: goal, streak: streak, unit: unit, weekLabel: label))
        r.scale = 1
        r.proposedSize = ProposedViewSize(WeekCardView.size)
        return r.uiImage
    }
}

/// Profile card: this week's progress toward a networks goal, goal picker, share recap.
struct WeeklyGoalCard: View {
    let runs: [RunRecord]
    let streak: Int
    @Environment(AppSettings.self) private var settings
    @State private var recap: Image?
    @State private var refused = false
    @Environment(\.modelContext) private var context

    private var week: WeekStats {
        WeekStats.compute(runs.map { WeekStats.Run(end: $0.endTime, networks: $0.apDiscovered, newToYou: $0.newToYou,
                                                    distance: $0.distanceMeters, seconds: $0.movingSeconds, points: $0.pointsEarned) })
    }

    var body: some View {
        @Bindable var settings = settings
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("This week").font(.headline).foregroundStyle(Theme.text)
                    Spacer()
                    Picker("Weekly goal", selection: $settings.weeklyGoal) {
                        ForEach(WeekStats.goalChoices, id: \.self) { g in
                            Text(g == 0 ? "No goal" : "\(RunFormat.count(g)) networks").tag(g)
                        }
                    }
                    .pickerStyle(.menu).tint(Theme.cyan)
                }
                if let p = week.progress(goal: settings.weeklyGoal) {
                    ProgressView(value: p).tint(Theme.green)
                    Text("\(RunFormat.count(week.networks)) of \(RunFormat.count(settings.weeklyGoal)) networks"
                         + (p >= 1 ? " · goal reached" : ""))
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                } else {
                    Text("\(RunFormat.count(week.networks)) networks this week. Pick a goal to track it.")
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                }
                Toggle("Weekly recap reminder", isOn: Binding(
                    get: { settings.recapReminder },
                    set: { on in
                        refused = false
                        guard on else { settings.recapReminder = false; return }
                        Task {
                            let allowed = await RecapReminder.authorize()
                            settings.recapReminder = allowed
                            refused = !allowed
                        }
                    }))
                    .font(.callout).tint(Theme.green)
                if refused {
                    Text("Notifications are off for WarWalker. Turn them on in the Settings app.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                if let recap {
                    ShareLink(item: recap, preview: SharePreview("My WarWalker week", image: recap)) {
                        Label("Share week recap", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: "\(week)-\(settings.weeklyGoal)-\(settings.recapReminder)") {
            await RecapReminder.refresh(context: context, settings: settings)
        }
        .task(id: "\(week)-\(settings.weeklyGoal)-\(streak)-\(settings.unit.rawValue)") {
            if let ui = WeekCardRenderer.image(week: week, goal: settings.weeklyGoal, streak: streak, unit: settings.unit) {
                recap = Image(uiImage: ui)
            }
        }
    }
}
