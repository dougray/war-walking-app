import Foundation

struct WigleProfile: Decodable {
    var success: Bool?
    var userid: String?
    var email: String?
}

struct WigleUserStats: Decodable {
    var success: Bool?
    var imageBadgeUrl: String?
    var rank: Int?
    var monthRank: Int?
    var user: String?
    var statistics: Standings?

    struct Standings: Decodable {
        var rank: Int?
        var monthRank: Int?
        var userName: String?
        var discoveredWiFiGPS: Int?
        var discoveredWiFi: Int?
        var discoveredCellGPS: Int?
        var discoveredCell: Int?
        var discoveredBtGPS: Int?
        var discoveredBt: Int?
        var eventMonthCount: Int?
        var eventPrevMonthCount: Int?
        var totalWiFiLocations: Int64?
    }
}

/// GET /api/v2/file/transactions (TranslogResponse in WiGLE's swagger).
struct WigleTransactionsResponse: Decodable {
    var success: Bool?
    var results: [WigleTransLog]?
}

/// One upload in WiGLE's log. Numbers are decoded leniently (WiGLE sends
/// some as strings or floats).
struct WigleTransLog: Decodable, Equatable {
    var transid: String?
    var status: String?
    var percentDone: Int?
    var discoveredGps: Int?
    var btDiscoveredGps: Int?
    var discovered: Int?
    var totalGps: Int?
    var total: Int?
    var lastupdt: String?
    /// Name of the uploaded file (WiGLE keeps the client's file name).
    var fileName: String?

    enum CodingKeys: String, CodingKey {
        case transid, status, percentDone, discoveredGps, btDiscoveredGps, discovered, totalGps, total, lastupdt, fileName
    }

    init(transid: String?, status: String? = nil, percentDone: Int? = nil, discoveredGps: Int? = nil,
         btDiscoveredGps: Int? = nil, discovered: Int? = nil, totalGps: Int? = nil, total: Int? = nil) {
        self.transid = transid; self.status = status; self.percentDone = percentDone
        self.discoveredGps = discoveredGps; self.btDiscoveredGps = btDiscoveredGps
        self.discovered = discovered; self.totalGps = totalGps; self.total = total
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ k: CodingKeys) -> Int? {
            if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
            if let v = try? c.decodeIfPresent(Double.self, forKey: k) { return Int(v) }
            if let v = try? c.decodeIfPresent(String.self, forKey: k) { return Int(v) ?? Double(v).map { Int($0) } }
            return nil
        }
        transid = try? c.decodeIfPresent(String.self, forKey: .transid)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? int(.status).map(String.init)
        percentDone = int(.percentDone)
        discoveredGps = int(.discoveredGps)
        btDiscoveredGps = int(.btDiscoveredGps)
        discovered = int(.discovered)
        totalGps = int(.totalGps)
        total = int(.total)
        lastupdt = try? c.decodeIfPresent(String.self, forKey: .lastupdt)
        fileName = try? c.decodeIfPresent(String.self, forKey: .fileName)
    }
}

/// Reports bytes sent for one upload task.
final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double) -> Void
    init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}

struct WigleUploadResponse: Decodable {
    var success: Bool?
    var transid: String?
    var message: String?
}

extension WigleUploadResponse {
    private enum Keys: String, CodingKey { case success, transid, message, results }
    private enum ResultsKeys: String, CodingKey { case transids }
    private struct Transaction: Decodable { var transId: String? }

    /// WiGLE's upload reply nests the id: `{"success":true,"results":{"transids":[{"transId":...}]}}`
    /// (as WiGLE's own Android app reads it). A top-level `transid` is accepted too.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        success = try? c.decodeIfPresent(Bool.self, forKey: .success)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        let nested = (try? c.nestedContainer(keyedBy: ResultsKeys.self, forKey: .results))
            .flatMap { try? $0.decodeIfPresent([Transaction].self, forKey: .transids) }?
            .compactMap(\.transId).first { !$0.isEmpty }
        transid = (try? c.decodeIfPresent(String.self, forKey: .transid)).flatMap { $0 } ?? nested
    }
}

extension WigleTransactionsResponse {
    /// The transid of an earlier upload of `fileName`, if WiGLE has one.
    func transid(forFile fileName: String) -> String? {
        results?.first { $0.fileName == fileName && $0.transid != nil }?.transid
    }
}

enum WigleError: Error, Equatable {
    case http(code: Int)
    /// 2xx but WiGLE said success:false.
    case rejected(message: String?)
    case network
    case decoding

    var isTransient: Bool {
        switch self {
        case .http(let c): return c == 429 || c >= 500
        case .network: return true
        default: return false
        }
    }

