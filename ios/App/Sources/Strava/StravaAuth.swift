import Foundation
import AuthenticationServices
import UIKit

/// Bring-your-own Strava API app: the user's client id + secret and the OAuth
/// tokens, all in the Keychain (`KeychainStore.strava`). Nothing leaves the
/// phone except to strava.com. The sport type is a plain preference.
enum StravaStore {
    private static let store = KeychainStore.strava
    private static let sportKey = "stravaSportType"
    private static let autoKey = "stravaAutoUpload"

    static var clientID: String? { store.get("clientId") }
    static var clientSecret: String? { store.get("clientSecret") }
    static var accessToken: String? { store.get("accessToken") }
    static var refreshToken: String? { store.get("refreshToken") }
    static var expiresAt: Int64 { Int64(store.get("expiresAt") ?? "") ?? 0 }
    static var athlete: String? { store.get("athlete") }

    static var hasApp: Bool { !(clientID ?? "").isEmpty && !(clientSecret ?? "").isEmpty }
    static var isConnected: Bool { !(refreshToken ?? "").isEmpty }

    static func saveApp(clientID: String, secret: String) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tokens belong to the old app; a new client id needs a fresh connect.
        if self.clientID != id { clearTokens() }
        store.set(id, for: "clientId")
        store.set(secret.trimmingCharacters(in: .whitespacesAndNewlines), for: "clientSecret")
    }

    static func saveTokens(access: String, refresh: String, expiresAt: Int64, athlete: String?) {
        store.set(access, for: "accessToken")
        store.set(refresh, for: "refreshToken")
        store.set(String(expiresAt), for: "expiresAt")
        if let athlete { store.set(athlete, for: "athlete") }
    }

    static func clearTokens() {
        for k in ["accessToken", "refreshToken", "expiresAt", "athlete"] { store.delete(k) }
    }

    static func clearAll() {
        clearTokens()
        store.delete("clientId"); store.delete("clientSecret")
    }

    /// Strava sport_type for uploads: "Run", "Walk" or "Hike".
    static var sportType: String {
        get { UserDefaults.standard.string(forKey: sportKey) ?? "Run" }
        set { UserDefaults.standard.set(newValue, forKey: sportKey) }
    }

    /// Send each finished run to Strava (when connected). Default on.
    static var autoUpload: Bool {
        get { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoKey) }
    }
}

/// When to refresh the access token (pure, tested).
enum StravaTokenPolicy {
    /// Refresh this long before the access token expires.
    static let margin: Int64 = 300

    enum Decision: Equatable { case useCurrent, refresh, notConnected }

    static func decide(accessToken: String?, refreshToken: String?, expiresAt: Int64, now: Int64, force: Bool) -> Decision {
        guard let r = refreshToken, !r.isEmpty else { return .notConnected }
        if force { return .refresh }
        guard let a = accessToken, !a.isEmpty else { return .refresh }
        return expiresAt - now > margin ? .useCurrent : .refresh
    }
}

enum StravaAuth {
    static func athleteName(_ a: StravaAPI.Athlete?) -> String? {
        guard let a else { return nil }
        let n = [a.firstname, a.lastname].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? nil : n
    }

    /// A valid access token, refreshed (and the possibly-new refresh token stored) when near expiry.
    static func validToken(force: Bool = false) async throws -> String {
        let decision = StravaTokenPolicy.decide(accessToken: StravaStore.accessToken, refreshToken: StravaStore.refreshToken,
                                                expiresAt: StravaStore.expiresAt,
                                                now: Int64(Date().timeIntervalSince1970), force: force)
        switch decision {
        case .notConnected: throw StravaAPI.Failure.notConnected
        case .useCurrent: return StravaStore.accessToken!
        case .refresh:
            guard let id = StravaStore.clientID, let secret = StravaStore.clientSecret,
                  let refresh = StravaStore.refreshToken else { throw StravaAPI.Failure.notConnected }
            let t = try await StravaAPI.refresh(clientID: id, secret: secret, refreshToken: refresh)
            guard let access = t.access_token else { throw StravaAPI.Failure.badResponse }
            StravaStore.saveTokens(access: access, refresh: t.refresh_token ?? refresh,
                                   expiresAt: t.expires_at ?? 0, athlete: nil)
            return access
        }
    }

    /// Checks Strava's redirect (pure, tested). Returns the code or a user-facing error.
    static func parseCallback(_ url: URL?, expectedState: String) -> Result<String, ConnectError> {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return .failure(.cancelled)
        }
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if q("error") != nil { return .failure(.denied) }
        guard q("state") == expectedState else { return .failure(.stateMismatch) }
        guard let code = q("code"), !code.isEmpty else { return .failure(.noCode) }
        guard (q("scope") ?? "").contains("activity:write") else { return .failure(.noWriteScope) }
        return .success(code)
    }

    enum ConnectError: Error, Equatable {
        case noApp, cancelled, denied, stateMismatch, noCode, noWriteScope, exchangeFailed

        var message: String {
            switch self {
            case .noApp: return "Save your Strava client id and secret first."
            case .cancelled: return "Strava sign-in was cancelled."
            case .denied: return "Strava access wasn't granted."
            case .stateMismatch: return "Strava sign-in didn't match this app's request. Try again."
            case .noCode: return "Strava didn't send an authorization code."
            case .noWriteScope: return "Strava connected without upload permission. Connect again and leave \"Upload your activities\" ticked."
            case .exchangeFailed: return "Couldn't finish connecting Strava. Check the client id and secret."
            }
        }
    }

    /// Runs the OAuth flow in an ASWebAuthenticationSession and stores the tokens.
    @MainActor
    static func connect() async -> Result<String?, ConnectError> {
        guard StravaStore.hasApp, let id = StravaStore.clientID, let secret = StravaStore.clientSecret else {
            return .failure(.noApp)
        }
        let state = UUID().uuidString
        let url = StravaAPI.authorizeURL(clientID: id, state: state)
        let callback: URL? = await withCheckedContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: StravaAPI.callbackScheme) { url, _ in
                currentSession = nil
                cont.resume(returning: url)
            }
            currentSession = session // must stay alive while it's on screen
            session.presentationContextProvider = PresentationAnchor.shared
            session.prefersEphemeralWebBrowserSession = false
            if !session.start() { currentSession = nil; cont.resume(returning: nil) }
        }
        switch parseCallback(callback, expectedState: state) {
        case .failure(let e): return .failure(e)
        case .success(let code):
            do {
                let t = try await StravaAPI.exchangeCode(clientID: id, secret: secret, code: code)
                guard let a = t.access_token, let r = t.refresh_token else { return .failure(.exchangeFailed) }
                let name = athleteName(t.athlete)
                StravaStore.saveTokens(access: a, refresh: r, expiresAt: t.expires_at ?? 0, athlete: name)
                return .success(name)
            } catch {
                return .failure(.exchangeFailed)
            }
        }
    }

    @MainActor private static var currentSession: ASWebAuthenticationSession?

    static func disconnect() async {
        if let id = StravaStore.clientID, let secret = StravaStore.clientSecret, let r = StravaStore.refreshToken {
            await StravaAPI.revoke(clientID: id, secret: secret, token: r)
        }
        StravaStore.clearTokens()
    }

    private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        static let shared = PresentationAnchor()
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}
