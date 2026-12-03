package com.warwalking.app.service

import android.content.Context
import com.warwalking.app.scanner.SeqSidecar
import com.warwalking.app.scanner.SeqTracker
import com.warwalking.app.training.TrackPoint
import java.io.File
import java.io.FileOutputStream

/**
 * The walk in progress, on disk, so a walk survives Android killing the
 * service (or the whole process) mid-walk: the service is sticky and, when
 * restarted (or when the app is next opened), picks the walk back up instead
 * of leaving its CSV orphaned. Mirrors the iOS ActiveRunMarker:
 *
 * - marker: session name, start time, CSV path (plain prefs; no locations);
 * - `<start>.track`: the GPS track so far (one point per line);
 * - `<start>.strack`: the Pi scanner's own GPS track (its `status` fixes);
 * - `sim` flag: a simulated scanner was seen (the walk is test data);
 * - `<session>.seqs`: every scanner seq accepted (NOTES.md "Resume").
 *
 * The marker is cleared as soon as the walk is saved, and a walk whose row is
 * already in the database is never resurrected (kill during the save).
 */
data class ActiveWalk(val session: String, val startMs: Long, val csvPath: String?)

object ActiveWalkStore {
    private const val PREFS = "active_walk"
    /** Older than this: not a walk anyone is still on. */
    const val MAX_AGE_MS = 12L * 60 * 60 * 1000

    private fun prefs(c: Context) = c.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun dir(c: Context) = File(c.applicationContext.filesDir, "active").apply { mkdirs() }

    fun save(c: Context, w: ActiveWalk) {
        prefs(c).edit().putString("session", w.session).putLong("start", w.startMs).putString("csv", w.csvPath).commit()
    }

    fun load(c: Context): ActiveWalk? {
        val p = prefs(c)
        val s = p.getString("session", null) ?: return null
        return ActiveWalk(s, p.getLong("start", 0L), p.getString("csv", null))
    }

    fun clear(c: Context) {
        val w = load(c)
        prefs(c).edit().clear().commit()
        if (w != null) {
            trackFile(c, w.startMs).delete()
            scannerTrackFile(c, w.startMs).delete()
            seqFile(c, w.session).delete()
        }
    }

    fun isFresh(w: ActiveWalk, nowMs: Long = System.currentTimeMillis()) = nowMs - w.startMs in 0..MAX_AGE_MS

    fun trackFile(c: Context, startMs: Long) = File(dir(c), "$startMs.track")
    fun scannerTrackFile(c: Context, startMs: Long) = File(dir(c), "$startMs.strack")

    /** Remembered as soon as it is seen, so a restarted walk stays simulated. */
    fun setSimulated(c: Context) { prefs(c).edit().putBoolean("sim", true).commit() }
    fun isSimulated(c: Context): Boolean = prefs(c).getBoolean("sim", false)
    /** A fresh walk starts real. */
    fun clearSimulated(c: Context) { prefs(c).edit().remove("sim").commit() }
    fun seqFile(c: Context, session: String) = File(dir(c), "$session.seqs")

    fun encode(p: TrackPoint) = "${p.timeMs},${p.lat},${p.lon},${p.alt ?: ""}"
    fun decode(line: String): TrackPoint? {
        val f = line.split(',')
        if (f.size < 3) return null
        return TrackPoint(
            timeMs = f[0].toLongOrNull() ?: return null,
            lat = f[1].toDoubleOrNull() ?: return null,
            lon = f[2].toDoubleOrNull() ?: return null,
            alt = f.getOrNull(3)?.toDoubleOrNull(),
        )
    }

    fun loadTrack(c: Context, startMs: Long): List<TrackPoint> =
        runCatching { trackFile(c, startMs).readLines().mapNotNull(::decode) }.getOrDefault(emptyList())

    fun loadScannerTrack(c: Context, startMs: Long): List<TrackPoint> =
        runCatching { scannerTrackFile(c, startMs).readLines().mapNotNull(::decode) }.getOrDefault(emptyList())

    fun loadSeqs(c: Context, session: String): Pair<SeqTracker, String?>? =
        seqFile(c, session).takeIf { it.exists() }?.let { f -> runCatching { SeqTracker.load(f.readText()) }.getOrNull() }

    /** Appends lines to a sidecar file (truncated first unless [append]). */
    class Appender(file: File, append: Boolean) : SeqSidecar {
        private val out: FileOutputStream? = runCatching { FileOutputStream(file, append) }.getOrNull()
        @Synchronized override fun write(text: String) { runCatching { out?.write(text.toByteArray()) } }
        fun line(text: String) = write(text + "\n")
        @Synchronized fun close() { runCatching { out?.close() } }
    }
}

/**
 * Which phone fix to geotag with. GPS and the network provider report through
 * separate listeners; a coarse network fix must not replace a fresh GPS fix.
 * Pure rule, unit tested.
 */
object PhoneFixChooser {
    /** How long a GPS fix stays preferred over network fixes (standing still, GPS quiet). */
    const val GPS_HOLD_MS = 60_000L
    /** A network fix must be this much newer than the GPS fix (and more accurate) to win. */
    const val NETWORK_NEWER_MS = 10_000L

    data class Candidate(val timeMs: Long, val accuracyM: Float?, val isGps: Boolean)

    /** True if [new] should replace [current] as the geotagging fix. */
    fun replaces(current: Candidate?, new: Candidate): Boolean {
        if (current == null) return true
        if (new.isGps) return !current.isGps || new.timeMs >= current.timeMs
        if (!current.isGps) return new.timeMs >= current.timeMs
        val newer = new.timeMs - current.timeMs
        if (newer > GPS_HOLD_MS) return true
        val moreAccurate = new.accuracyM != null && (current.accuracyM == null || new.accuracyM < current.accuracyM)
        return newer > NETWORK_NEWER_MS && moreAccurate
    }
}
