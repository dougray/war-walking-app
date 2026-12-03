package com.warwalking.app.data

import androidx.room.Entity
import androidx.room.PrimaryKey

/**
 * A completed walk, stored entirely on-device. This is the whole "database"
 * now that there's no backend - steps/APs/points/streaks all live here
 * instead of a hosted Postgres table.
 */
@Entity(tableName = "walk_sessions")
data class WalkSessionEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val startTime: Long, // epoch millis
    val endTime: Long,
    val stepsCounted: Int,
    val apDiscovered: Int,
    val title: String? = null,
    val wigleTransId: String? = null, // null until (if ever) the WiGLE upload succeeds
    val createdAt: Long = System.currentTimeMillis(),
    // "lat,lon;lat,lon;..." - a location breadcrumb sampled during the walk,
    // not the per-AP scan coordinates (those only ever live in the transient
    // WigleWifi CSV). Plain string, not a child table: this is a cheap route
    // sketch, not a real map, so there's nothing here worth a join over.
    val routePoints: String? = null,
    // Added in schema v3 (see AppDatabase.MIGRATION_2_3).
    // Absolute path of this walk's WigleWifi CSV while it is still waiting to be
    // uploaded. The file is only deleted after WiGLE accepts it, so a missing
    // key or failed upload never throws the scan data away.
    val csvPath: String? = null,
    // Human-readable reason the last upload attempt failed, shown on the History card.
    val syncError: String? = null,
    // Where stepsCounted came from: STEP_SOURCE_HEALTH_CONNECT (verified), or
    // STEP_SOURCE_NONE when Health Connect wasn't available. Null on rows saved
    // before v3, which only ever stored Health Connect steps (or 0).
    val stepSource: String? = null,
    // The phone's own step-counter reading for the walk, kept for display only.
    // It is not used for points: the score stays Health Connect-verified (anti-cheat).
    val sensorSteps: Int? = null,
    // Added in schema v4 (see AppDatabase.MIGRATION_3_4).
    // Timestamped GPS track for training analysis: TrackCodec "timeMs,lat,lon[,alt];...".
    val trackPoints: String? = null,
    // Health Connect heart rate during the walk (TrackCodec "timeMs,bpm;..."), if granted.
    val hrSamples: String? = null,
    val distanceM: Double? = null,
    val movingSeconds: Double? = null,
    // Unique transmitters per band (phone + Pi scanner merged).
    val wifi24Count: Int? = null,
    val wifi5Count: Int? = null,
    val wifi6Count: Int? = null,
    val bleCount: Int? = null,
    // Networks never seen on any earlier walk on this phone.
    val newToMe: Int? = null,
    // From WiGLE's transaction log once WiGLE has processed the upload (discoveredGps + btDiscoveredGps).
    val newToWigle: Int? = null,
    val usedScanner: Boolean? = null,
    // Strava (bring-your-own API app): upload id while processing, activity id once done.
    val stravaUploadId: String? = null,
    val stravaActivityId: String? = null,
    val stravaError: String? = null,
    // Added in schema v5 (see AppDatabase.MIGRATION_4_5). True when a simulated
    // scanner (hello "sim": true, the Mac stand-in's "Simulate walk") was
    // connected at any point: never uploaded to WiGLE or Strava, never counted
    // in streaks, points, coverage or new-to-me. Null/false on real walks.
    val simulated: Boolean? = null,
)

/** Test data from a simulated scanner (see [WalkSessionEntity.simulated]). */
val WalkSessionEntity.isSimulated: Boolean get() = simulated == true

/** Only real walks: what streaks, points, coverage and training count. */
fun List<WalkSessionEntity>.realWalks(): List<WalkSessionEntity> = filterNot { it.isSimulated }

const val STEP_SOURCE_HEALTH_CONNECT = "HEALTH_CONNECT"
const val STEP_SOURCE_NONE = "NONE"

/** True when stepsCounted is a Health Connect-verified figure. */
val WalkSessionEntity.stepsVerified: Boolean
    get() = when (stepSource) {
        STEP_SOURCE_HEALTH_CONNECT -> true
        null -> stepsCounted > 0 // pre-v3 rows: only Health Connect ever wrote a nonzero count
        else -> false
    }

val WalkSessionEntity.pointsEarned: Long
    get() = if (isSimulated) 0L else stepsCounted.toLong() * apDiscovered.toLong()

fun encodeRoutePoints(points: List<Pair<Double, Double>>): String? =
    points.takeIf { it.isNotEmpty() }?.joinToString(";") { "${it.first},${it.second}" }

fun WalkSessionEntity.decodeRoutePoints(): List<Pair<Double, Double>> =
    routePoints?.split(";")?.mapNotNull { pair ->
        val parts = pair.split(",")
        val lat = parts.getOrNull(0)?.toDoubleOrNull()
        val lon = parts.getOrNull(1)?.toDoubleOrNull()
        if (lat != null && lon != null) lat to lon else null
    } ?: emptyList()
