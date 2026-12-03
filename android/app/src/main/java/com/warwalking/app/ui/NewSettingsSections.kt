package com.warwalking.app.ui

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DirectionsRun
import androidx.compose.material.icons.filled.Router
import androidx.compose.material.icons.filled.Straighten
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.PulsingDot
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.SectionHeader
import com.warwalking.app.ui.theme.SectionLabel
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.warwalking.app.scanner.EINK_TRIP_FIELDS
import com.warwalking.app.scanner.RadioBand
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.scanner.ScannerPrefs
import com.warwalking.app.scanner.UnitsPref
import com.warwalking.app.strava.StravaApi
import com.warwalking.app.strava.StravaConnect
import com.warwalking.app.strava.StravaStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val FIELD_LABELS = mapOf(
    "dist" to "Distance", "time" to "Time", "pace" to "Pace", "hr" to "Heart rate", "elev" to "Elevation",
    "heading" to "Heading", "wifi" to "Wi-Fi", "ble" to "BLE", "new" to "New", "fresh" to "% fresh",
)

@Composable
fun UnitsSection() {
    val context = LocalContext.current
    val miles by UnitsPref.useMiles(context).collectAsState()
    SettingsCard("Units", Icons.Default.Straighten, NightRadar.Gold) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
            FilterChip(selected = !miles, onClick = { setUnits(context, false) }, label = { Text("Kilometers") })
            FilterChip(selected = miles, onClick = { setUnits(context, true) }, label = { Text("Miles") })
        }
    }
}

private fun setUnits(context: android.content.Context, miles: Boolean) {
    UnitsPref.setMiles(context, miles)
    ScannerLink.send(ScannerPrefs.eink(context).value.toCommand(miles))
}

@Composable
fun SectionDivider() {
    Spacer(Modifier.height(12.dp))
}

/** One settings group: a card headed by a tinted icon tile and title. */
@Composable
fun SettingsCard(
    title: String,
    icon: ImageVector,
    tint: Color,
    subtitle: String? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    SectionDivider()
    RadarCard(Modifier.fillMaxWidth()) {
        SectionHeader(title, icon, tint, subtitle = subtitle)
        Spacer(Modifier.height(10.dp))
        Column(verticalArrangement = Arrangement.spacedBy(2.dp), content = content)
    }
}

@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun ScannerSection() {
    val context = LocalContext.current
    val state by ScannerLink.state.collectAsState()
    val paired by ScannerPrefs.paired(context).collectAsState()
    val found by ScannerLink.found.collectAsState()
    val discovering by ScannerLink.discovering.collectAsState()
    val eink by ScannerPrefs.eink(context).collectAsState()
    val miles by UnitsPref.useMiles(context).collectAsState()

    val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    } else {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { results ->
        if (results.values.all { it }) ScannerLink.startDiscovery()
    }

    SettingsCard("Pi scanner", Icons.Default.Router, NightRadar.Band6) {
    Text(
        "A WarWalker Pi scanner adds 5 and 6 GHz Wi-Fi and a second BLE radio. Its rows merge into the same WiGLE upload as the phone's own scans.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
    )
    Spacer(Modifier.height(8.dp))
    if (paired != null) {
        val dot = when (state.link) {
            ScannerLinkState.CONNECTED -> NightRadar.Green
            ScannerLinkState.CONNECTING -> NightRadar.Amber
            else -> NightRadar.Danger
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            PulsingDot(dot, pulse = state.link != ScannerLinkState.DISCONNECTED, size = 6.dp)
            Spacer(Modifier.padding(start = 4.dp))
            Text("Paired: ${paired!!.name}", color = NightRadar.TextPrimary)
        }
        Text(
            when (state.link) {
                ScannerLinkState.CONNECTED -> "Connected" + (state.hello?.let { h ->
                    " · firmware ${h.fw} · " + (com.warwalking.app.scanner.ScannerProfile.from(h).liteSummary ?: h.bands.joinToString("/"))
                } ?: "")
                ScannerLinkState.CONNECTING -> "Connecting..."
                else -> "Not connected (reconnects automatically when it's in range)"
            },
            style = MaterialTheme.typography.bodySmall
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 6.dp)) {
            if (state.link == ScannerLinkState.DISCONNECTED) OutlinedButton(onClick = { ScannerLink.connect() }) { Text("Connect") }
            OutlinedButton(onClick = { ScannerLink.forget() }) { Text("Forget scanner") }
        }
    } else {
        GradientButton(
            if (discovering) "Searching..." else "Find scanner",
            onClick = { launcher.launch(permissions) }, enabled = !discovering, loading = discovering, height = 44.dp,
        )
        found.forEach { f ->
            TextButton(onClick = { ScannerLink.pair(f) }) { Text("Pair ${f.name} (${f.rssi} dBm)") }
        }
        if (discovering && found.isEmpty()) Text("Turn the scanner on and keep it close.", style = MaterialTheme.typography.bodySmall)
    }
    state.message?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }

    Spacer(Modifier.height(12.dp))
    SectionLabel("E-ink display", color = NightRadar.Band6)
    fun save(updated: com.warwalking.app.scanner.EinkSettings) {
        ScannerPrefs.saveEink(context, updated)
        ScannerLink.send(updated.toCommand(miles))
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text("Flip screen 180°", modifier = Modifier.weight(1f))
        Switch(checked = eink.flip, onCheckedChange = { save(eink.copy(flip = it)) })
    }
    SectionLabel("Trip page fields", Modifier.padding(top = 6.dp))
    androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        EINK_TRIP_FIELDS.forEach { f ->
            val on = f in eink.fields
            FilterChip(selected = on, onClick = {
                // Keep the spec's order; at least one field stays on.
                val next = if (on) eink.fields - f else EINK_TRIP_FIELDS.filter { it in eink.fields || it == f }
                if (next.isNotEmpty()) save(eink.copy(fields = next))
            }, label = { Text(FIELD_LABELS[f] ?: f) })
        }
    }
    SectionLabel("Scanner bands", Modifier.padding(top = 6.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val profile = com.warwalking.app.scanner.ScannerProfile.from(state.hello)
        RadioBand.entries.forEach { b ->
            val on = eink.bands[b.wire] ?: true
            // Bands a lite scanner does not have are greyed, not offered.
            val available = profile.scans(b)
            FilterChip(selected = on && available, enabled = available,
                onClick = { save(eink.copy(bands = eink.bands + (b.wire to !on))) }, label = { Text(b.label) })
        }
    }
    com.warwalking.app.scanner.ScannerProfile.from(state.hello).takeIf { it.isLite }?.let { p ->
        Text(
            "${p.liteSummary}. " + RadioBand.entries.filterNot { p.scans(it) }.joinToString(", ") { it.label }
                .ifEmpty { "No GPS" } + ": not on this scanner.",
            style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary,
        )
    }
    }
}

