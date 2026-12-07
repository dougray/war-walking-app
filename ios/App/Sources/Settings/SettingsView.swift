import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScannerManager.self) private var scanner
    @Environment(RunEngine.self) private var engine
    @AppStorage("worksWith.pocketnomad.dismissed") private var pocketNomadDismissed = false
    @State private var showIntro = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
                Section {
                    ScannerStatusRow()
                    NavigationLink("Pair a scanner") { ScannerPairingView() }
                    if scanner.isPaired {
                        Button("Forget this scanner", role: .destructive) { scanner.forget() }
                    }
                    DemoScannerButton()
                } header: {
                    IconHeader(title: "Scanner", symbol: "antenna.radiowaves.left.and.right", color: Color(hex: 0x14B87A))
                } footer: {
                    Text("Your WarWalker scanner does the radio work (Wi-Fi 2.4/5/6 GHz and Bluetooth). Pair it once; the phone reconnects on its own, even while locked. No scanner? The demo scanner walks a made-up route with made-up networks so you can see how a run works; its runs are marked Simulated and never uploaded or counted.")
                }

                .wwRows()

                WigleCredentialsSection().wwRows().id("wigle")

                Section {
                    Toggle("Upload to WiGLE after each run", isOn: $settings.autoUpload)
                    Toggle("Only upload on Wi-Fi", isOn: $settings.wifiOnlyUpload)
                    NavigationLink("Upload queue") { UploadsView() }
                } header: {
                    IconHeader(title: "Uploads", symbol: "icloud.and.arrow.up.fill", color: Color(hex: 0x2F8CFF))
                } footer: {
                    Text("Runs that can't upload (no signal, no keys, on cellular with Wi-Fi only on) keep their scan file and retry when the app opens. Upload now in History > Uploads works on cellular too. Runs from the Mac stand-in's Simulate walk are never uploaded.")
                }

                .wwRows()

                GPSSettingsSection().wwRows().id("gps")

                OfflineMapsSection().wwRows()

                Section {
                    Picker("Distance", selection: $settings.unit) {
                        Text("Kilometres").tag(DistanceUnit.km)
                        Text("Miles").tag(DistanceUnit.mi)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    IconHeader(title: "Units", symbol: "ruler.fill", color: Color(hex: 0x8E6CFF))
                }
                .wwRows()

                Section {
                    Toggle("Hide start and end of route", isOn: $settings.shareHidesEnds)
                } header: {
                    IconHeader(title: "Share cards", symbol: "square.and.arrow.up", color: Theme.cyan)
                } footer: {
                    Text("Cuts the first and last 150 m off the route on shared run cards, so they don't show where you live.")
                }
                .wwRows()

                EinkSettingsSection().wwRows()

                Section {
                    Button("Allow Apple Health (steps and workouts)") {
                        Task { await HealthWorkoutHook.requestAuthorization() }
                    }
                    HealthWorkoutSettingsRows()
                } header: {
                    IconHeader(title: "Apple Health", symbol: "heart.fill", color: Color(hex: 0xFF375F))
                } footer: {
                    Text("Points need steps that Apple Health recorded during the run (steps you typed in by hand don't count), the same anti-cheat rule as WarWalker for Android. Saved workouts include the route; when your watch recorded the run, its workout is used instead. Strava can import these workouts from Apple Health with no API key.")
                }

                .wwRows()

                StravaSettingsSection().wwRows()

                // A quiet pointer at the sister app. Plain text and a link: no tracking, no count of who saw it.
                // Shown only to people who already have a scanner paired.
                if scanner.isPaired && !pocketNomadDismissed {
                    Section {
                        Text("Pocket Nomad is a free, open-source offline map, mesh radio and survival app. WarWalker's target tracking and coverage map come from it.")
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                        Link("Pocket Nomad", destination: URL(string: "https://pocketnomad.us")!)
                        Button("Not interested", role: .cancel) { pocketNomadDismissed = true }
                    } header: {
                        IconHeader(title: "Works with", symbol: "link", color: Color(hex: 0x5A6B8C))
                    }
                    .wwRows()
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
                    Button("Show intro again", systemImage: "questionmark.circle") { showIntro = true }
                    LabeledContent("Scanner protocol", value: "v\(ScannerProtocol.version)")
                    Text("Passive scanning only. Your runs stay on this phone; scan files go only to WiGLE, with your own key.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                } header: {
                    IconHeader(title: "About", symbol: "info", color: Color(hex: 0x5A6B8C))
                }
                .wwRows()
            }
            .wwScreen()
            .navigationTitle("Settings")
            .task {
                if let id = DemoScroll.target {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            }
            .onChange(of: settings.eink) { _, _ in engine.pushSettings() }
            .onChange(of: settings.unit) { _, _ in engine.pushSettings() }
            .fullScreenCover(isPresented: $showIntro) { OnboardingView() }
        }
    }
}

