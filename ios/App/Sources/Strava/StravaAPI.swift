import Foundation

/// Strava API, matching the Android client (checked against developers.strava.com, Nov 2026):
/// - Authorize (mobile): https://www.strava.com/oauth/mobile/authorize, redirect
///   `warwalker://localhost/strava` (the API app's Authorization Callback Domain is `localhost`),
///   response_type=code, approval_prompt=auto, scope read,activity:write, state.
/// - Token: POST /oauth/token, grant_type authorization_code or refresh_token. Access
///   tokens last 6 h; the refresh token can change on every refresh, so it is stored each time.
/// - Upload: POST /api/v3/uploads (multipart file, data_type=gpx, name, description,
///   external_id, sport_type); poll GET /api/v3/uploads/{id} at least 1 s apart.
/// - Revoke: POST /oauth/revoke (best effort on disconnect).
enum StravaAPI {
    static let redirectURI = "warwalker://localhost/strava"
    static let callbackScheme = "warwalker"
    static let scope = "read,activity:write"
    static let authorizeURL = URL(string: "https://www.strava.com/oauth/mobile/authorize")!
    static let tokenURL = URL(string: "https://www.strava.com/oauth/token")!
    static let revokeURL = URL(string: "https://www.strava.com/oauth/revoke")!
    static let apiBase = URL(string: "https://www.strava.com/api/v3")!

    struct Athlete: Decodable { var id: Int64?; var firstname: String?; var lastname: String? }

    struct TokenResponse: Decodable {
        var access_token: String?
        var refresh_token: String?
        var expires_at: Int64?
        var athlete: Athlete?
    }

    struct UploadResponse: Decodable {
        var id: Int64?
        var id_str: String?
        var error: String?
        var status: String?
        var activity_id: Int64?

        var uploadID: String? { id_str ?? id.map(String.init) }
    }

    enum Failure: Error, Equatable {
        case http(Int, String?)
        case network(String)
        case notConnected
        case badResponse
    }

    static func authorizeURL(clientID: String, state: String) -> URL {
        var c = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "approval_prompt", value: "auto"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
        ]
        return c.url!
    }

    static func exchangeCode(clientID: String, secret: String, code: String) async throws -> TokenResponse {
        try await send(form(tokenURL, ["client_id": clientID, "client_secret": secret, "code": code,
                                        "grant_type": "authorization_code"]))
    }

    static func refresh(clientID: String, secret: String, refreshToken: String) async throws -> TokenResponse {
        try await send(form(tokenURL, ["client_id": clientID, "client_secret": secret,
                                        "grant_type": "refresh_token", "refresh_token": refreshToken]))
    }

    static func upload(token: String, gpx: String, fileName: String, name: String, description: String,
                       externalID: String, sportType: String) async throws -> UploadResponse {
        let boundary = "WarWalker-\(UUID().uuidString)"
        var req = URLRequest(url: apiBase.appendingPathComponent("uploads"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = multipart(boundary: boundary, fields: [
            ("data_type", "gpx"), ("name", name), ("description", description),
            ("external_id", externalID), ("sport_type", sportType),
        ], file: (fileName, "application/gpx+xml", Data(gpx.utf8)))
        return try await send(req)
    }

    static func uploadStatus(token: String, uploadID: String) async throws -> UploadResponse {
        var req = URLRequest(url: apiBase.appendingPathComponent("uploads/\(uploadID)"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await send(req)
    }

    /// PUT /api/v3/activities/{id} with a new description (needs activity:write).
    struct ActivityResponse: Decodable { var id: Int64? }
    static func updateDescription(token: String, activityID: String, description: String) async throws {
        var req = form(apiBase.appendingPathComponent("activities/\(activityID)"), ["description": description])
        req.httpMethod = "PUT"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let _: ActivityResponse = try await send(req)
    }

    static func revoke(clientID: String, secret: String, token: String) async {
        var req = form(revokeURL, ["token": token, "token_type_hint": "refresh_token"])
        let basic = Data("\(clientID):\(secret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        _ = try? await session.data(for: req)
    }

    // MARK: Plumbing

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        c.httpAdditionalHeaders = ["User-Agent": "WarWalker-iOS/\(version)"]
        return URLSession(configuration: c)
    }()

    static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        return req
    }

    static func multipart(boundary: String, fields: [(String, String)], file: (name: String, type: String, data: Data)) -> Data {
        var d = Data()
        func line(_ s: String) { d.append(Data((s + "\r\n").utf8)) }
        for (k, v) in fields {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(k)\"")
            line("")
            line(v)
        }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"file\"; filename=\"\(file.name)\"")
        line("Content-Type: \(file.type)")
        line("")
        d.append(file.data)
        line("")
        line("--\(boundary)--")
        return d
    }

    private static func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse else { throw Failure.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure.http(http.statusCode, String(data: data, encoding: .utf8))
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw Failure.badResponse }
    }
}

extension StravaAPI.Failure {
    var isRetryable: Bool {
        switch self {
        case .network: return true
        case .http(let code, _): return code == 429 || code >= 500
        default: return false
        }
    }

    /// Android's StravaUploader wording.
    var friendlyMessage: String {
        switch self {
        case .http(401, _): return "Strava didn't accept the connection. Reconnect Strava in Settings."
        case .http(403, _): return "Strava needs the activity:write permission. Reconnect and allow uploads."
        case .http(429, _): return "Strava's rate limit was hit. Try again later from History."
        case .http(let c, _): return "Strava upload failed (error \(c)). Retry from History."
        case .network: return "Couldn't reach Strava. Retry from History."
        case .notConnected: return "Strava isn't connected."
        case .badResponse: return "Strava sent an answer WarWalker didn't understand. Retry from History."
        }
    }
}
