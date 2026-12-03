package com.warwalking.app.network

import android.content.Context
import com.warwalking.app.WigleCredentialStore
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.isSimulated
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.storage.RunLog
import java.io.File

/** What happened when a walk's scan file was offered to WiGLE. */
sealed class UploadOutcome {
    data class Uploaded(val session: WalkSessionEntity) : UploadOutcome()
    data object NoCredentials : UploadOutcome()
    data object NoScanFile : UploadOutcome()
    /** Settings > WiGLE "Upload on Wi-Fi only" is on and the phone isn't on Wi-Fi; nothing changed. */
    data object WaitingForWifi : UploadOutcome()
    data class Failed(val message: String) : UploadOutcome()
    /** Recorded with a simulated scanner: test data is never sent to WiGLE. */
    data object Simulated : UploadOutcome()
}

/**
 * Uploads one saved walk's WigleWifi CSV. Shared by the service (right after
 * a walk) and History's "Upload to WiGLE" retry, so both follow the same
 * rule: the CSV is deleted only after WiGLE accepts it; on failure it stays
 * and the reason is stored on the row.
 */
class WalkUploader(
    private val context: Context,
    private val repository: WigleRepository = WigleRepository(),
) {
    private val dao get() = AppDatabase.get(context).walkSessionDao()

    /**
     * [userAsked]: the user tapped Upload/Retry/Upload all, which ignores the
     * Wi-Fi-only setting (that setting only holds back automatic uploads).
     */
    suspend fun upload(session: WalkSessionEntity, userAsked: Boolean = false): UploadOutcome {
        // Checked first, on every path (auto, Upload all, Retry, History): invented networks never reach WiGLE.
        if (session.isSimulated) return UploadOutcome.Simulated
        // Walks saved before simulated detection get checked once first (see SimulatedRepair).
        com.warwalking.app.service.SimulatedRepair.ensure(context)
        if (dao.getById(session.id)?.isSimulated == true) return UploadOutcome.Simulated
        if (!UploadTracker.begin(session.id)) return UploadOutcome.Failed("Already uploading.")
        try {
            val outcome = uploadInner(session, userAsked)
            val log = RunLog(RunLog.fileFor(context, session.startTime))
            when (outcome) {
                is UploadOutcome.Uploaded -> log.note("WiGLE upload accepted (transaction ${outcome.session.wigleTransId})")
                is UploadOutcome.Failed -> log.note("WiGLE upload failed: ${outcome.message}")
                UploadOutcome.NoCredentials -> log.note("WiGLE upload waiting: no WiGLE API key yet")
                UploadOutcome.NoScanFile -> log.note("WiGLE upload impossible: scan file missing")
                UploadOutcome.WaitingForWifi -> log.note("WiGLE upload waiting for Wi-Fi")
                UploadOutcome.Simulated -> Unit
            }
            return outcome
        } finally {
            UploadTracker.end(session.id)
        }
    }

    private fun onUnmeteredNetwork(): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? android.net.ConnectivityManager ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    private suspend fun accepted(session: WalkSessionEntity, file: File, transId: String): UploadOutcome {
        val updated = session.copy(wigleTransId = transId, csvPath = null, syncError = null)
        dao.update(updated)
        file.delete()
        return UploadOutcome.Uploaded(updated)
    }

    private suspend fun uploadInner(session: WalkSessionEntity, userAsked: Boolean): UploadOutcome {
        val file = session.csvPath?.let(::File)?.takeIf { it.exists() }
            ?: return UploadOutcome.NoScanFile
        val apiName = WigleCredentialStore.getApiName(context)
        val apiToken = WigleCredentialStore.getApiToken(context)
        if (apiName.isNullOrBlank() || apiToken.isNullOrBlank()) return UploadOutcome.NoCredentials
        if (!userAsked && MapPrefs.settings(context).value.wifiOnlyUploads && !onUnmeteredNetwork()) {
            return UploadOutcome.WaitingForWifi
        }

        // An earlier attempt failed (often a timeout): WiGLE may already have
        // this file. Look in the upload log before sending it again.
        if (session.syncError != null) {
            val earlier = repository.fetchTransactions(apiName, apiToken).getOrNull()?.transidForFile(file.name)
            if (earlier != null) return accepted(session, file, earlier)
        }

        // A 2xx is not enough: WiGLE can answer success:false (or no
        // transaction id). Then the file stays and the message is shown.
        return repository.uploadSessionFile(apiName, apiToken, file).mapCatching { acceptedTransId(it).getOrThrow() }.fold(
            onSuccess = { transId -> accepted(session, file, transId) },
            onFailure = { error ->
                val message = friendlyWigleMessage(error)
                dao.update(session.copy(syncError = message))
                UploadOutcome.Failed(message)
            }
        )
    }
}
