package com.warwalking.app.storage

import android.content.Context
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.map.SightingStore
import com.warwalking.app.service.ActiveWalkStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * "Delete walk" (History > walk): removes the walk's Room row and every file
 * this phone keeps for it - the WigleWifi CSV, the map sightings, the run log
 * and any leftover active-walk track sidecars. Anything already on WiGLE or
 * Strava stays there. History, Profile and streaks observe Room, so they
 * refresh on their own.
 */
object WalkDeleter {
    /** Every local file that belongs to [walk] (some may not exist). */
    fun filesFor(context: Context, walk: WalkSessionEntity): List<File> {
        val runLog = RunLog.fileFor(context, walk.startTime)
        return listOfNotNull(
            walk.csvPath?.let(::File),
            SightingStore.fileFor(context, walk.startTime),
            runLog,
            File(runLog.path + ".tmp"),
            ActiveWalkStore.trackFile(context, walk.startTime),
            ActiveWalkStore.scannerTrackFile(context, walk.startTime),
        )
    }

    suspend fun delete(context: Context, walk: WalkSessionEntity) = withContext(Dispatchers.IO) {
        val app = context.applicationContext
        AppDatabase.get(app).walkSessionDao().delete(walk)
        filesFor(app, walk).forEach { runCatching { it.delete() } }
    }
}
