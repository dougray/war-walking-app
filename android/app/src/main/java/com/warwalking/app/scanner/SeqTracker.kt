package com.warwalking.app.scanner

/**
 * Which event seqs of the current scanner session the phone already has, and
 * what to ask the scanner to `replay` so gaps fill in. Port of the iOS
 * `SeqTracker` (ios/App/Sources/Run/SeqTracker.swift); rules in
 * docs/protocol/NOTES.md "Seqs and replay":
 *
 * - `replay {from: N}` resends logged events with seq > N. The phone asks from
 *   its first gap ([floor]), never from the highest seq it has seen.
 * - A received `status` counts as present (statuses are never logged/replayed).
 * - A replay settles after [STATUSES_TO_SETTLE] statuses arrive behind it. Gaps
 *   inside the range it delivered are unlogged statuses and become present; a
 *   gap below the first replayed row is asked for again.
 * - After [MAX_STUCK_ROUNDS] rounds without progress, the phone stops asking.
 * - seq 0 (`hello`) and negative seqs are not tracked.
 */
class SeqTracker {
    /** Every seq in 1..floor is present. */
    var floor = 0
        private set
    private val above = HashSet<Int>()
    var maxSeen = 0
        private set

    /** An outstanding replay: asked from [from]; lowest logged seq it delivered. */
    data class Replay(val from: Int, val lowestRow: Int? = null, val statusesSince: Int = 0, val rounds: Int = 1)

    var replay: Replay? = null
        private set
    /** Rounds in a row that did not move [floor]. */
    var stuckRounds = 0
        private set

    val hasGaps: Boolean get() = floor < maxSeen
    val firstMissing: Int get() = floor + 1
    val replayFrom: Int get() = floor

    fun contains(seq: Int): Boolean = seq <= floor || seq in above

    /** Records a seq; false when it was already present (replay overlap). */
    fun insert(seq: Int): Boolean {
        if (seq <= 0) return true
        if (contains(seq)) return false
        above += seq
        if (seq > maxSeen) maxSeen = seq
        compact()
        return true
    }

    private fun compact() {
        while (above.remove(floor + 1)) floor++
    }

    fun reset() {
        floor = 0; above.clear(); maxSeen = 0; replay = null; stuckRounds = 0
    }

    /** Call when sending `replay`; returns its `from`. */
    fun beginReplay(): Int {
        val rounds = replay?.rounds ?: 0
        replay = Replay(from = floor, rounds = rounds + 1)
        return floor
    }

    /** A logged event (wifi/ble/mark/ended) arrived, new or duplicate. */
    fun noteRow(seq: Int) {
        val r = replay ?: return
        if (seq <= r.from) return
        replay = r.copy(lowestRow = minOf(r.lowestRow ?: seq, seq))
    }

    /**
     * A status arrived (its seq already inserted). Returns the `from` of a
     * follow-up replay when the outstanding one settled with gaps it can still
     * fill, else null.
     */
    fun noteStatus(): Int? {
        val r = replay ?: return null
        val next = r.copy(statusesSince = r.statusesSince + 1)
        replay = next
        if (next.statusesSince < STATUSES_TO_SETTLE) return null
        return settle()
    }

    /** Ends the outstanding round; see the class comment. */
    fun settle(): Int? {
        val r = replay ?: return null
        replay = null
        val floorBefore = r.from
        val low = r.lowestRow
        if (low != null && hasGaps) {
            for (s in maxOf(low, floor + 1)..maxSeen) if (!contains(s)) above += s
            compact()
        }
        if (!hasGaps) { stuckRounds = 0; return null }
        if (floor > floorBefore) stuckRounds = 0 else stuckRounds++
        if (stuckRounds >= MAX_STUCK_ROUNDS) {
            // The scanner can't give these back (lost log, older firmware). Stop asking.
            for (s in (floor + 1)..maxSeen) if (!contains(s)) above += s
            compact()
            stuckRounds = 0
            return null
        }
        val rounds = r.rounds
        replay = Replay(from = floor, rounds = rounds + 1)
        return floor
    }

    /** A gap well behind the newest seq (a dropped notification, not rows still in flight). */
    val gapWorthReplaying: Boolean get() = hasGaps && maxSeen - firstMissing >= 5

    companion object {
        const val MAX_STUCK_ROUNDS = 4
        const val STATUSES_TO_SETTLE = 3

        /** Sidecar lines: one per accepted seq, `#<scanner session>` when the seq space restarts. */
        fun line(seq: Int) = "$seq\n"
        fun sessionLine(session: String) = "#$session\n"

        /** Rebuilds a tracker from sidecar text: seqs after the last `#session` line, and that session. */
        fun load(text: String): Pair<SeqTracker, String?> {
            var t = SeqTracker()
            var session: String? = null
            for (l in text.lineSequence()) {
                if (l.startsWith("#")) {
                    t = SeqTracker(); session = l.drop(1)
                } else l.trim().toIntOrNull()?.let { t.insert(it) }
            }
            return t to session
        }
    }
}

/** Where accepted seqs are persisted for one walk (so a service restart neither re-requests nor duplicates rows). */
interface SeqSidecar {
    fun write(text: String)
}

/**
 * The phone's side of a walk's scanner session: which session the scanner is
 * on, which seqs we have, and what to send. Pure Kotlin (no BLE), driven by
 * [ScannerLink] and by the fixture tests. Mirrors the iOS RunEngine rules in
 * docs/protocol/NOTES.md "Sessions and rollover":
 *
 * - After `start`, rows are ignored until a `status` or `hello` names our
 *   session; then the seq set resets (late rows of the old session, including
 *   its `ended`, never touch it).
 * - On reconnect: same session -> `replay` from the first gap (seqs reset first
 *   if the drop came before the rollover was confirmed); otherwise `start`.
 * - If the scanner keeps its own session for 10 s after `start`, follow it and
 *   replay it from 0.
 * - A status naming another session mid-walk (scanner rebooted) -> `start` again.
 */
