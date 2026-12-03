import SwiftUI
import WatchKit
import HealthKit

/// WarWalker on the wrist: start/stop the run (or follow one started on the
/// iPhone), an HKWorkoutSession for heart rate, and three pages on the Digital
/// Crown: Run, Scan, Route. The phone does the scanning and GPS; the watch shows
/// its `RunSnapshot` and sends heart rate back.
@main
struct WarWalkerWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(WatchModel.shared)
                .tint(Theme.green)
                .preferredColorScheme(.dark)
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    /// The iPhone started a run and asked HealthKit to launch us (`startWatchApp`).
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in WatchModel.shared.followPhoneRun(configuration: workoutConfiguration) }
    }
}

struct WatchRootView: View {
    enum Page: Hashable { case run, scan, route }

    @Environment(WatchModel.self) private var model
    @State private var page: Page = Self.initialPage

    static var initialPage: Page {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-WWPage"), i + 1 < args.count else { return .run }
        switch args[i + 1] {
        case "scan": return .scan
        case "route": return .route
        default: return .run
        }
    }

    var body: some View {
        if model.isRunning {
            NavigationStack {
                TabView(selection: $page) {
                    RunPage().tag(Page.run)
                    ScanPage().tag(Page.scan)
                    RoutePage().tag(Page.route)
                }
                .tabViewStyle(.verticalPage)
            }
        } else {
            StartView()
        }
    }
}
