import Foundation

/// Live state of a run, as the phone publishes it to the watch (and anything
/// else that wants a compact view). Codable so the watch agent can send it
/// over WatchConnectivity as-is.
public struct RunSnapshot: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case idle, running, saving }

    public var phase: Phase
    public var startedAt: Date?
    /// metres
    public var distance: Double
    public var movingSeconds: Int
    /// seconds per km
    public var pace: Int?
    public var heartRate: Int?
    public var networksTotal: Int
    public var newToYou: Int
    public var perBand: [String: Int]
    public var scannerConnected: Bool
    public var scannerGPSFix: Bool
    public var scannerBattery: Int?
    public var freshFraction: Double?
    /// Next turn from the planned route, if any.
    public var nextTurn: RouteTurn?
    public var nextTurnDistance: Double?
    /// Something the runner must do on the phone (e.g. "Open WarWalker on your phone"), shown on the watch.
    public var notice: String?

    public init(phase: Phase = .idle, startedAt: Date? = nil, distance: Double = 0, movingSeconds: Int = 0,
                pace: Int? = nil, heartRate: Int? = nil, networksTotal: Int = 0, newToYou: Int = 0,
                perBand: [String: Int] = [:], scannerConnected: Bool = false, scannerGPSFix: Bool = false,
                scannerBattery: Int? = nil, freshFraction: Double? = nil, nextTurn: RouteTurn? = nil,
                nextTurnDistance: Double? = nil, notice: String? = nil) {
        self.phase = phase; self.startedAt = startedAt; self.distance = distance; self.movingSeconds = movingSeconds
        self.pace = pace; self.heartRate = heartRate; self.networksTotal = networksTotal; self.newToYou = newToYou
        self.perBand = perBand; self.scannerConnected = scannerConnected; self.scannerGPSFix = scannerGPSFix
        self.scannerBattery = scannerBattery; self.freshFraction = freshFraction; self.nextTurn = nextTurn
        self.nextTurnDistance = nextTurnDistance
        self.notice = notice
    }
}
