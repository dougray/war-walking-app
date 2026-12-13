import Foundation
import SwiftData
import UserNotifications

/// A local notification with the week's totals, at 6 pm on the week's last day.
/// Worked out and (re)scheduled whenever the totals can change; nothing runs in the
/// background and nothing leaves the phone.
enum RecapReminder {
    struct Plan: Equatable { var at: Date; var text: String }

    private static let id = "weekly-recap"

    /// Nil when there is nothing to say: no runs, or this week's time has passed.
    static func plan(week: WeekStats, goal: Int, now: Date = Date(), calendar: Calendar = .current,
                     locale: Locale = .current) -> Plan? {
        guard week.runs > 0, let interval = calendar.dateInterval(of: .weekOfYear, for: now),
              let lastDay = calendar.date(byAdding: .day, value: 6, to: interval.start),
              let at = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: lastDay),
              at > now else { return nil }
        func n(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
        let networks = week.networks == 1 ? "network" : "networks"
        let runs = "\(n(week.runs)) \(week.runs == 1 ? "run" : "runs")"
        let text: String
        if goal <= 0 {
            text = "\(n(week.networks)) \(networks) from \(runs) (\(n(week.newToYou)) new to you)."
        } else if week.networks >= goal {
            text = "Goal reached: \(n(week.networks)) \(networks) from \(runs)."
        } else {
            text = "\(n(week.networks)) of \(n(goal)) networks from \(runs)."
        }
        return Plan(at: at, text: text)
    }

    /// Asks to show notifications; false when the answer is no.
    static func authorize() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Brings the scheduled reminder in line with the switch, the goal and the saved runs.
    @MainActor
    static func refresh(context: ModelContext, settings: AppSettings = .shared) async {
        let center = UNUserNotificationCenter.current()
        var next: Plan?
        if settings.recapReminder {
            let records = (try? context.fetch(FetchDescriptor<RunRecord>())) ?? []
            let week = WeekStats.compute(records.filter { !$0.simulated }.map {
                WeekStats.Run(end: $0.endTime, networks: $0.apDiscovered, newToYou: $0.newToYou,
                              distance: $0.distanceMeters, seconds: $0.movingSeconds, points: $0.pointsEarned)
            })
            next = plan(week: week, goal: settings.weeklyGoal)
        }
        guard let next else { center.removePendingNotificationRequests(withIdentifiers: [id]); return }
        let content = UNMutableNotificationContent()
        content.title = "Your week on WarWalker"
        content.body = next.text
        content.sound = .default
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: next.at)
        // The same identifier replaces the pending one.
        try? await center.add(UNNotificationRequest(identifier: id, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }
}

/// Puts the reminder right as soon as a run is saved.
struct RecapReminderHook: RunFinishHook {
    let name = "Weekly recap"
    func runDidFinish(_ run: RunRecord, track: [TrackPoint], context: ModelContext) async -> String? {
        await RecapReminder.refresh(context: context)
        return nil
    }
}