    /// Android's friendlyWigleMessage, word for word where it applies.
    var friendlyMessage: String {
        switch self {
        case .http(let c) where c == 401 || c == 403:
            return "WiGLE didn't accept that API Name/Token. Copy both again from wigle.net > Account > API."
        case .http(429): return "WiGLE is limiting requests right now. Try again in a few minutes."
        case .http(let c) where c >= 500: return "WiGLE is having trouble. Try again later."
        case .http(let c): return "WiGLE couldn't process that request (error \(c)). Try again later."
        case .network: return "Can't reach WiGLE. Check your connection and try again."
        case .rejected(let m): return "WiGLE didn't accept the file" + (m.map { ": \($0)" } ?? ".")
        case .decoding: return "Something went wrong talking to WiGLE. Try again later."
        }
    }
}

/// Direct client for api.wigle.net with the user's own API Name/Token (Basic auth).
/// No WarWalker server in between.
struct WigleClient {
    var baseURL = URL(string: "https://api.wigle.net/")!
    var session: URLSession = .shared
    /// Attempts for an upload when the failure is transient (network, 429, 5xx).
    var uploadAttempts = 3
    var retryDelay: (Int) -> TimeInterval = { attempt in pow(2, Double(attempt)) * 2 }

    static func basicAuth(name: String, token: String) -> String {
        "Basic " + Data("\(name):\(token)".utf8).base64EncodedString()
    }

    func verify(name: String, token: String) async -> Result<WigleProfile, WigleError> {
        await get("api/v2/profile/user", name: name, token: token)
    }

    func userStats(name: String, token: String) async -> Result<WigleUserStats, WigleError> {
        await get("api/v2/stats/user", name: name, token: token)
    }

    /// The user's upload log (GET /api/v2/file/transactions), newest first.
    func transactions(name: String, token: String, pageStart: Int = 0, pageEnd: Int = 100) async -> Result<WigleTransactionsResponse, WigleError> {
        await get("api/v2/file/transactions?pagestart=\(pageStart)&pageend=\(pageEnd)", name: name, token: token)
    }

    /// `progress` gets 0...1 as the file is sent (main queue not guaranteed).
    func upload(file: URL, name: String, token: String,
                progress: (@Sendable (Double) -> Void)? = nil) async -> Result<WigleUploadResponse, WigleError> {
        var last: WigleError = .network
        for attempt in 0..<max(1, uploadAttempts) {
            // A timeout can hide an upload WiGLE did accept: look before sending it again.
            if attempt > 0, last == .network, let t = await alreadyUploaded(file.lastPathComponent, name: name, token: token) {
                return .success(WigleUploadResponse(success: true, transid: t, message: nil))
            }
            let r = await uploadOnce(file: file, name: name, token: token, progress: progress)
            switch r {
            case .success: return r
            case .failure(let e):
                last = e
                guard e.isTransient, attempt < uploadAttempts - 1 else { return .failure(e) }
                try? await Task.sleep(nanoseconds: UInt64(retryDelay(attempt) * 1_000_000_000))
            }
        }
        return .failure(last)
    }

    /// The transid of an earlier upload of this file name, from the user's recent upload log.
    func alreadyUploaded(_ fileName: String, name: String, token: String) async -> String? {
        guard case .success(let log) = await transactions(name: name, token: token, pageStart: 0, pageEnd: 25) else { return nil }
        return log.transid(forFile: fileName)
    }

    static func multipartBody(fileName: String, fileData: Data, boundary: String) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: text/csv\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    private func uploadOnce(file: URL, name: String, token: String,
                            progress: (@Sendable (Double) -> Void)?) async -> Result<WigleUploadResponse, WigleError> {
        guard let data = try? Data(contentsOf: file) else { return .failure(.rejected(message: "scan file missing")) }
        let boundary = "WarWalker-\(UUID().uuidString)"
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v2/file/upload"))
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue(Self.basicAuth(name: name, token: token), forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let body = Self.multipartBody(fileName: file.lastPathComponent, fileData: data, boundary: boundary)
        let result: Result<WigleUploadResponse, WigleError> = await send(req, body: body,
                                                                         delegate: progress.map(UploadProgressDelegate.init))
        if case .success(let r) = result, r.success == false {
            return .failure(.rejected(message: r.message))
        }
        return result
    }

    private func get<T: Decodable>(_ path: String, name: String, token: String) async -> Result<T, WigleError> {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var url = baseURL.appendingPathComponent(parts[0])
        if parts.count > 1, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.percentEncodedQuery = parts[1]
            url = c.url ?? url
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(Self.basicAuth(name: name, token: token), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return await send(req, body: nil)
    }

    private func send<T: Decodable>(_ req: URLRequest, body: Data?,
                                    delegate: URLSessionTaskDelegate? = nil) async -> Result<T, WigleError> {
        do {
            let (data, resp): (Data, URLResponse)
            if let body {
                (data, resp) = try await session.upload(for: req, from: body, delegate: delegate)
            } else {
                (data, resp) = try await session.data(for: req)
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { return .failure(.http(code: code)) }
            do { return .success(try JSONDecoder().decode(T.self, from: data)) } catch { return .failure(.decoding) }
        } catch {
            return .failure(.network)
        }
    }
}
