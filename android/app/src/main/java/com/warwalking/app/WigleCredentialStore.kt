package com.warwalking.app

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Encrypted on-device storage for the researcher's real WiGLE API Name/Token.
 * There's no separate WarWalker account anymore - the WiGLE account itself
 * is the identity - so this replaces the old numeric backend user_id store
 * with the actual credentials, which is why it's worth the extra step of
 * EncryptedSharedPreferences instead of plain prefs.
 *
 * Building the MasterKey + EncryptedSharedPreferences does Keystore work, so
 * the instance is created once per process and reused rather than rebuilt on
 * every read (which used to happen during composition on the main thread).
 */
object WigleCredentialStore {
    private const val PREFS_FILE = "wigle_credentials"
    private const val KEY_API_NAME = "api_name"
    private const val KEY_API_TOKEN = "api_token"
    private const val KEY_USERNAME = "username" // cached from the profile check, display only

    @Volatile private var cached: SharedPreferences? = null

    private val _signedIn = MutableStateFlow<Boolean?>(null)

    private fun prefs(context: Context): SharedPreferences =
        cached ?: synchronized(this) {
            cached ?: SecurePrefs.open(context, PREFS_FILE).also { cached = it }
        }

    /** Whether usable credentials are saved; null until first read. */
    fun signedIn(context: Context): StateFlow<Boolean?> {
        if (_signedIn.value == null) _signedIn.value = hasCredentials(context)
        return _signedIn.asStateFlow()
    }

    fun save(context: Context, apiName: String, apiToken: String, username: String?) {
        prefs(context).edit()
            .putString(KEY_API_NAME, apiName)
            .putString(KEY_API_TOKEN, apiToken)
            .putString(KEY_USERNAME, username)
            .apply()
        _signedIn.value = hasCredentials(context)
    }

    fun getApiName(context: Context): String? = prefs(context).getString(KEY_API_NAME, null)

    fun getApiToken(context: Context): String? = prefs(context).getString(KEY_API_TOKEN, null)

    fun getUsername(context: Context): String? = prefs(context).getString(KEY_USERNAME, null)

    fun hasCredentials(context: Context): Boolean =
        !getApiName(context).isNullOrBlank() && !getApiToken(context).isNullOrBlank()

    fun clear(context: Context) {
        prefs(context).edit().clear().apply()
        _signedIn.value = false
    }
}
