package com.warwalking.app.service

import android.content.Context
import android.util.Log
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.storage.RunLog
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

/**
 * One-time repair for walks saved before simulated detection existed: a walk
 * with simulated == null that still has its CSV is checked once
 * ([SimulatedWalk.csvLooksSimulated]) and set to true or false, so it is never
 * checked again. Idempotent; runs at app start and is awaited before any
 * WiGLE upload so a stand-in walk can't slip out first.
 */
object SimulatedRepair {
    private const val TAG = "SimulatedRepair"
    private val lock = Mutex()
    @Volatile private var done = false

    suspend fun ensure(context: Context) {
        if (done) return
        lock.withLock {
            if (done) return
            runCatching { run(context.applicationContext) }.onFailure { Log.w(TAG, "repair failed", it) }
            done = true
        }
    }

    private suspend fun run(context: Context) = withContext(Dispatchers.IO) {
        val dao = AppDatabase.get(context).walkSessionDao()
        for (walk in dao.getAll()) {
            if (walk.simulated != null) continue
            val file = walk.csvPath?.let(::File)?.takeIf { it.exists() } ?: continue
            val text = runCatching { file.readText() }.getOrNull() ?: continue
            val sim = SimulatedWalk.csvLooksSimulated(text)
            // Re-read so a rename or upload result written meanwhile isn't overwritten.
            val current = dao.getById(walk.id) ?: continue
            dao.update(current.copy(simulated = sim))
            if (sim) {
                RunLog(RunLog.fileFor(context, walk.startTime)).note(
                    "Marked simulated by repair: scan file is from the Mac stand-in (board=${SimulatedWalk.STANDIN_BOARD}) " +
                        "with mostly invented (locally administered) MACs. It will never be uploaded."
                )
            } else {
                RunLog(RunLog.fileFor(context, walk.startTime)).note("Simulated check (repair): real walk")
            }
        }
    }
}