struct ScannerPairingView: View {
    @Environment(ScannerManager.self) private var scanner
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                if scanner.discovered.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Looking for scanners nearby...")
                    }
                }
                ForEach(scanner.discovered) { d in
                    Button {
                        scanner.pair(d.id)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(Theme.green)
                            Text(d.name).foregroundStyle(Theme.text)
                            Spacer()
                            Text("\(d.rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Turn the scanner on and keep it close. No Pi yet? Go back and tap Try a demo scanner, or run the WarWalker Scanner (Mac) app; it shows up here the same way.")
            }
            .wwRows()
        }
        .wwScreen()
        .navigationTitle("Pair a scanner")
        .onAppear { scanner.startSearching() }
        .onDisappear { scanner.stopSearching() }
    }
}

struct WigleCredentialsSection: View {
    @State private var apiName = WigleCredentials.apiName ?? ""
    @State private var apiToken = WigleCredentials.apiToken ?? ""
    @State private var username = WigleCredentials.username
    @State private var verifying = false
    @State private var message: String?
    @State private var isError = false
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?

    var body: some View {
        Section {
            if let u = username {
                Label("Signed in as \(u)", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.green)
            }
            TextField("API Name", text: $apiName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.username)
            SecureField("API Token", text: $apiToken)
                .textContentType(.password)
            Button {
                Task { await verifyAndSave() }
            } label: {
                if verifying { HStack { ProgressView(); Text("Checking with WiGLE...") } }
                else { Text("Verify & Save") }
            }
            .disabled(verifying || apiName.isEmpty || apiToken.isEmpty)
            if username != nil || WigleCredentials.hasCredentials {
                Button {
                    Task { await testConnection() }
                } label: {
                    if testing { HStack { ProgressView(); Text("Testing...") } }
                    else { Label("Test connection", systemImage: "bolt.horizontal.circle") }
                }
                .disabled(testing)
                if let t = testResult {
                    Label(t.text, systemImage: t.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.callout).foregroundStyle(t.ok ? Theme.green : Theme.danger)
                }
            }
            if username != nil {
                Button("Remove keys", role: .destructive) {
                    WigleCredentials.clear()
                    apiName = ""; apiToken = ""; username = nil; message = nil
                }
            }
            if let m = message { Text(m).font(.callout).foregroundStyle(isError ? Theme.danger : Theme.textSecondary) }
        } header: {
            IconHeader(title: "WiGLE", symbol: "wifi", color: Color(hex: 0x00A3C4))
        } footer: {
            Text("Use the API Name and API Token from wigle.net > Account > API (not your password). They're kept in this phone's Keychain and sent only to api.wigle.net.")
        }
    }

    /// Checks the saved key against WiGLE: profile, then rank, then the upload log.
    private func testConnection() async {
        testing = true
        defer { testing = false }
        guard let name = WigleCredentials.apiName, let token = WigleCredentials.apiToken else {
            testResult = (false, "No key saved yet."); return
        }
        let client = WigleClient()
        let started = Date()
        switch await client.verify(name: name, token: token) {
        case .failure(let e): testResult = (false, e.friendlyMessage)
        case .success(let p):
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            var text = "Connected as \(p.userid ?? name) in \(ms) ms"
            if case .success(let s) = await client.userStats(name: name, token: token), let r = s.statistics?.rank ?? s.rank {
                text += " · rank #\(RunFormat.count(r))"
            }
            if case .success(let t) = await client.transactions(name: name, token: token, pageEnd: 10) {
                text += " · \(t.results?.count ?? 0) recent uploads"
            }
            testResult = (true, text)
        }
    }

