package com.warwalking.app.service

import android.bluetooth.le.ScanFilter

/**
 * Android 8.1+ stops delivering results for *unfiltered* BLE scans while the
 * screen is off (AOSP ScanManager treats a scan whose filters are all empty
 * as unfiltered, so an empty `ScanFilter` doesn't help). A filter on a
 * manufacturer id with empty data matches every advert from that company and
 * counts as filtered, so it keeps running in a pocket.
 *
 * There is no filter that legitimately matches *every* device, so the walk
 * runs both scans: the unfiltered one (everything, screen on) and this one
 * (the companies behind most beacons people carry, screen off too). Rows are
 * BLE-deduped once per walk, so the overlap costs nothing. Devices from other
 * companies (or with no manufacturer data) are only logged by the phone while
 * the screen is on; the Pi scanner logs all BLE regardless when paired.
 */
object BlePocketScan {
    /** Bluetooth SIG company ids. */
    val COMPANY_IDS = listOf(
        0x004C, // Apple (iPhones, AirPods, AirTags, Watches)
        0x0006, // Microsoft (Windows Swift Pair)
        0x0075, // Samsung
        0x00E0, // Google (Fast Pair, Android)
        0x0087, // Garmin
        0x0059, // Nordic Semiconductor (many trackers, wearables)
        0x000D, // Texas Instruments
        0x0157, // Anhui Huami (Amazfit / Mi Band)
        0x038F, // Xiaomi
        0x02E5, // Espressif
    )

    fun filters(): List<ScanFilter> = COMPANY_IDS.map { id ->
        ScanFilter.Builder().setManufacturerData(id, ByteArray(0)).build()
    }
}