@Composable
fun PocketNomadCard() {
    val context = LocalContext.current
    val paired by ScannerPrefs.paired(context).collectAsState()
    val prefs = remember { context.getSharedPreferences("worksWith", android.content.Context.MODE_PRIVATE) }
    var dismissed by remember { mutableStateOf(prefs.getBoolean("pocketnomad.dismissed", false)) }
    // A quiet pointer at the sister app: plain text and a link, no tracking. Only for people with a scanner paired.
    if (paired == null || dismissed) return
    SettingsCard("Works with", Icons.Default.Router, NightRadar.BandBle) {
        Text(
            "Pocket Nomad is a free, open-source offline map, mesh radio and survival app. " +
                "WarWalker's target tracking and coverage map come from it.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Row {
            TextButton(onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://pocketnomad.us"))) } }) { Text("Pocket Nomad") }
            TextButton(onClick = { dismissed = true; prefs.edit().putBoolean("pocketnomad.dismissed", true).apply() }) { Text("Not interested") }
        }
    }
}

@Composable
fun StravaSection() {
    val context = LocalContext.current
    val appContext = context.applicationContext
    val strava by StravaStore.state(appContext).collectAsState()
    val scope = rememberCoroutineScope()
    var clientId by rememberSaveable { mutableStateOf(StravaStore.clientId(appContext) ?: "") }
    var secret by rememberSaveable { mutableStateOf(StravaStore.clientSecret(appContext) ?: "") }
    var message by rememberSaveable { mutableStateOf<String?>(null) }

    SettingsCard("Strava", Icons.Default.DirectionsRun, NightRadar.BandBle) {
    Text(
        "Bring your own Strava API app (free): WarWalker posts each finished walk to your Strava as a GPX activity, " +
            "with a description like \"412 networks, 38 new to WiGLE · WarWalker\". Nothing goes through a WarWalker server.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
    )
    Text(
        "1. On strava.com open Settings > My API Application (strava.com/settings/api) and create an app.\n" +
            "2. Set Authorization Callback Domain to: localhost\n" +
            "3. Copy the Client ID and Client Secret here, Save, then Connect.\n" +
            "Tip: join or create a \"WarWalkers\" club on strava.com (clubs are made on the website) so walks show up together.",
        style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 6.dp)
    )
    TextButton(onClick = {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.strava.com/settings/api"))) }
    }) { Text("Open strava.com/settings/api") }

    if (strava.connected) {
        Text("Connected${strava.athlete?.let { " as $it" } ?: ""}. Walks upload as \"${strava.sportType}\".", color = NightRadar.Green)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 6.dp)) {
            FilterChip(selected = strava.sportType == "Walk", onClick = { StravaStore.saveSportType(appContext, "Walk") }, label = { Text("Walk") })
            FilterChip(selected = strava.sportType == "Run", onClick = { StravaStore.saveSportType(appContext, "Run") }, label = { Text("Run") })
            FilterChip(selected = strava.sportType == "Hike", onClick = { StravaStore.saveSportType(appContext, "Hike") }, label = { Text("Hike") })
        }
        OutlinedButton(onClick = {
            scope.launch {
                withContext(Dispatchers.IO) {
                    val id = StravaStore.clientId(appContext); val sec = StravaStore.clientSecret(appContext)
                    val token = StravaStore.refreshToken(appContext)
                    if (id != null && sec != null && token != null) StravaApi.revoke(id, sec, token)
                }
                StravaStore.clearTokens(appContext)
                message = "Strava disconnected."
            }
        }) { Text("Disconnect Strava") }
    } else {
        OutlinedTextField(
            value = clientId, onValueChange = { clientId = it.filter(Char::isDigit) }, label = { Text("Client ID") },
            singleLine = true, modifier = Modifier.fillMaxWidth(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number)
        )
        OutlinedTextField(
            value = secret, onValueChange = { secret = it.trim() }, label = { Text("Client Secret") },
            singleLine = true, modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false)
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 8.dp)) {
            OutlinedButton(onClick = {
                if (clientId.isBlank() || secret.isBlank()) message = "Enter both the Client ID and the Client Secret."
                else { StravaStore.saveApp(appContext, clientId, secret); message = "Saved. Now tap Connect." }
            }) { Text("Save") }
            GradientButton("Connect Strava", onClick = { message = StravaConnect.start(context) }, enabled = strava.hasApp, height = 40.dp)
        }
    }
    message?.let { Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 6.dp)) }
    }
}

