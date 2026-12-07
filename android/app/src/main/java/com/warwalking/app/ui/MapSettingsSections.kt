package com.warwalking.app.ui

import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.GpsFixed
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.warwalking.app.WigleCredentialStore
import com.warwalking.app.map.CoordFormat
import com.warwalking.app.map.CoordStyle
import com.warwalking.app.map.FixPreference
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.network.WigleRepository
import com.warwalking.app.network.friendlyWigleMessage
import com.warwalking.app.ui.theme.NightRadar
import kotlinx.coroutines.launch

/** Settings > GPS: coordinate format, which fix geotags rows, location health. */
@Composable
fun GpsSettingsSection() {
    val context = LocalContext.current
    val settings by MapPrefs.settings(context).collectAsState()
    val (problem, _) = rememberLocationProblem()
    SettingsCard(
        "GPS", Icons.Default.GpsFixed, NightRadar.Cyan,
        subtitle = "How positions are shown, and which device places networks when the Pi scanner and the phone both have a fix.",
    ) {
        if (problem != null) {
            LocationPrompt(problem)
            Spacer(Modifier.height(8.dp))
        }
        Text("Coordinate format", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 4.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(settings.coordStyle == CoordStyle.DMM, { MapPrefs.update(context) { it.copy(coordStyle = CoordStyle.DMM) } },
                { Text("Deg + min") })
            FilterChip(settings.coordStyle == CoordStyle.DECIMAL, { MapPrefs.update(context) { it.copy(coordStyle = CoordStyle.DECIMAL) } },
                { Text("Decimal") })
        }
        Text(
            "e.g. " + CoordFormat.format(30.279033, -97.738633, settings.coordStyle),
            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextSecondary,
        )
        Spacer(Modifier.height(10.dp))
        Text("Geotag networks with", style = MaterialTheme.typography.labelLarge)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(settings.fixPreference == FixPreference.SCANNER, { MapPrefs.update(context) { it.copy(fixPreference = FixPreference.SCANNER) } },
                { Text("Pi scanner") })
            FilterChip(settings.fixPreference == FixPreference.PHONE, { MapPrefs.update(context) { it.copy(fixPreference = FixPreference.PHONE) } },
                { Text("Phone") })
        }
        Text(
            if (settings.fixPreference == FixPreference.SCANNER)
                "The scanner's GPS places its rows, unless the phone's fix is fresher and more accurate. Without a scanner fix the phone's is used."
            else "The phone's fix places every row while it has a fresh one; the scanner's GPS is the fallback.",
            style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary,
        )
        Spacer(Modifier.height(10.dp))
        Text("Screen-off walks", style = MaterialTheme.typography.labelLarge)
        Text(
            "Walks run with a notification, so GPS keeps working with the screen off; \"Allow all the time\" location isn't needed.",
            style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary,
        )
        if (isBatteryRestricted(context)) {
            Text(
                "Battery optimization is on for WarWalker. If long walks stop early, set it to Unrestricted.",
                style = MaterialTheme.typography.labelSmall, color = NightRadar.Amber, modifier = Modifier.padding(top = 4.dp),
            )
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text("Battery settings", color = NightRadar.Cyan) }
        }
    }
}

/** Settings > WiGLE uploads: Wi-Fi only, test the saved key. */
@Composable
fun WigleUploadSettingsSection() {
    val context = LocalContext.current
    val settings by MapPrefs.settings(context).collectAsState()
    val signedIn by WigleCredentialStore.signedIn(context).collectAsState()
    val scope = rememberCoroutineScope()
    var testing by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    SettingsCard(
        "WiGLE uploads", Icons.Default.CloudUpload, NightRadar.Green,
        subtitle = "Each walk uploads to WiGLE with your own key when it ends. Scan data stays on this phone until WiGLE accepts it.",
    ) {
        Row(
            Modifier.fillMaxWidth().toggleable(settings.wifiOnlyUploads, role = Role.Switch) { on -> MapPrefs.update(context) { it.copy(wifiOnlyUploads = on) } }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            androidx.compose.foundation.layout.Column(Modifier.weight(1f).padding(end = 12.dp)) {
                Text("Upload on Wi-Fi only")
                Text("Waiting walks go up next time the app opens on Wi-Fi. Upload buttons always send.",
                    style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
            }
            Switch(checked = settings.wifiOnlyUploads, onCheckedChange = null)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            OutlinedButton(
                enabled = signedIn == true && !testing,
                onClick = {
                    testing = true; result = null
                    scope.launch {
                        val name = WigleCredentialStore.getApiName(context).orEmpty()
                        val token = WigleCredentialStore.getApiToken(context).orEmpty()
                        result = WigleRepository().verifyCredentials(name, token).fold(
                            { true to "Connected to WiGLE" + (it.userid?.let { u -> " as $u" } ?: "") + "." },
                            { false to friendlyWigleMessage(it) },
                        )
                        testing = false
                    }
                },
            ) { Text(if (testing) "Testing..." else "Test connection") }
            Spacer(Modifier.width(10.dp))
            if (signedIn != true) Text("Add your key above first.", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
        }
        result?.let { (ok, msg) ->
            Text(msg, style = MaterialTheme.typography.bodySmall, color = if (ok) NightRadar.Green else MaterialTheme.colorScheme.error)
        }
    }
}

/** Settings > Share cards: hide the start and end of the route on shared run cards. */
@Composable
fun ShareCardSettingsSection() {
    val context = LocalContext.current
    val settings by MapPrefs.settings(context).collectAsState()
    SettingsCard(
        "Share cards", Icons.Default.Share, NightRadar.Cyan,
        subtitle = "The picture you can share after a walk: route, networks, distance and streak. No map, no place names.",
    ) {
        Row(
            Modifier.fillMaxWidth().toggleable(settings.shareHidesEnds, role = Role.Switch) { on -> MapPrefs.update(context) { it.copy(shareHidesEnds = on) } }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            androidx.compose.foundation.layout.Column(Modifier.weight(1f).padding(end = 12.dp)) {
                Text("Hide start and end of route")
                Text("Cuts the first and last 150 m off the route on shared cards, so they don't show where you live.",
                    style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
            }
            Switch(checked = settings.shareHidesEnds, onCheckedChange = null)
        }
    }
}
