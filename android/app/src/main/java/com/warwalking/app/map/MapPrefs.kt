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
    /** Share cards cut the first and last 150 m off the route so they never show where you start or finish. */
    val shareHidesEnds: Boolean = true,
    /** Networks to find this week; 0 = no goal. */
    val weeklyGoal: Int = 0,
    /** Notify with the week's totals on the last evening of the week. Off until asked for. */
    val recapReminder: Boolean = false,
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
                    shareHidesEnds = p.getBoolean("share_hides_ends", true),
                    weeklyGoal = p.getInt("weekly_goal", 0),
                    recapReminder = p.getBoolean("recap_reminder", false),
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
            .putBoolean("share_hides_ends", next.shareHidesEnds)
            .putInt("weekly_goal", next.weeklyGoal)
            .putBoolean("recap_reminder", next.recapReminder)
            .apply()
        flow?.value = next
    }
}
