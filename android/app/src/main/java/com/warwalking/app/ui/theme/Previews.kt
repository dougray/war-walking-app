package com.warwalking.app.ui.theme

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.warwalking.app.service.LiveScanEntry

/** Design-review previews for the Night Radar components (Android Studio only). */
@Preview(name = "Night Radar components", widthDp = 380, heightDp = 640)
@Composable
private fun NightRadarComponentsPreview() {
    val now = System.currentTimeMillis()
    val blips = listOf("2.4", "5", "6", "ble", "2.4").mapIndexed { i, b ->
        LiveScanEntry("AA:BB:CC:00:00:0$i", "Net $i", -45 - i * 9, if (b == "ble") "BLE" else "WIFI", now - i * 2_000L, band = b)
    }
    WarWalkingTheme {
        NightRadarBackground {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    RadarView(blips, active = true, modifier = Modifier.size(160.dp))
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        StatTile("APs Discovered", "212", NightRadar.Green)
                        StatTile("Live Steps", "2,431", NightRadar.Cyan)
                    }
                }
                GradientButton("START WALK", {}, Modifier.fillMaxWidth(), icon = Icons.Default.PlayArrow)
                GradientButton("STOP WALK", {}, Modifier.fillMaxWidth(), icon = Icons.Default.Stop, destructive = true)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    BandChip("2.4"); BandChip("5"); BandChip("6"); BandChip("ble"); NewBadge()
                    SignalBars(-50, NightRadar.Band24); PulsingDot(NightRadar.Green, pulse = false)
                }
                SettingsRowPreviewContent()
            }
        }
    }
}

@Composable
private fun SettingsRowPreviewContent() {
    RadarCard(Modifier.fillMaxWidth()) {
        SectionHeader("Scanning", Icons.Default.Wifi, NightRadar.Green, subtitle = "Band toggles live here.")
        GaugeBar(0.6f, NightRadar.Band5, Modifier.padding(top = 8.dp))
    }
}
