package com.warwalking.app.scanner

/**
 * Keeps the `streets` command to one line of at most [MAX_BYTES] (32 KB),
 * well under the 64 KB every receiver accepts (docs/protocol/NOTES.md "Line
 * size"). Mirrors ios/App/Sources/Routes/StreetsBudget.swift: coordinates are
 * rounded to 5 decimals (~1 m; [ScannerCommand.Streets] does that), lines must
 * arrive nearest first, and if the message is still too big the farthest are
 * dropped. One message, since `streets` replaces the scanner's whole set.
 */
object StreetsBudget {
    const val MAX_BYTES = 32 * 1024

    private typealias Line = List<Pair<Double, Double>>

    /** Encoded size in bytes, counting the '\n'. */
    fun encodedSize(scanned: List<Line>, fresh: List<Line>): Int =
        ScannerCommand.Streets(scanned, fresh).toJson().toByteArray(Charsets.UTF_8).size + 1

    fun fit(scanned: List<Line>, fresh: List<Line>, maxBytes: Int = MAX_BYTES): ScannerCommand.Streets {
        var s = scanned
        var f = fresh
        repeat(12) {
            val size = encodedSize(s, f)
            if (size <= maxBytes) return ScannerCommand.Streets(s, f)
            val ratio = maxBytes.toDouble() / size * 0.92
            val ns = minOf(s.size - if (s.isEmpty()) 0 else 1, (s.size * ratio).toInt())
            val nf = minOf(f.size - if (f.isEmpty()) 0 else 1, (f.size * ratio).toInt())
            s = s.take(maxOf(0, ns))
            f = f.take(maxOf(0, nf))
        }
        return if (encodedSize(s, f) <= maxBytes) ScannerCommand.Streets(s, f) else ScannerCommand.Streets(emptyList(), emptyList())
    }
}
