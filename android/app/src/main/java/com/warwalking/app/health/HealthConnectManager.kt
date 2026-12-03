package com.warwalking.app.health

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import java.time.Instant

/**
 * Read-only Health Connect access, queried once per walk. This is the
 * anti-cheat backstop for the Exploration Index - the live step count shown
 * during a walk comes from the cheap on-device sensor instead (see
 * WarWalkingService), so this class is only ever called at session end.
 */
class HealthConnectManager(private val context: Context) {

    val isAvailable: Boolean
        get() = HealthConnectClient.getSdkStatus(context) == HealthConnectClient.SDK_AVAILABLE

    // Lazily created - only ever touched after isAvailable is confirmed true.
    val client: HealthConnectClient by lazy { HealthConnectClient.getOrCreate(context) }

    val requiredPermissions = setOf(HealthPermission.getReadPermission(StepsRecord::class))

    /** Optional: heart rate for training analysis (zones, TRIMP). Never gates a walk or its points. */
    val heartRatePermission = HealthPermission.getReadPermission(HeartRateRecord::class)

    /** What the app asks for in one sheet: steps (anti-cheat) plus optional heart rate. */
    val requestedPermissions = requiredPermissions + heartRatePermission

    suspend fun hasPermissions(): Boolean {
        if (!isAvailable) return false
        val granted = client.permissionController.getGrantedPermissions()
        return granted.containsAll(requiredPermissions)
    }

    suspend fun hasHeartRatePermission(): Boolean {
        if (!isAvailable) return false
        return runCatching { heartRatePermission in client.permissionController.getGrantedPermissions() }.getOrDefault(false)
    }

    /** Heart-rate samples (from a watch/strap synced to Health Connect) in the walk window; empty if none or not granted. */
    suspend fun fetchHeartRate(startTime: Instant, endTime: Instant): List<com.warwalking.app.training.HrSample> {
        if (!hasHeartRatePermission()) return emptyList()
        return try {
            val request = ReadRecordsRequest(
                recordType = HeartRateRecord::class,
                timeRangeFilter = TimeRangeFilter.between(startTime, endTime)
            )
            client.readRecords(request).records.flatMap { r ->
                r.samples.map { com.warwalking.app.training.HrSample(it.time.toEpochMilli(), it.beatsPerMinute.toInt()) }
            }.sortedBy { it.timeMs }
        } catch (e: Exception) {
            e.printStackTrace()
            emptyList()
        }
    }

    /**
     * Sums verified step records for the exact walk window. Returns 0 if Health
     * Connect isn't installed/available or permission hasn't been granted -
     * callers should gate on [hasPermissions] before relying on a nonzero result.
     */
    suspend fun fetchStepsDelta(startTime: Instant, endTime: Instant): Long {
        if (!isAvailable) return 0L

        return try {
            val request = ReadRecordsRequest(
                recordType = StepsRecord::class,
                timeRangeFilter = TimeRangeFilter.between(startTime, endTime)
            )
            client.readRecords(request).records.sumOf { it.count }
        } catch (e: Exception) {
            e.printStackTrace()
            0L
        }
    }
}
