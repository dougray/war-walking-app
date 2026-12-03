package com.warwalking.app.network

import android.content.Context
import com.warwalking.app.WigleCredentialStore
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.strava.StravaUploader

/**
 * WiGLE processes uploads in the background, so "new to WiGLE" is only known
 * later. This checks the user's transaction log for recent walks still
 * missing the number, stores it, and updates that walk's Strava description.
 */
object WigleFollowUp {
    private const val LOOKBACK_MS = 14L * 24 * 60 * 60 * 1000

    suspend fun run(context: Context) {
        val appContext = context.applicationContext
        val name = WigleCredentialStore.getApiName(appContext) ?: return
        val token = WigleCredentialStore.getApiToken(appContext) ?: return
        val dao = AppDatabase.get(appContext).walkSessionDao()
        val cutoff = System.currentTimeMillis() - LOOKBACK_MS
        val pending = dao.getAll().filter {
            it.newToWigle == null && it.endTime > cutoff && it.wigleTransId != null && it.wigleTransId != "UPLOADED"
        }
        if (pending.isEmpty()) return
        val log = WigleRepository().fetchTransactions(name, token).getOrNull()?.results ?: return
        for (session in pending) {
            val t = log.firstOrNull { it.transid == session.wigleTransId } ?: continue
            if ((t.percentDone ?: 0) < 100) continue
            val updated = session.copy(newToWigle = (t.discoveredGps ?: 0) + (t.btDiscoveredGps ?: 0))
            dao.update(updated)
            StravaUploader(appContext).refreshDescription(updated)
        }
    }
}
