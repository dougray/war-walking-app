package com.warwalking.app.storage

import android.content.Context
import android.os.Build
import com.warwalking.app.BuildConfig
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.time.Instant

/**
 * Writes one walk session as a WigleWifi-1.6 CSV (docs/protocol/wigle-csv.md)
 * in app-private storage. Written by WarWalkingService during a walk. Once
 * the walk ends the file's path is stored on its WalkSessionEntity row, and
 * the file is only deleted after WiGLE has accepted it - a missing key or
 * failed upload keeps it so the walk can still be uploaded later from History.
 * Older walks' 1.4 files are left as they are; WiGLE accepts both.
 */
class SessionLogManager(private val context: Context) {

    private var activeFile: File? = null

    /**
     * Starts a fresh session file with the WigleWifi-1.6 header lines.
     * [scannerName]/[scannerModel]: the paired Pi scanner, as the iPhone app writes them.
     */
    fun startNewSessionFile(scannerName: String? = null, scannerModel: String? = null): File? {
        val file = File(context.filesDir, "warwalk_${Instant.now().epochSecond}.csv")
        activeFile = file
        return try {
            FileOutputStream(file, false).use { it.write(header(scannerName, scannerModel).toByteArray(Charsets.UTF_8)) }
            file
        } catch (e: IOException) {
            e.printStackTrace()
            null
        }
    }

    /**
     * Picks up a walk's file after the service was restarted mid-walk: rows
     * already written stay, new rows are appended (never truncated).
     */
    fun resumeSessionFile(file: File): File? {
        if (!file.exists()) return null
        activeFile = file
        return file
    }

    private fun header(scannerName: String?, scannerModel: String?) = WigleCsv.header(
        appRelease = "WarWalker-Android-${BuildConfig.VERSION_NAME}",
        model = Build.MODEL ?: "unknown",
        release = Build.VERSION.RELEASE ?: "",
        device = scannerName ?: "none",
        display = "Android ${Build.VERSION.RELEASE}",
        board = scannerModel ?: "none",
        brand = Build.BRAND ?: "unknown",
    )

    /** Appends one discovered network/beacon as a WigleWifi-1.6 row. */
    fun logNetworkRow(
        mac: String,
        ssid: String,
        capabilities: String,
        channel: Int?,
        freqMhz: Int?,
        rssi: Int,
        lat: Double,
        lon: Double,
        alt: Double,
        accuracy: Double,
        isBle: Boolean,
        mfgrId: Int? = null,
        // When the row was seen (epoch ms); scanner rows carry their own time, replayed rows are older.
        timeMs: Long = System.currentTimeMillis(),
    ) {
        val file = activeFile ?: return
        if (!file.exists()) return
        val row = WigleCsv.row(mac, ssid, capabilities, timeMs, channel, freqMhz, rssi, lat, lon, alt, accuracy, isBle, mfgrId)
        try {
            FileOutputStream(file, true).use { it.write(row.toByteArray(Charsets.UTF_8)) }
        } catch (e: IOException) {
            e.printStackTrace()
        }
    }

    /** Ends logging to the current file and hands it back (it is NOT deleted). */
    fun finishSessionFile(): File? {
        val file = activeFile
        activeFile = null
        return file?.takeIf { it.exists() }
    }
}
