package com.warwalking.app.scanner

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Distance units for the app and the scanner's e-ink ("km" or "mi"). */
object UnitsPref {
    private const val FILE = "units"
    private var flow: MutableStateFlow<Boolean>? = null

    @Synchronized
    fun useMiles(context: Context): StateFlow<Boolean> {
        flow?.let { return it.asStateFlow() }
        val p = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        return MutableStateFlow(p.getBoolean("miles", false)).also { flow = it }.asStateFlow()
    }

    fun setMiles(context: Context, miles: Boolean) {
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().putBoolean("miles", miles).apply()
        useMiles(context)
        flow?.value = miles
    }
}

data class PairedScanner(val address: String, val name: String)

/** e-ink options sent to the scanner with the `settings` command. */
data class EinkSettings(
    val flip: Boolean = false,
    val fields: List<String> = EINK_TRIP_FIELDS,
    val bands: Map<String, Boolean> = RadioBand.entries.associate { it.wire to true },
) {
    fun toCommand(useMiles: Boolean = false) = ScannerCommand.Settings(
        flip = flip,
        units = if (useMiles) "mi" else "km",
        fields = fields,
        // Always all four keys, in spec order.
        bands = RadioBand.entries.associate { it.wire to (bands[it.wire] ?: true) },
    )
}

/**
 * The remembered scanner and its e-ink options. Plain SharedPreferences:
 * a Bluetooth address and display options are not secrets.
 */
object ScannerPrefs {
    private const val FILE = "pi_scanner"
    private const val KEY_ADDRESS = "address"
    private const val KEY_NAME = "name"
    private const val KEY_FLIP = "eink_flip"
    private const val KEY_FIELDS = "eink_fields"
    private const val KEY_BANDS = "eink_bands_off"

    private var pairedFlow: MutableStateFlow<PairedScanner?>? = null
    private var einkFlow: MutableStateFlow<EinkSettings>? = null

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    @Synchronized
    fun paired(context: Context): StateFlow<PairedScanner?> {
        val existing = pairedFlow
        if (existing != null) return existing.asStateFlow()
        val p = prefs(context)
        val address = p.getString(KEY_ADDRESS, null)
        val flow = MutableStateFlow(address?.let { PairedScanner(it, p.getString(KEY_NAME, null) ?: "WarWalker") })
        pairedFlow = flow
        return flow.asStateFlow()
    }

    fun remember(context: Context, scanner: PairedScanner) {
        prefs(context).edit().putString(KEY_ADDRESS, scanner.address).putString(KEY_NAME, scanner.name).apply()
        paired(context)
        pairedFlow?.value = scanner
    }

    fun forget(context: Context) {
        prefs(context).edit().remove(KEY_ADDRESS).remove(KEY_NAME).apply()
        paired(context)
        pairedFlow?.value = null
    }

    @Synchronized
    fun eink(context: Context): StateFlow<EinkSettings> {
        val existing = einkFlow
        if (existing != null) return existing.asStateFlow()
        val p = prefs(context)
        val fields = p.getString(KEY_FIELDS, null)?.split(",")?.filter { it in EINK_TRIP_FIELDS }
        val off = p.getString(KEY_BANDS, "")!!.split(",").filter { it.isNotBlank() }.toSet()
        val flow = MutableStateFlow(
            EinkSettings(
                flip = p.getBoolean(KEY_FLIP, false),
                fields = fields?.takeIf { it.isNotEmpty() } ?: EINK_TRIP_FIELDS,
                bands = RadioBand.entries.associate { it.wire to (it.wire !in off) },
            )
        )
        einkFlow = flow
        return flow.asStateFlow()
    }

    fun saveEink(context: Context, settings: EinkSettings) {
        prefs(context).edit()
            .putBoolean(KEY_FLIP, settings.flip)
            .putString(KEY_FIELDS, settings.fields.joinToString(","))
            .putString(KEY_BANDS, settings.bands.filterValues { !it }.keys.joinToString(","))
            .apply()
        eink(context)
        einkFlow?.value = settings
    }
}
