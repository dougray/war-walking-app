import Foundation

/// Keeps the `streets` command small enough for one protocol line.
///
/// Receivers drop any line over 64 KB (LineAssembler / the Pi's Reassembler),
/// and at the 250 + 250 street cap a full-precision message reached ~76 KB.
/// The phone sends ONE `streets` message (it replaces the scanner's previous
/// set) of at most `maxBytes` encoded: coordinates rounded to 5 decimals
/// (~1 m, plenty for a 122x250 e-ink map) and, if still too big, the farthest
/// streets dropped (lines arrive nearest first). See docs/protocol/NOTES.md.
enum StreetsBudget {
    static let maxBytes = 32 * 1024

    static func round(_ p: LatLonPair) -> LatLonPair {
        p.map { ($0 * 100_000).rounded() / 100_000 }
    }

    static func encodedSize(scanned: [Polyline], fresh: [Polyline]) -> Int {
        ((try? ProtocolJSON.encode(ScannerCommand.streets(scanned: scanned, fresh: fresh)))?.count ?? Int.max) + 1
    }

    static func fit(scanned: [Polyline], fresh: [Polyline], maxBytes: Int = maxBytes) -> (scanned: [Polyline], fresh: [Polyline]) {
        var s = scanned.map { $0.map(round) }
        var f = fresh.map { $0.map(round) }
        for _ in 0..<12 {
            let size = encodedSize(scanned: s, fresh: f)
            if size <= maxBytes { return (s, f) }
            let ratio = Double(maxBytes) / Double(size) * 0.92
            let ns = min(s.count - (s.isEmpty ? 0 : 1), Int(Double(s.count) * ratio))
            let nf = min(f.count - (f.isEmpty ? 0 : 1), Int(Double(f.count) * ratio))
            s = Array(s.prefix(max(0, ns)))
            f = Array(f.prefix(max(0, nf)))
        }
        return encodedSize(scanned: s, fresh: f) <= maxBytes ? (s, f) : ([], [])
    }
}
