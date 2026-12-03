package com.warwalking.app.map

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Which fix geotags a row when both the phone and the Pi scanner have one. */
enum class FixPreference { SCANNER, PHONE }

data class MapSettings(
    val coordStyle: CoordStyle = CoordStyle.DMM,
    /** SCANNER (default) keeps the original rule: the scanner's fix unless the phone's is fresher and more accurate. */
    val fixPreference: FixPreference = FixPreference.SCANNER,
    /** Upload to WiGLE automatically only on Wi-Fi (unmetered); tapping Upload always sends. */
    val wifiOnlyUploads: Boolean = false,
    /** Walk screen hero: true = map, false = radar. */
    val heroMap: Boolean = true,
)

/** Settings > GPS and WiGLE upload options. Plain SharedPreferences (nothing secret). */
object MapPrefs {
    private const val FILE = "map_prefs"
    @Volatile private var flow: MutableStateFlow<MapSettings>? = null

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun settings(context: Context): StateFlow<MapSettings> {
        flow?.let { return it.asStateFlow() }
        synchronized(this) {
            flow?.let { return it.asStateFlow() }
            val p = prefs(context)
            val created = MutableStateFlow(
                MapSettings(
                    coordStyle = runCatching { CoordStyle.valueOf(p.getString("coord", null) ?: "DMM") }.getOrDefault(CoordStyle.DMM),
                    fixPreference = runCatching { FixPreference.valueOf(p.getString("fix", null) ?: "SCANNER") }.getOrDefault(FixPreference.SCANNER),
                    wifiOnlyUploads = p.getBoolean("wifi_only", false),
                    heroMap = p.getBoolean("hero_map", true),
                )
            )
            flow = created
            return created.asStateFlow()
        }
    }

    fun update(context: Context, transform: (MapSettings) -> MapSettings) {
        val next = transform(settings(context).value)
        prefs(context).edit()
            .putString("coord", next.coordStyle.name)
            .putString("fix", next.fixPreference.name)
            .putBoolean("wifi_only", next.wifiOnlyUploads)
            .putBoolean("hero_map", next.heroMap)
            .apply()
        flow?.value = next
    }
}
