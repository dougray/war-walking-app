import SwiftUI

/// First-launch intro: three skippable pages. Reopen from Settings > About > Show intro.
/// Says plainly what the app does (listens only), where data lives (on the phone),
/// and how to get a first run without a Raspberry Pi (the demo scanner).
struct OnboardingView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScannerManager.self) private var scanner
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    struct Page { let symbol: String; let color: Color; let title: String; let body: String }

    static let pages: [Page] = [
        Page(symbol: "dot.radiowaves.left.and.right", color: Theme.green, title: "Listens only. Never connects.",
             body: "WarWalker maps the Wi-Fi and Bluetooth around you as you walk or run. It only listens. It never joins a network, never tries a password and never touches anyone's device."),
        Page(symbol: "lock.iphone", color: Theme.cyan, title: "Your data stays on your phone.",
             body: "No account, no sign-up, no tracking. Runs, maps and points are stored on this phone. Uploading to WiGLE is optional and uses your own key."),
        Page(symbol: "antenna.radiowaves.left.and.right", color: Theme.gold, title: "Pick a scanner.",
             body: "iPhones can't scan Wi-Fi themselves, so WarWalker pairs with a small Raspberry Pi scanner. No Pi yet? Try the demo scanner: it walks a made-up route with made-up networks so you can see a full run, ending in a share card."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Skip") { finish() }.foregroundStyle(Theme.textSecondary).padding()
            }
            TabView(selection: $page) {
                ForEach(Array(Self.pages.enumerated()), id: \.offset) { i, p in
                    VStack(spacing: 22) {
                        Image(systemName: p.symbol).font(.system(size: 76, weight: .semibold)).foregroundStyle(p.color)
                            .padding(.top, 40)
                        Text(p.title).font(.title.weight(.heavy)).multilineTextAlignment(.center).foregroundStyle(Theme.text)
                            .minimumScaleFactor(0.8).padding(.horizontal, 28)
                        Text(p.body).font(.body).multilineTextAlignment(.center).foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 28)
                        Spacer()
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            VStack(spacing: 12) {
                if page == Self.pages.count - 1 {
                    Button { scanner.startDemo(); finish() } label: {
                        Text("Try the demo scanner").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.green).foregroundStyle(Theme.bgTop)
                    Button("I'll set up a scanner later") { finish() }.foregroundStyle(Theme.textSecondary)
                } else {
                    Button { withAnimation { page += 1 } } label: {
                        Text("Next").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.green).foregroundStyle(Theme.bgTop)
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 28)
        }
        .background(Theme.background.ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    private func finish() {
        settings.onboardingSeen = true
        dismiss()
    }
}
