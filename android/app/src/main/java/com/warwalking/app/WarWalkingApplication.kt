package com.warwalking.app

import android.app.Application
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.service.SimulatedRepair
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.maplibre.android.MapLibre

class WarWalkingApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // Keyless: the map style comes from OpenFreeMap (OpenStreetMap data).
        MapLibre.getInstance(this)
        ScannerLink.init(this)
        // One-time check of walks saved before simulated detection existed.
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch { SimulatedRepair.ensure(this@WarWalkingApplication) }
    }
}
