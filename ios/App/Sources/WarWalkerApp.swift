import SwiftUI
import SwiftData

@main
struct WarWalkerApp: App {
    let container: ModelContainer
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let demo = ProcessInfo.processInfo.arguments.contains("-WWDemoData")
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        do {
            container = try WarWalkerSchema.makeContainer(inMemory: demo || isTesting)
        } catch {
            fatalError("Could not open the on-device database: \(error)")
        }
        // Later passes register their integrations here, e.g.
        //   Integrations.watch = PhoneWatchLink()
        //   Integrations.coverage = StreetCoverage(container: container)
        //   Integrations.finishHooks = [HealthWorkoutHook(), StravaUploadHook()]
        Integrations.watch = PhoneWatchLink.shared
        Integrations.finishHooks += [HealthWorkoutHook(), StravaUploadHook(container: container), RecapReminderHook()]
        Integrations.coverage = StreetCoverage(container: container)
        let engine = RunEngine.shared
        engine.container = container
        engine.attachWatch()
        if demo { DemoData.seed(into: container.mainContext) }
        // iOS closed the app mid-run (or relaunched it in the background): pick the run back up.
        if !demo && !isTesting { engine.resumeIfNeeded() }
        ThemeAppearance.apply()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modelContainer(container)
                .environment(RunEngine.shared)
                .environment(ScannerManager.shared)
                .environment(AppSettings.shared)
                .environment(LocationTracker.shared)
                .preferredColorScheme(.dark)
                .tint(Theme.green)
                .task {
                    if DemoRun.isActive { DemoRun.start(engine: RunEngine.shared, container: container) }
                    // Screen recordings: `-WWDemoScanner` connects the built-in demo scanner at launch.
                    // Add `-WWStartRun` to start a run a moment later (hands-free recordings).
                    if ProcessInfo.processInfo.arguments.contains("-WWDemoScanner") {
                        ScannerManager.shared.startDemo()
                        if ProcessInfo.processInfo.arguments.contains("-WWStartRun") {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            RunEngine.shared.start()
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    // The phone was unlocked: read the steps of runs saved while Health was locked.
                    Task { @MainActor in await StepVerifier.shared.recheckPending(context: container.mainContext) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                RunEngine.shared.appBecameActive()
                Task { @MainActor in
                    await StepVerifier.shared.recheckPending(context: container.mainContext)
                    // A new week, or one with runs saved since: put the recap reminder right.
                    await RecapReminder.refresh(context: container.mainContext)
                    await RunUploader().retryPending(context: container.mainContext)
                    if !DemoMode.isOn { await UploadCenter.shared.followUp(context: container.mainContext) }
                }
            }
        }
    }
}

struct RootView: View {
    enum Tab: Hashable { case run, routes, history, profile, settings }

    @State private var nav = AppNavigation.shared
    @Environment(AppSettings.self) private var settings
    @State private var showIntro = false

    /// Not for screenshots, demo recordings or tests: those launch with their own flags.
    static var skipsIntro: Bool {
        let a = ProcessInfo.processInfo.arguments
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || a.contains("-WWDemoData") || a.contains("-WWDemoScanner") || a.contains("-WWTab")
    }

    static var initialTab: Tab {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-WWTab"), i + 1 < args.count else { return .run }
        switch args[i + 1] {
        case "routes": return .routes
        case "history": return .history
        case "profile": return .profile
        case "settings": return .settings
        default: return .run
        }
    }

    var body: some View {
        TabView(selection: $nav.tab) {
            RunView()
                .tabItem { Label("Run", systemImage: "figure.run") }
                .tag(Tab.run)
            RoutesView()
                .tabItem { Label("Routes", systemImage: "map") }
                .tag(Tab.routes)
            HistoryView()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)
            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .onAppear { if !settings.onboardingSeen && !Self.skipsIntro { showIntro = true } }
        .fullScreenCover(isPresented: $showIntro) { OnboardingView() }
    }
}
