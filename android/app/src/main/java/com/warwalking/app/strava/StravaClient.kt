package com.warwalking.app.strava

import android.content.Context
import android.net.Uri
import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import com.warwalking.app.BuildConfig
import okhttp3.Credentials
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Strava API, checked against developers.strava.com (Nov 2026):
 * - Authorize (mobile): https://www.strava.com/oauth/mobile/authorize
 *   client_id, redirect_uri (must be within the app's Authorization Callback
 *   Domain; "localhost" is white-listed), response_type=code, approval_prompt, scope, state.
 * - Token: POST https://www.strava.com/oauth/token, grant_type=authorization_code
 *   (client_id, client_secret, code) or grant_type=refresh_token (refresh_token).
 *   Access tokens last 6 h; the refresh token may change on every refresh.
 * - Upload: POST https://www.strava.com/api/v3/uploads (multipart: file, data_type=gpx,
 *   name, description, external_id, sport_type), scope activity:write.
 *   Poll GET /api/v3/uploads/{id} (>= 1 s apart) until activity_id or error.
 * - Revoke: POST https://www.strava.com/oauth/revoke (Basic client_id:client_secret, token).
 */
object StravaApi {
    const val REDIRECT_URI = "warwalker://localhost/strava"
    const val SCOPE = "read,activity:write"
    private const val AUTHORIZE = "https://www.strava.com/oauth/mobile/authorize"
    private const val TOKEN = "https://www.strava.com/oauth/token"
    private const val REVOKE = "https://www.strava.com/oauth/revoke"
    private const val API = "https://www.strava.com/api/v3"

    private val gson = Gson()
    private val http: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .addInterceptor { chain ->
                chain.proceed(chain.request().newBuilder().header("User-Agent", "WarWalker-Android/${BuildConfig.VERSION_NAME}").build())
            }
            .build()
    }

    fun authorizeUri(clientId: String, state: String): Uri = Uri.parse(AUTHORIZE).buildUpon()
        .appendQueryParameter("client_id", clientId)
        .appendQueryParameter("redirect_uri", REDIRECT_URI)
        .appendQueryParameter("response_type", "code")
        .appendQueryParameter("approval_prompt", "auto")
        .appendQueryParameter("scope", SCOPE)
        .appendQueryParameter("state", state)
        .build()

    data class Athlete(val id: Long = 0, val firstname: String? = null, val lastname: String? = null)
    data class TokenResponse(
        @SerializedName("access_token") val accessToken: String? = null,
        @SerializedName("refresh_token") val refreshToken: String? = null,
        @SerializedName("expires_at") val expiresAt: Long = 0,
        val athlete: Athlete? = null,
    )
    data class UploadResponse(
        val id: Long? = null,
        @SerializedName("id_str") val idStr: String? = null,
        @SerializedName("external_id") val externalId: String? = null,
        val error: String? = null,
        val status: String? = null,
        @SerializedName("activity_id") val activityId: Long? = null,
    )

    class HttpError(val code: Int, val body: String?) : IOException("Strava HTTP $code")

    private inline fun <reified T> call(request: Request): T {
        http.newCall(request).execute().use { r ->
            val body = r.body?.string()
            if (!r.isSuccessful) throw HttpError(r.code, body)
            return gson.fromJson(body, T::class.java)
        }
    }

    fun exchangeCode(clientId: String, secret: String, code: String): TokenResponse = call(
        Request.Builder().url(TOKEN).post(
            FormBody.Builder().add("client_id", clientId).add("client_secret", secret)
                .add("code", code).add("grant_type", "authorization_code").build()
        ).build()
    )

    fun refresh(clientId: String, secret: String, refreshToken: String): TokenResponse = call(
        Request.Builder().url(TOKEN).post(
            FormBody.Builder().add("client_id", clientId).add("client_secret", secret)
                .add("grant_type", "refresh_token").add("refresh_token", refreshToken).build()
        ).build()
    )

    fun upload(token: String, gpx: String, fileName: String, name: String, description: String, externalId: String, sportType: String): UploadResponse {
        val body = MultipartBody.Builder().setType(MultipartBody.FORM)
            .addFormDataPart("file", fileName, gpx.toRequestBody("application/gpx+xml".toMediaType()))
            .addFormDataPart("data_type", "gpx")
            .addFormDataPart("name", name)
            .addFormDataPart("description", description)
            .addFormDataPart("external_id", externalId)
            .addFormDataPart("sport_type", sportType)
            .build()
        return call(Request.Builder().url("$API/uploads").header("Authorization", "Bearer $token").post(body).build())
    }

    fun uploadStatus(token: String, uploadId: String): UploadResponse =
        call(Request.Builder().url("$API/uploads/$uploadId").header("Authorization", "Bearer $token").get().build())

    fun updateDescription(token: String, activityId: String, description: String) {
        val req = Request.Builder().url("$API/activities/$activityId").header("Authorization", "Bearer $token")
            .put(FormBody.Builder().add("description", description).build()).build()
        http.newCall(req).execute().use { if (!it.isSuccessful) throw HttpError(it.code, it.body?.string()) }
    }

    /** Best effort: tells Strava to drop this app's tokens. */
    fun revoke(clientId: String, secret: String, token: String) {
        val req = Request.Builder().url(REVOKE).header("Authorization", Credentials.basic(clientId, secret))
            .post(FormBody.Builder().add("token", token).add("token_type_hint", "refresh_token").build()).build()
        runCatching { http.newCall(req).execute().close() }
    }
}

/** Keeps a valid access token, refreshing (and storing the possibly-new refresh token) when it's near expiry. */
object StravaAuth {
    fun athleteName(a: StravaApi.Athlete?): String? =
        a?.let { listOfNotNull(it.firstname, it.lastname).joinToString(" ").ifBlank { null } }

    fun completeAuthorization(context: Context, code: String) {
        val id = StravaStore.clientId(context) ?: throw IllegalStateException("No Strava client id")
        val secret = StravaStore.clientSecret(context) ?: throw IllegalStateException("No Strava client secret")
        val t = StravaApi.exchangeCode(id, secret, code)
        StravaStore.saveTokens(context, t.accessToken!!, t.refreshToken!!, t.expiresAt, athleteName(t.athlete))
    }

    fun validToken(context: Context, force: Boolean = false): String {
        val access = StravaStore.accessToken(context)
        val nowS = System.currentTimeMillis() / 1000
        if (!force && access != null && StravaStore.expiresAt(context) - nowS > 300) return access
        val id = StravaStore.clientId(context) ?: throw IllegalStateException("No Strava client id")
        val secret = StravaStore.clientSecret(context) ?: throw IllegalStateException("No Strava client secret")
        val refresh = StravaStore.refreshToken(context) ?: throw IllegalStateException("Strava isn't connected")
        val t = StravaApi.refresh(id, secret, refresh)
        StravaStore.saveTokens(context, t.accessToken!!, t.refreshToken ?: refresh, t.expiresAt, null)
        return t.accessToken
    }
}
