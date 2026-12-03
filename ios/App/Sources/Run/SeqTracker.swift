import Foundation

/// Which event seqs of the current scanner session the phone already has, and
/// what to ask the scanner to `replay` so gaps fill in.
///
/// Rules (docs/protocol/NOTES.md):
/// - `replay {from: N}` makes the scanner resend its logged events with seq > N.
///   The phone always asks from just below its first gap (`floor`), never from
///   the highest seq it has seen, so a gap left by a dropped notification or a
///   truncated replay is asked for again.
/// - `status` events take a seq but are never logged, so they never replay.
///   A received status counts as present. A status the phone never got (link
///   down) leaves a gap that no replay can fill: after a replay settles, gaps
///   that lie *inside* the range the replay delivered are such unlogged seqs and
///   are marked present. Gaps *below* the first replayed row mean the scanner
///   dropped the start of the replay (its queue cap) and are asked for again.
/// - seq 0 (`hello`) and negative seqs are not tracked.
struct SeqTracker: Equatable {
    /// Every seq in 1...floor is present.
    private(set) var floor = 0
    /// Present seqs above `floor + 1` (kept small: they fold into `floor`).
    private(set) var above: Set<Int> = []
    private(set) var maxSeen = 0

    /// An outstanding replay: asked from `from`; lowest logged seq it delivered.
    struct Replay: Equatable {
        var from: Int
        var lowestRow: Int?
        var statusesSince = 0
        var rounds = 0
    }
    private(set) var replay: Replay?
    /// Rounds in a row that did not move `floor` (gives up after `maxStuckRounds`).
    private(set) var stuckRounds = 0
    static let maxStuckRounds = 4
    /// A replay counts as settled after this many `status` events arrive behind it
    /// (the scanner queues replayed events ahead of later statuses; it sends one every 2 s).
    static let statusesToSettle = 3

    var hasGaps: Bool { floor < maxSeen }
    /// The first seq still missing.
    var firstMissing: Int { floor + 1 }
    /// `from` for a `replay` command: everything after the last contiguous seq.
    var replayFrom: Int { floor }

    func contains(_ seq: Int) -> Bool { seq <= floor || above.contains(seq) }

    /// Records a seq; false when it was already present (replay overlap).
    @discardableResult
    mutating func insert(_ seq: Int) -> Bool {
        guard seq > 0 else { return true }
        guard !contains(seq) else { return false }
        above.insert(seq)
        maxSeen = max(maxSeen, seq)
        compact()
        return true
    }

    private mutating func compact() {
        while above.remove(floor + 1) != nil { floor += 1 }
    }

    mutating func reset() {
        self = SeqTracker()
    }

    // MARK: Replay rounds

    /// Call when sending `replay`; returns its `from`.
    mutating func beginReplay() -> Int {
        let rounds = replay?.rounds ?? 0
        replay = Replay(from: floor, lowestRow: nil, statusesSince: 0, rounds: rounds + 1)
        return floor
    }

    /// A logged event (wifi/ble/mark/ended) arrived, new or duplicate.
    mutating func noteRow(_ seq: Int) {
        guard var r = replay, seq > r.from else { return }
        r.lowestRow = min(r.lowestRow ?? seq, seq)
        replay = r
    }

    /// A status arrived (its seq should already be inserted). Returns the `from`
    /// of a follow-up replay when the outstanding one settled with gaps it can
    /// still fill, else nil.
    mutating func noteStatus() -> Int? {
        guard var r = replay else { return nil }
        r.statusesSince += 1
        replay = r
        guard r.statusesSince >= Self.statusesToSettle else { return nil }
        return settle()
    }

    /// Ends the outstanding replay round. Gaps above the lowest replayed row are
    /// unlogged seqs (statuses) and become present; a gap below it is asked for again.
    mutating func settle() -> Int? {
        guard let r = replay else { return nil }
        replay = nil
        let floorBefore = r.from
        if let low = r.lowestRow {
            // Everything the scanner logged in [low, maxSeen] came through; what is
            // missing there was never logged (unlogged status seqs).
            if hasGaps {
                for s in max(low, floor + 1)...maxSeen where !contains(s) { above.insert(s) }
                compact()
            }
        }
        guard hasGaps else { stuckRounds = 0; return nil }
        if floor > floorBefore { stuckRounds = 0 } else { stuckRounds += 1 }
        guard stuckRounds < Self.maxStuckRounds else {
            // The scanner can't give these back (lost log, older firmware). Stop asking.
            for s in (floor + 1)...maxSeen where !contains(s) { above.insert(s) }
            compact()
            stuckRounds = 0
            return nil
        }
        return beginReplay()
    }

    // MARK: Sidecar (survives iOS closing the app mid-run)

    /// One line per accepted seq, `#<scanner session>` when the seq space restarts.
    static func line(seq: Int) -> String { "\(seq)\n" }
    static func sessionLine(_ session: String) -> String { "#\(session)\n" }

    /// Rebuilds the tracker from the sidecar's text: the seqs after the last
    /// `#session` line, and that session (nil if none was written).
    static func load(_ text: String) -> (tracker: SeqTracker, scannerSession: String?) {
        var t = SeqTracker()
        var session: String?
        for l in text.split(separator: "\n") {
            if l.hasPrefix("#") {
                t = SeqTracker()
                session = String(l.dropFirst())
            } else if let n = Int(l) {
                t.insert(n)
            }
        }
        return (t, session)
    }
}
