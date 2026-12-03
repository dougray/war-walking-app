import Foundation

/// What the iPhone and the Apple Watch say to each other over WatchConnectivity.
/// Every message is one JSON blob under `payloadKey`, so both sides decode the
/// same Codable type whether it came by sendMessage, transferUserInfo or the
/// application context.
public enum WatchMessage: Codable, Equatable, Sendable {
    /// phone -> watch: the live run state (about once a second during a run).
    case snapshot(RunSnapshot)
    /// watch -> phone: latest heart rate from the watch's workout.
    case heartRate(bpm: Int, at: Date)
    /// watch -> phone: the user started a run on the watch ("running" or "walking") at `at`.
    /// It can arrive late (transferUserInfo is queued): the phone ignores one older than `startMaxAge`.
    case startRun(activity: WatchActivity, at: Date?)
    /// watch -> phone: the user stopped the run on the watch at `at`. The phone
    /// ignores a stop from before its current run started.
    case stopRun(at: Date?)
    /// watch -> phone: the watch saved its HKWorkout for the run that started at `runStart`.
    case workoutSaved(uuid: String, runStart: Date?, workoutStart: Date)
    /// watch -> phone: the watch's workout session started (so the phone waits for `workoutSaved`).
    case workoutStarted(at: Date)

    public static let payloadKey = "ww"

    /// A queued watch `startRun` older than this starts nothing.
    public static let startMaxAge: TimeInterval = 60

    /// Whether a watch `startRun` sent at `at` should still start a run at `now`.
    public static func startIsFresh(_ at: Date?, now: Date = Date()) -> Bool {
        guard let at else { return false }
        return now.timeIntervalSince(at) <= startMaxAge && at.timeIntervalSince(now) < startMaxAge
    }

    /// Whether a watch `stopRun` sent at `at` applies to a run that started at `runStart`.
    public static func stopApplies(_ at: Date?, runStart: Date?) -> Bool {
        guard let at, let runStart else { return true }
        return at >= runStart.addingTimeInterval(-5)
    }

    public func encoded() throws -> [String: Any] {
        [Self.payloadKey: try Self.encoder.encode(self)]
    }

    public static func decode(_ dict: [String: Any]) throws -> WatchMessage {
        guard let data = dict[payloadKey] as? Data else { throw WatchMessageError.missingPayload }
        return try decoder.decode(WatchMessage.self, from: data)
    }

    /// Heart rate, `workoutSaved` and stop must arrive even if the other side is
    /// asleep; snapshots are latest-wins and go in the application context instead.
    public var needsGuaranteedDelivery: Bool {
        switch self {
        case .snapshot, .heartRate: return false
        default: return true
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
}

public enum WatchMessageError: Error { case missingPayload }

public enum WatchActivity: String, Codable, CaseIterable, Sendable {
    case running, walking

    public var label: String { self == .running ? "Run" : "Walk" }
}

/// Haptic moments on the watch, worked out from two snapshots in a row.
public enum WatchAlert: Equatable, Sendable {
    /// About 50 m before the next turn.
    case turnApproaching
    /// At the turn (within 12 m).
    case turnNow
    case scannerDisconnected
    case gpsLost
    /// Every 100 networks; carries the new hundred (100, 200, ...).
    case milestone(Int)

    public static let approachMeters: Double = 50
    public static let atTurnMeters: Double = 12

    /// Alerts to play going from `old` to `new`. Only while a run is going.
    public static func between(_ old: RunSnapshot?, _ new: RunSnapshot) -> [WatchAlert] {
        guard new.phase == .running, let old, old.phase == .running else { return [] }
        var out: [WatchAlert] = []

        if let d = new.nextTurnDistance, new.nextTurn != nil {
            let sameTurn = old.nextTurn == new.nextTurn
            let before = sameTurn ? old.nextTurnDistance : nil
            if d <= atTurnMeters, before.map({ $0 > atTurnMeters }) ?? true {
                out.append(.turnNow)
            } else if d <= approachMeters, d > atTurnMeters, before.map({ $0 > approachMeters }) ?? true {
                out.append(.turnApproaching)
            }
        }
        if old.scannerConnected && !new.scannerConnected { out.append(.scannerDisconnected) }
        if new.scannerConnected && old.scannerGPSFix && !new.scannerGPSFix { out.append(.gpsLost) }
        let oldHundreds = old.networksTotal / 100, newHundreds = new.networksTotal / 100
        if newHundreds > oldHundreds, newHundreds > 0 { out.append(.milestone(newHundreds * 100)) }
        return out
    }
}

/// Arrow (SF Symbol) and words for a route turn direction.
public enum TurnSymbol {
    public static func systemImage(_ dir: String) -> String {
        switch dir {
        case "left": return "arrow.turn.up.left"
        case "right": return "arrow.turn.up.right"
        case "slight-left": return "arrow.up.left"
        case "slight-right": return "arrow.up.right"
        case "sharp-left": return "arrow.down.left"
        case "sharp-right": return "arrow.down.right"
        case "u-turn": return "arrow.uturn.down"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    public static func words(_ dir: String) -> String {
        switch dir {
        case "left": return "Turn left"
        case "right": return "Turn right"
        case "slight-left": return "Bear left"
        case "slight-right": return "Bear right"
        case "sharp-left": return "Sharp left"
        case "sharp-right": return "Sharp right"
        case "u-turn": return "U-turn"
        case "arrive": return "Arrive"
        default: return "Straight on"
        }
    }
}