class ScannerSession(
    private val now: () -> Long = System::currentTimeMillis,
) {
    var walk: String? = null
        private set
    var scannerSession: String? = null
        private set
    var seqSession: String? = null
        private set
    var awaiting = false
        private set
    private var awaitingSince = 0L
    val seqs = SeqTracker()
    var sidecar: SeqSidecar? = null

    /** What one incoming event led to. */
    data class Outcome(val deliver: ScannerEvent? = null, val send: List<ScannerCommand> = emptyList())

    /**
     * A walk starts (or resumes after the service was restarted: pass the
     * sidecar's tracker and scanner session). Returns what to send now if
     * linked: a fresh walk sends `start`; a resumed one waits for [onConnected].
     */
    fun beginWalk(session: String, resumed: Pair<SeqTracker, String?>? = null, linked: Boolean): List<ScannerCommand> {
        walk = session
        seqs.reset()
        scannerSession = null; seqSession = null; awaiting = false
        if (resumed != null) {
            val (t, s) = resumed
            for (i in 1..t.maxSeen) if (t.contains(i)) seqs.insert(i)
            scannerSession = s; seqSession = s
            return if (linked) onConnected(null, forceReplayIfSession = s) else emptyList()
        }
        return if (linked) listOf(start()) else emptyList()
    }

    fun endWalk() {
        walk = null; scannerSession = null; seqSession = null; awaiting = false
        seqs.reset()
        sidecar = null
    }

    private fun start(): ScannerCommand {
        val w = walk!!
        scannerSession = w
        awaiting = true
        awaitingSince = now()
        return ScannerCommand.Start(w)
    }

    private fun resetSeqs(session: String) {
        seqs.reset()
        seqSession = session
        sidecar?.write(SeqTracker.sessionLine(session))
    }

    private fun accept(seq: Int): Boolean {
        if (!seqs.insert(seq)) return false
        if (seq > 0) sidecar?.write(SeqTracker.line(seq))
        return true
    }

    private fun requestReplay(): ScannerCommand = ScannerCommand.Replay(seqs.beginReplay())

    /** Called on every (re)connection once events are subscribed, with the `info` hello's session. */
    fun onConnected(helloSession: String?, forceReplayIfSession: String? = null): List<ScannerCommand> {
        val w = walk ?: return emptyList()
        val hs = helloSession ?: forceReplayIfSession
        if (hs == null || (hs != w && hs != scannerSession)) return listOf(start())
        // Same session survived the drop: ask for what we missed. If the drop
        // came before the rollover was confirmed, the seqs seen so far belong
        // to the scanner's old session: start over from 0.
        if (awaiting || seqSession != hs) resetSeqs(hs)
        scannerSession = hs
        awaiting = false
        return listOf(requestReplay())
    }

    fun onEvent(event: ScannerEvent): Outcome {
        if (walk == null) return Outcome()
        // Until a session is agreed (a `start` sent, or a hello on reconnect)
        // we can't tell whose seqs these are.
        if (scannerSession == null && !awaiting) return Outcome()
        when (event) {
            is ScannerEvent.Hello -> {
                if (event.session != null && event.session == walk && awaiting) {
                    awaiting = false
                    scannerSession = event.session
                    resetSeqs(event.session)
                }
                return Outcome()
            }
            is ScannerEvent.Status -> {
                val sess = event.session
                if (awaiting) {
                    if (sess != null && sess == walk) {
                        awaiting = false
                        resetSeqs(sess)
                    } else if (now() - awaitingSince > FOLLOW_AFTER_MS && sess != null) {
                        // The scanner keeps its own session (ignored `start`): follow it
                        // rather than dropping its rows for the whole walk.
                        scannerSession = sess
                        awaiting = false
                        resetSeqs(sess)
                        accept(event.seq)
                        return Outcome(event, listOf(requestReplay()))
                    }
                } else if (sess != null && sess != scannerSession) {
                    // The scanner left our session (e.g. it rebooted): roll it back onto ours.
                    return Outcome(event, listOf(start()))
                }
                if (!awaiting) {
                    accept(event.seq)
                    seqs.noteStatus()?.let { return Outcome(event, listOf(ScannerCommand.Replay(it))) }
                }
                return Outcome(event)
            }
            is ScannerEvent.Ended -> {
                // `ended` closes a session. Only one naming the session we are
                // tracking is in our seq space; the boot session's `ended` (sent
                // right after our `start`) must never touch the seq set.
                if (awaiting || event.session == null || event.session != scannerSession) return Outcome()
                seqs.noteRow(event.seq)
                accept(event.seq)
                return Outcome()
            }
            else -> {
                if (awaiting) return Outcome()
                seqs.noteRow(event.seq)
                if (!accept(event.seq)) return Outcome()
                return if (event is ScannerEvent.Unknown) Outcome() else Outcome(event)
            }
        }
    }

    /** Once a minute while linked: a gap that no replay is filling is asked for. */
    fun onMinute(): List<ScannerCommand> {
        if (walk == null || awaiting || scannerSession == null) return emptyList()
        if (seqs.replay != null || !seqs.gapWorthReplaying) return emptyList()
        return listOf(requestReplay())
    }

    companion object {
        const val FOLLOW_AFTER_MS = 10_000L
    }
}