    private func verifyAndSave() async {
        verifying = true
        defer { verifying = false }
        let name = apiName.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await WigleClient().verify(name: name, token: token) {
        case .success(let p):
            WigleCredentials.save(apiName: name, apiToken: token, username: p.userid)
            username = p.userid ?? name
            message = "Saved. Runs will upload to this WiGLE account."
            isError = false
        case .failure(let e):
            message = e.friendlyMessage
            isError = true
        }
    }
}

struct EinkSettingsSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScannerManager.self) private var scanner

    var body: some View {
        @Bindable var settings = settings
        let profile = ScannerProfile(hello: scanner.hello)
        Section {
            Toggle("Flip screen (upside down)", isOn: $settings.eink.flip)
            if let lite = profile.liteSummary {
                Text(lite).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            ForEach(RadioBand.allCases, id: \.self) { band in
                if profile.scans(band) {
                    Toggle("Scan \(band.label)", isOn: Binding(
                        get: { settings.eink.bandEnabled(band) },
                        set: { settings.eink.bands[band.rawValue] = $0 }))
                        .tint(band.tint)
                } else {
                    LabeledContent("Scan \(band.label)", value: "not on this scanner")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            NavigationLink("Trip computer fields") { TripFieldsView() }
        } header: {
            IconHeader(title: "Scanner screen and radios", symbol: "rectangle.on.rectangle", color: Color(hex: 0xE08A1E))
        } footer: {
            Text("Sent to the scanner when it connects. Bands you turn off are not scanned, counted or uploaded.")
        }
    }
}

struct TripFieldsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                ForEach(0..<10, id: \.self) { slot in
                    Picker("Slot \(slot + 1)", selection: Binding(
                        get: { slot < settings.eink.fields.count ? settings.eink.fields[slot] : EinkSettings.defaultFields[slot] },
                        set: { value in
                            var f = settings.eink.fields
                            while f.count < 10 { f.append(EinkSettings.defaultFields[f.count]) }
                            f[slot] = value
                            settings.eink.fields = f
                        })) {
                        ForEach(EinkSettings.allFields, id: \.self) { Text(EinkSettings.fieldLabel($0)).tag($0) }
                    }
                }
            } footer: {
                Text("The ten numbers on the scanner's Trip computer page, top left to bottom right.")
            }
            .wwRows()
            Button("Reset to defaults") { settings.eink.fields = EinkSettings.defaultFields }
                .listRowBackground(Theme.surface)
        }
        .wwScreen()
        .navigationTitle("Trip computer")
    }
}

struct GPSSettingsSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LocationTracker.self) private var location
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var settings = settings
        Section {
            LabeledContent("Location access", value: location.authorization.logText)
            if location.authorization != .authorizedAlways {
                LocationPermissionPrompt()
            }
            Picker("Coordinates", selection: $settings.coordinateFormat) {
                ForEach(CoordinateFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Text(settings.coordinateFormat.example).font(.caption.monospaced()).foregroundStyle(Theme.textSecondary)
            Picker("Locate networks with", selection: $settings.gpsPreference) {
                ForEach(GPSPreference.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Toggle("Keep screen on during runs", isOn: $settings.keepScreenOn)
        } header: {
            IconHeader(title: "GPS", symbol: "location.fill", color: Color(hex: 0x2EB6E8))
        } footer: {
            Text("Each network gets the location of the GPS you pick: Most accurate uses whichever fix is tighter at that moment; Scanner or Phone uses that one whenever it has a fix, and the other fills gaps. Degrees + minutes matches the scanner's screen.")
        }
        .onChange(of: settings.gpsPreference) { _, p in RunEngine.shared.pushGPSPreference(p) }
    }
}

/// Settings > Scanner: connect or disconnect the built-in demo scanner.
struct DemoScannerButton: View {
    @Environment(ScannerManager.self) private var scanner
    @Environment(RunEngine.self) private var engine

    var body: some View {
        if scanner.demoActive {
            Button("Stop demo", systemImage: "stop.circle") { scanner.stopDemo() }
                .foregroundStyle(Theme.amber)
        } else {
            Button("Try a demo scanner", systemImage: "testtube.2") { scanner.startDemo() }
                .disabled(engine.phase != .idle)
        }
    }
}
