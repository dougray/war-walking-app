package com.warwalking.app

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import java.security.KeyStore

/**
 * Opens an EncryptedSharedPreferences file without ever crashing the app.
 *
 * The file can become unreadable: restored from an old backup or device
 * transfer without its Keystore key (backups are off now, but older installs
 * may already have restored one), or the Keystore entry was wiped. Then the
 * file is deleted (and, if needed, the master key too) and an empty store is
 * returned: the keys are simply asked for again in Settings. If encryption
 * still does not work, the store is held in memory only ([MemoryPrefs]).
 */
object SecurePrefs {
    private const val MASTER_KEY_ALIAS = MasterKey.DEFAULT_MASTER_KEY_ALIAS

    /** Files that were reset this process (Settings can say why the keys are gone). */
    @Volatile var resetFiles: Set<String> = emptySet()
        private set

    private val memory = HashMap<String, SharedPreferences>()

    fun open(context: Context, file: String): SharedPreferences {
        val app = context.applicationContext
        return openWith(
            file,
            create = { create(app, file) },
            deleteFile = { app.deleteSharedPreferences(it) },
            dropMasterKey = {
                KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(MASTER_KEY_ALIAS)
            },
        )
    }

    /** The recovery steps, apart from Android so they can be tested. */
    @Synchronized
    internal fun openWith(
        file: String,
        create: () -> SharedPreferences,
        deleteFile: (String) -> Unit,
        dropMasterKey: () -> Unit,
    ): SharedPreferences {
        memory[file]?.let { return it }
        // Up to 1.1.0 the last resort was an unencrypted file: remove any that was left behind.
        deleteFile("${file}_fallback")
        return runCatching(create).getOrElse {
            resetFiles = resetFiles + file
            deleteFile(file)
            runCatching(create).getOrElse {
                // The master key itself is unusable: drop it and start over.
                runCatching(dropMasterKey)
                deleteFile(file)
                runCatching(create).getOrElse {
                    // Last resort: keys live only until the app closes. Never on disk
                    // unencrypted, and never a crash.
                    MemoryPrefs().also { memory[file] = it }
                }
            }
        }
    }

    private fun create(app: Context, file: String): SharedPreferences {
        val prefs = EncryptedSharedPreferences.create(
            app,
            file,
            MasterKey.Builder(app).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
        // Reading decrypts every entry: a restored file with a foreign key fails here, not later.
        prefs.all
        return prefs
    }
}
