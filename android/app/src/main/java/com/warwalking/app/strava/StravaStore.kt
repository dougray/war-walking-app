package com.warwalking.app.strava

import android.content.Context
import android.content.SharedPreferences
import com.warwalking.app.SecurePrefs
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class StravaState(
    val hasApp: Boolean = false,
    val connected: Boolean = false,
    val athlete: String? = null,
    val sportType: String = "Walk",
)

/**
 * Bring-your-own Strava API app: the user's own client id + secret and the
 * OAuth tokens, in EncryptedSharedPreferences (same pattern as
 * WigleCredentialStore). Nothing here ever leaves the phone except to strava.com.
 */
object StravaStore {
    private const val FILE = "strava_credentials"
    private const val KEY_CLIENT_ID = "client_id"
    private const val KEY_CLIENT_SECRET = "client_secret"
    private const val KEY_ACCESS = "access_token"
    private const val KEY_REFRESH = "refresh_token"
    private const val KEY_EXPIRES_AT = "expires_at"
    private const val KEY_ATHLETE = "athlete"
    private const val KEY_STATE = "oauth_state"
    private const val KEY_SPORT = "sport_type"

    @Volatile private var cached: SharedPreferences? = null
    private val _state = MutableStateFlow(StravaState())
    @Volatile private var loaded = false

    private fun prefs(context: Context): SharedPreferences =
        cached ?: synchronized(this) {
            cached ?: SecurePrefs.open(context, FILE).also { cached = it }
        }

    fun state(context: Context): StateFlow<StravaState> {
        if (!loaded) refresh(context)
        return _state.asStateFlow()
    }

    private fun refresh(context: Context) {
        val p = prefs(context)
        loaded = true
        _state.value = StravaState(
            hasApp = !p.getString(KEY_CLIENT_ID, null).isNullOrBlank() && !p.getString(KEY_CLIENT_SECRET, null).isNullOrBlank(),
            connected = !p.getString(KEY_REFRESH, null).isNullOrBlank(),
            athlete = p.getString(KEY_ATHLETE, null),
            sportType = p.getString(KEY_SPORT, null) ?: "Walk",
        )
    }

    fun clientId(context: Context): String? = prefs(context).getString(KEY_CLIENT_ID, null)
    fun clientSecret(context: Context): String? = prefs(context).getString(KEY_CLIENT_SECRET, null)
    fun accessToken(context: Context): String? = prefs(context).getString(KEY_ACCESS, null)
    fun refreshToken(context: Context): String? = prefs(context).getString(KEY_REFRESH, null)
    fun expiresAt(context: Context): Long = prefs(context).getLong(KEY_EXPIRES_AT, 0L)
    fun isConnected(context: Context): Boolean = !refreshToken(context).isNullOrBlank()
    fun sportType(context: Context): String = prefs(context).getString(KEY_SPORT, null) ?: "Walk"

    fun saveApp(context: Context, clientId: String, clientSecret: String) {
        val p = prefs(context)
        val changed = p.getString(KEY_CLIENT_ID, null) != clientId
        p.edit().putString(KEY_CLIENT_ID, clientId.trim()).putString(KEY_CLIENT_SECRET, clientSecret.trim()).apply {
            // Tokens belong to the old app; a new client id needs a fresh connect.
            if (changed) remove(KEY_ACCESS).remove(KEY_REFRESH).remove(KEY_EXPIRES_AT).remove(KEY_ATHLETE)
        }.apply()
        refresh(context)
    }

    fun saveSportType(context: Context, sport: String) {
        prefs(context).edit().putString(KEY_SPORT, sport).apply()
        refresh(context)
    }

    fun saveTokens(context: Context, access: String, refresh: String, expiresAt: Long, athlete: String?) {
        prefs(context).edit()
            .putString(KEY_ACCESS, access)
            .putString(KEY_REFRESH, refresh)
            .putLong(KEY_EXPIRES_AT, expiresAt)
            .apply { if (athlete != null) putString(KEY_ATHLETE, athlete) }
            .apply()
        refresh(context)
    }

    fun newOauthState(context: Context): String {
        val state = java.util.UUID.randomUUID().toString()
        prefs(context).edit().putString(KEY_STATE, state).apply()
        return state
    }

    fun consumeOauthState(context: Context): String? {
        val p = prefs(context)
        return p.getString(KEY_STATE, null).also { p.edit().remove(KEY_STATE).apply() }
    }

    fun clearTokens(context: Context) {
        prefs(context).edit().remove(KEY_ACCESS).remove(KEY_REFRESH).remove(KEY_EXPIRES_AT).remove(KEY_ATHLETE).apply()
        refresh(context)
    }

    fun clearAll(context: Context) {
        prefs(context).edit().clear().apply()
        refresh(context)
    }
}
