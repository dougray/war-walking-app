import Foundation

/// The scanner side's record of one session: every event it sent, stamped with
/// a monotonic `seq`, so a phone that reconnects can ask for `replay`.
/// Used by the Mac stand-in; the Pi implements the same rules in Python.
///
/// Rules (protocol v1):
/// - `hello` is always seq 0 and is not logged.
/// - seq restarts at 1 per session; every other event gets the next seq.
/// - `status` gets a seq but is NOT logged or replayed (`stampUnlogged`).
/// - `replay(from: n)` resends logged events with seq strictly greater than n
///   (n = the last seq the phone has). Matches the Pi implementation.
public struct ScannerSessionLog: Sendable {
    public let session: String
    public let startedAt: Date
    public private(set) var events: [ScannerEvent] = []
    public private(set) var nextSeq = 1
    public private(set) var rows = 0
    private var unique: [RadioBand: Set<String>] = [:]

    public init(session: String, startedAt: Date = Date()) {
        self.session = session
        self.startedAt = startedAt
    }

    /// Stamps the next seq on `event`, records it, and returns the stamped event.
    @discardableResult
    public mutating func append(_ event: ScannerEvent) -> ScannerEvent {
        let stamped = event.withSeq(nextSeq)
        nextSeq += 1
        events.append(stamped)
        switch stamped {
        case .wifi(let w):
            rows += 1
            if let band = w.band { unique[band, default: []].insert(w.bssid.lowercased()) }
        case .ble(let b):
            rows += 1
            unique[.ble, default: []].insert(b.mac.lowercased())
        default: break
        }
        return stamped
    }

    /// Stamps the next seq without logging (used for `status`).
    public mutating func stampUnlogged(_ event: ScannerEvent) -> ScannerEvent {
        let stamped = event.withSeq(nextSeq)
        nextSeq += 1
        return stamped
    }

    public func replay(from: Int) -> [ScannerEvent] {
        events.filter { ($0.seq ?? 0) > from }
    }

    public var lastSeq: Int { nextSeq - 1 }

    /// `radios` for a status event: unique networks this session per band.
    public var radios: [String: Int] {
        var r: [String: Int] = [:]
        for band in RadioBand.allCases { r[band.rawValue] = unique[band]?.count ?? 0 }
        return r
    }

    public func uniqueCount(_ band: RadioBand) -> Int { unique[band]?.count ?? 0 }
}
