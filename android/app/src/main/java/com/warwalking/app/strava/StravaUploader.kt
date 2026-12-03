package com.warwalking.app.strava

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.browser.customtabs.CustomTabsIntent
import androidx.lifecycle.lifecycleScope
import com.warwalking.app.MainActivity
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.isSimulated
import com.warwalking.app.training.TrackCodec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class StravaOutcome(val ok: Boolean, val message: String)

/**
 * Uploads one finished walk to Strava as GPX. Retries network errors, 5xx
 * and 429 with backoff, refreshes the token once on 401, then polls the
 * upload until Strava reports an activity (or an error). Results are stored
 * on the walk so History can show them and retry.
 */
class StravaUploader(context: Context) {
    private val appContext = context.applicationContext
    private val dao get() = AppDatabase.get(appContext).walkSessionDao()

    suspend fun upload(session: WalkSessionEntity): StravaOutcome = withContext(Dispatchers.IO) {
        if (session.isSimulated) return@withContext StravaOutcome(false, "Simulated walks are never sent to Strava.")
        if (!StravaStore.isConnected(appContext)) return@withContext StravaOutcome(false, "Strava isn't connected.")
        if (session.stravaActivityId != null) return@withContext StravaOutcome(true, "Already on Strava.")
        val track = TrackCodec.decodeTrack(session.trackPoints)
        if (track.size < 2) return@withContext StravaOutcome(false, "No GPS track to send to Strava.")

        val name = session.title ?: defaultWalkName(session.startTime)
        val description = StravaText.description(session.apDiscovered, session.newToWigle, session.newToMe)
        val gpx = GpxWriter.write(name, track, TrackCodec.decodeHr(session.hrSamples))
        val externalId = "warwalker-${session.startTime}"
        try {
            var uploadId = session.stravaUploadId
            if (uploadId == null) {
                val r = withRetry { token ->
                    StravaApi.upload(token, gpx, "$externalId.gpx", name, description, externalId, StravaStore.sportType(appContext))
                }
                uploadId = r.idStr ?: r.id?.toString()
                if (r.error != null) return@withContext finish(session, r)
                dao.update(session.copy(stravaUploadId = uploadId, stravaError = null))
            }
            if (uploadId == null) return@withContext record(session, null, "Strava didn't return an upload id.")
            // Mean processing time is under 2 s; poll every 2 s for up to ~30 s.
            repeat(15) {
                delay(2_000)
                val r = withRetry { token -> StravaApi.uploadStatus(token, uploadId) }
                if (r.activityId != null || r.error != null) return@withContext finish(session.copy(stravaUploadId = uploadId), r)
            }
            record(session.copy(stravaUploadId = uploadId), null, "Strava is still processing this walk; check again from History.")
        } catch (e: Exception) {
            record(session, null, friendly(e))
        }
    }

    private suspend fun finish(session: WalkSessionEntity, r: StravaApi.UploadResponse): StravaOutcome {
        val activity = r.activityId?.toString() ?: StravaText.duplicateActivityId(r.error)
        return if (activity != null) {
            record(session, activity, null)
        } else {
            record(session.copy(stravaUploadId = null), null, "Strava rejected the upload: ${r.error?.replace(Regex("<[^>]*>"), "")?.take(160)}")
        }
    }

    private suspend fun record(session: WalkSessionEntity, activityId: String?, error: String?): StravaOutcome {
        val current = dao.getById(session.id) ?: session
        dao.update(current.copy(stravaUploadId = session.stravaUploadId, stravaActivityId = activityId ?: current.stravaActivityId, stravaError = error))
        return if (activityId != null) StravaOutcome(true, "Posted to Strava.") else StravaOutcome(false, error ?: "Strava upload failed.")
    }

    private suspend fun <T> withRetry(block: (String) -> T): T {
        var refreshed = false
        var attempt = 0
        while (true) {
            try {
                return block(StravaAuth.validToken(appContext, force = false))
            } catch (e: StravaApi.HttpError) {
                if (e.code == 401 && !refreshed) {
                    refreshed = true
                    StravaAuth.validToken(appContext, force = true)
                    continue
                }
                if ((e.code == 429 || e.code >= 500) && attempt < 2) { delay(backoff(attempt++)); continue }
                throw e
            } catch (e: IOException) {
                if (attempt < 2) { delay(backoff(attempt++)); continue }
                throw e
            }
        }
    }

    private fun backoff(attempt: Int) = if (attempt == 0) 2_000L else 6_000L

    private fun friendly(e: Exception): String = when {
        e is StravaApi.HttpError && e.code == 401 -> "Strava didn't accept the connection. Reconnect Strava in Settings."
        e is StravaApi.HttpError && e.code == 403 -> "Strava needs the activity:write permission. Reconnect and allow uploads."
        e is StravaApi.HttpError && e.code == 429 -> "Strava's rate limit was hit. Try again later from History."
        e is StravaApi.HttpError -> "Strava upload failed (error ${e.code}). Retry from History."
        e is IOException -> "Couldn't reach Strava. Retry from History."
        else -> e.message ?: "Strava upload failed."
    }

    /** Once WiGLE has counted the walk's new networks, puts them in the Strava description. */
    suspend fun refreshDescription(session: WalkSessionEntity) = withContext(Dispatchers.IO) {
        val activity = session.stravaActivityId ?: return@withContext
        runCatching {
            withRetry { token ->
                StravaApi.updateDescription(token, activity, StravaText.description(session.apDiscovered, session.newToWigle, session.newToMe))
            }
        }
    }
}

object StravaConnect {
    /** Opens Strava's authorize page in a Custom Tab (Strava's app may take over if installed). */
    fun start(context: Context): String? {
        val id = StravaStore.clientId(context) ?: return "Save your Strava client id and secret first."
        val uri = StravaApi.authorizeUri(id, StravaStore.newOauthState(context))
        return runCatching { CustomTabsIntent.Builder().build().launchUrl(context, uri); null }
            .getOrElse { "No browser available to open Strava." }
    }
}

/**
 * Receives warwalker://localhost/strava?state=...&code=...&scope=... after the
 * user approves (or ?error=access_denied), exchanges the code for tokens and
 * returns to the app.
 */
class StravaCallbackActivity : androidx.activity.ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uri = intent?.data
        val expected = StravaStore.consumeOauthState(this)
        val code = uri?.getQueryParameter("code")
        val scope = uri?.getQueryParameter("scope") ?: ""
        lifecycleScope.launch {
            val message = when {
                uri == null -> "Strava sign-in was cancelled."
                uri.getQueryParameter("error") != null -> "Strava access wasn't granted."
                expected == null || uri.getQueryParameter("state") != expected -> "Strava sign-in didn't match this app's request. Try again."
                code == null -> "Strava didn't send an authorization code."
                !scope.contains("activity:write") -> "Strava connected without upload permission. Connect again and leave \"Upload your activities\" ticked."
                else -> withContext(Dispatchers.IO) {
                    runCatching { StravaAuth.completeAuthorization(this@StravaCallbackActivity, code) }
                        .fold({ "Strava connected." }, { "Couldn't finish connecting Strava. Check the client id and secret." })
                }
            }
            Toast.makeText(this@StravaCallbackActivity, message, Toast.LENGTH_LONG).show()
            startActivity(Intent(this@StravaCallbackActivity, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
            finish()
        }
    }
}

/** Default Strava activity name, like "WarWalker walk, Nov 6". */
fun defaultWalkName(startMs: Long): String =
    "WarWalker walk, " + SimpleDateFormat("MMM d", Locale.getDefault()).format(Date(startMs))

