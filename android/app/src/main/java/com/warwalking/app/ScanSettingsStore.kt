package com.warwalking.app

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class ScanSettings(
    val scan24GHz: Boolean = true,
    val scan5GHz: Boolean = true,
    val scanBluetoothLe: Boolean = true,
) {
    val scansWifi: Boolean get() = scan24GHz || scan5GHz

    /**
     * WifiManager.startScan() can't be limited to one band, so the band
     * switches are honored by dropping results from a disabled band before
     * they are logged, counted or uploaded. "5GHz" also covers 6 GHz (Wi-Fi 6E).
     */
    fun includesWifiFrequency(freqMhz: Int): Boolean = when {
        freqMhz in 2400..2500 -> scan24GHz
        freqMhz >= 4900 -> scan5GHz
        else -> scan24GHz || scan5GHz
    }
}

/**
 * Persists the Settings screen's scan switches. Plain SharedPreferences (not
 * encrypted - nothing secret here). Exposed as a StateFlow so a walk that is
 * already running picks up a change straight away.
 */
object ScanSettingsStore {
    private const val PREFS_FILE = "scan_settings"
    private const val KEY_24 = "scan_24ghz"
    private const val KEY_5 = "scan_5ghz"
    private const val KEY_BLE = "scan_ble"

    @Volatile private var flow: MutableStateFlow<ScanSettings>? = null

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)

    fun settings(context: Context): StateFlow<ScanSettings> {
        flow?.let { return it.asStateFlow() }
        synchronized(this) {
            val existing = flow
            if (existing != null) return existing.asStateFlow()
            val p = prefs(context)
            val created = MutableStateFlow(
                ScanSettings(
                    scan24GHz = p.getBoolean(KEY_24, true),
                    scan5GHz = p.getBoolean(KEY_5, true),
                    scanBluetoothLe = p.getBoolean(KEY_BLE, true),
                )
            )
            flow = created
            return created.asStateFlow()
        }
    }

    fun save(context: Context, settings: ScanSettings) {
        prefs(context).edit()
            .putBoolean(KEY_24, settings.scan24GHz)
            .putBoolean(KEY_5, settings.scan5GHz)
            .putBoolean(KEY_BLE, settings.scanBluetoothLe)
            .apply()
        settings(context)
        flow?.value = settings
    }
}
