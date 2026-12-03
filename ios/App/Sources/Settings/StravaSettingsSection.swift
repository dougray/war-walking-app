import SwiftUI

/// Strava, bring-your-own API app (like the WiGLE key): the user's own client
/// id + secret in the Keychain, OAuth in an ASWebAuthenticationSession, then
/// each run uploads as GPX (StravaUploadHook). Mirrors Android's Settings > Strava.
struct StravaSettingsSection: View {
    @State private var clientID = StravaStore.clientID ?? ""
    @State private var secret = StravaStore.clientSecret ?? ""
    @State private var hasApp = StravaStore.hasApp
    @State private var connected = StravaStore.isConnected
    @State private var athlete = StravaStore.athlete
    @State private var sport = StravaStore.sportType
    @State private var auto = StravaStore.autoUpload
    @State private var working = false
    @State private var message: String?
    @State private var isError = false
    @State private var showHelp = false

    var body: some View {
        Section {
            if connected {
                Label(athlete.map { "Connected as \($0)" } ?? "Connected", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Theme.green)
                Toggle("Send each run to Strava", isOn: $auto)
                    .onChange(of: auto) { _, v in StravaStore.autoUpload = v }
                Picker("Upload as", selection: $sport) {
                    Text("Run").tag("Run")
                    Text("Walk").tag("Walk")
                    Text("Hike").tag("Hike")
                }
                .onChange(of: sport) { _, v in StravaStore.sportType = v }
                Button("Disconnect Strava", role: .destructive) {
                    Task {
                        working = true
                        await StravaAuth.disconnect()
                        working = false
                        reload()
                        message = "Disconnected."
                        isError = false
                    }
                }
                .disabled(working)
            } else {
                TextField("Client ID", text: $clientID)
                    .keyboardType(.numberPad)
                    .textContentType(.username)
                SecureField("Client Secret", text: $secret)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await saveAndConnect() }
                } label: {
                    if working { HStack { ProgressView(); Text("Connecting to Strava...") } }
                    else { Text("Save & Connect") }
                }
                .disabled(working || clientID.isEmpty || secret.isEmpty)
                DisclosureGroup("How to make your Strava API app", isExpanded: $showHelp) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. On a computer, open strava.com/settings/api and create an app (any name and website).")
                        Text("2. Set Authorization Callback Domain to **localhost**.")
                        Text("3. Copy the Client ID and Client Secret here, tap Save & Connect and allow \"Upload your activities\".")
                        Text("4. Join the **WarWalkers** club on Strava to see other WarWalker runs.")
                    }
                    .font(.footnote)
                }
            }
            if hasApp {
                Button("Remove Strava app keys", role: .destructive) {
                    StravaStore.clearAll()
                    clientID = ""; secret = ""
                    reload()
                    message = nil
                }
            }
            if let m = message { Text(m).font(.callout).foregroundStyle(isError ? .red : .secondary) }
        } header: {
            IconHeader(title: "Strava", symbol: "figure.run", color: Color(hex: 0xFC4C02))
        } footer: {
            Text("Uses your own free Strava API app. Keys stay in this phone's Keychain and go only to strava.com. Each run is posted with its route, heart rate from your watch, and \"N networks, M new to me · WarWalker\". No key? Strava can import runs from Apple Health instead (Strava app > Settings > Applications, Services, and Devices > Health).")
        }
    }

    private func reload() {
        hasApp = StravaStore.hasApp
        connected = StravaStore.isConnected
        athlete = StravaStore.athlete
    }

    private func saveAndConnect() async {
        working = true
        defer { working = false }
        StravaStore.saveApp(clientID: clientID, secret: secret)
        reload()
        switch await StravaAuth.connect() {
        case .success(let name):
            message = name.map { "Strava connected as \($0)." } ?? "Strava connected."
            isError = false
        case .failure(let e):
            message = e.message
            isError = e != .cancelled
        }
        reload()
    }
}
