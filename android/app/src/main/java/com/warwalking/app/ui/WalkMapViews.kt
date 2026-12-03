package com.warwalking.app.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.TurnRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.GpsFixed
import androidx.compose.material.icons.filled.LocationOff
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material.icons.filled.Radar
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.warwalking.app.data.formatCount
import com.warwalking.app.map.CoordFormat
import com.warwalking.app.map.FixPreference
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.map.NextTurn
import com.warwalking.app.routes.PlannedRoute
import com.warwalking.app.routes.TurnList
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.scanner.ScannerPrefs
import com.warwalking.app.scanner.UnitsPref
import com.warwalking.app.service.GeotagSource
import com.warwalking.app.service.LiveMapState
import com.warwalking.app.service.PhoneFix
import com.warwalking.app.service.WalkSessionState
import com.warwalking.app.ui.theme.CardShape
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.PulsingDot
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel

/**
 * Bottom navigation-bar height, read from the Activity's window: inside a
 * full-screen Dialog the inset modifiers report 0 while the dialog still
 * draws under the gesture bar.
 */
@Composable
fun rememberNavBarBottom(): androidx.compose.ui.unit.Dp {
    val view = androidx.compose.ui.platform.LocalView.current
    val density = androidx.compose.ui.platform.LocalDensity.current
    val px = androidx.core.view.ViewCompat.getRootWindowInsets(view)
        ?.getInsets(androidx.core.view.WindowInsetsCompat.Type.navigationBars())?.bottom ?: 0
    // Never less than the gesture bar's height (some dialog windows report 0).
    return maxOf(with(density) { px.toDp() }, 28.dp)
}

// --- Location permission / services state ----------------------------------

enum class LocationProblem { NO_PERMISSION, COARSE_ONLY, SERVICES_OFF }

fun locationProblem(context: Context): LocationProblem? {
    if (!hasAnyLocation(context)) return LocationProblem.NO_PERMISSION
    if (!hasFineLocation(context)) return LocationProblem.COARSE_ONLY
    val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    val on = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) lm.isLocationEnabled
        else lm.isProviderEnabled(LocationManager.GPS_PROVIDER) || lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
    return if (on) null else LocationProblem.SERVICES_OFF
}

fun openAppSettings(context: Context) = context.startActivity(
    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
)

fun isBatteryRestricted(context: Context): Boolean {
    val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
    return !pm.isIgnoringBatteryOptimizations(context.packageName)
}

/** Re-checked on every resume (coming back from system Settings). */
@Composable
fun rememberLocationProblem(): Pair<LocationProblem?, Int> {
    val context = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose { } }
    val problem = remember(tick) { locationProblem(context) }
    return problem to tick
}

/** A clear prompt when location is missing, with a button that fixes it. */
@Composable
fun LocationPrompt(problem: LocationProblem, onRecheck: () -> Unit = {}) {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { onRecheck() }
    val (title, body) = when (problem) {
        LocationProblem.NO_PERMISSION -> "Location is off for WarWalker" to
            "Walks need your location to place networks on the map and on WiGLE."
        LocationProblem.COARSE_ONLY -> "Precise location is off" to
            "Approximate location can't geotag networks. Turn on \"Use precise location\" in app settings."
        LocationProblem.SERVICES_OFF -> "Location services are off" to
            "Turn on Location for the phone to get a GPS fix."
    }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(NightRadar.Danger.copy(alpha = 0.12f))
            .border(1.dp, NightRadar.Danger.copy(alpha = 0.45f), RoundedCornerShape(12.dp)).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Default.LocationOff, contentDescription = null, tint = NightRadar.Danger, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyMedium, color = NightRadar.TextPrimary)
            Text(body, style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
        }
        Column(horizontalAlignment = Alignment.End) {
            when (problem) {
                LocationProblem.NO_PERMISSION -> TextButton(onClick = {
                    launcher.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                }) { Text("Allow", color = NightRadar.Green) }
                LocationProblem.SERVICES_OFF -> TextButton(onClick = {
                    context.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }) { Text("Turn on", color = NightRadar.Green) }
                else -> Unit
            }
            if (problem != LocationProblem.SERVICES_OFF) {
                TextButton(onClick = { openAppSettings(context) }) { Text("App settings", color = NightRadar.Cyan) }
            }
        }
    }
}

// --- GPS status --------------------------------------------------------------

private fun fixColor(fix: PhoneFix?, now: Long): Color = when {
    fix == null -> NightRadar.Danger
    now - fix.timeMs > 20_000 -> NightRadar.Amber
    (fix.accuracyM ?: 99.0) > 25 -> NightRadar.Amber
    else -> NightRadar.Green
}

/**
 * Phone fix (± m, coordinates, speed/heading when moving) and the Pi
 * scanner's fix (fix type, sats, ± m), with a GEOTAG tag on the one placing
 * rows. Location problems replace it with a prompt.
 */
@Composable
fun GpsStatusCard(isWalking: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val (problem, tick) = rememberLocationProblem()
    IdleLocationFeed(enabled = !isWalking, permissionKey = tick)
    val fix by LiveMapState.phoneFix.collectAsState()
    val geotag by LiveMapState.geotag.collectAsState()
    val settings by MapPrefs.settings(context).collectAsState()
    val miles by UnitsPref.useMiles(context).collectAsState()
    val paired by ScannerPrefs.paired(context).collectAsState()
    val scanner by ScannerLink.state.collectAsState()
    val now = System.currentTimeMillis()

    val scannerGps = scanner.status?.gps?.takeIf { scanner.link == ScannerLinkState.CONNECTED }
    val scannerHasFix = (scannerGps?.fix ?: 0) >= 2
    // A lite scanner has no GPS by design: neutral grey, the phone geotags.
    val scannerProfile = com.warwalking.app.scanner.ScannerProfile.from(scanner.hello)
    val scannerNoGps = scanner.link == ScannerLinkState.CONNECTED && !scannerProfile.hasGps
    // Who places rows: what the walk reports, or (between walks) who would.
    val tagSource = when {
        isWalking && geotag != null -> geotag
        scannerHasFix && settings.fixPreference == FixPreference.SCANNER -> GeotagSource.SCANNER
        scannerHasFix && fix == null -> GeotagSource.SCANNER
        else -> GeotagSource.PHONE
    }

    RadarCard(modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 12.dp, vertical = 8.dp)) {
        if (problem != null) {
            LocationPrompt(problem)
            return@RadarCard
        }
        Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
            PulsingDot(fixColor(fix, now), pulse = fix == null, size = 6.dp)
            Spacer(Modifier.width(4.dp))
            Text("PHONE", style = RadarText.sectionLabel, color = NightRadar.TextSecondary)
            Spacer(Modifier.width(8.dp))
            if (fix == null) {
                Text("Searching for GPS...", style = MaterialTheme.typography.bodySmall, color = NightRadar.Amber, modifier = Modifier.weight(1f))
            } else {
                val f = fix!!
                Text(CoordFormat.accuracy(f.accuracyM, miles), style = RadarText.smallNumber.copy(fontSize = 13.sp, lineHeight = 16.sp),
                    color = fixColor(f, now))
                Spacer(Modifier.width(8.dp))
                Text(CoordFormat.format(f.lat, f.lon, settings.coordStyle),
                    style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextPrimary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            }
            if (tagSource == GeotagSource.PHONE && fix != null) GeotagTag()
        }
        fix?.let { f ->
            val age = (now - f.timeMs) / 1000
            val extra = buildList {
                if (f.moving) {
                    f.speedMps?.let { add(CoordFormat.speed(it, miles)) }
                    f.bearing?.let { add("heading ${CoordFormat.compass(it)} ${it.toInt()}°") }
                }
                if (age > 10) add("last fix ${age}s ago")
            }
            if (extra.isNotEmpty()) {
                Text(extra.joinToString(" · "), style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                    color = NightRadar.TextSecondary, modifier = Modifier.padding(start = 10.dp))
            }
        }
        if (paired != null) {
            Spacer(Modifier.height(4.dp))
            Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
                val c = when {
                    scanner.link != ScannerLinkState.CONNECTED -> NightRadar.Danger
                    scannerNoGps && !scannerHasFix -> NightRadar.TextSecondary
                    scannerHasFix -> NightRadar.Green
                    else -> NightRadar.Amber
                }
                PulsingDot(c, pulse = !scannerHasFix && !scannerNoGps, size = 6.dp)
                Spacer(Modifier.width(4.dp))
                Text("PI", style = RadarText.sectionLabel, color = NightRadar.TextSecondary)
                Spacer(Modifier.width(8.dp))
                val text = when {
                    scanner.link != ScannerLinkState.CONNECTED -> "Scanner not connected"
                    scannerNoGps && !scannerHasFix ->
                        (scannerProfile.liteSummary ?: "No GPS on scanner") + " · geotag source: " + (scannerProfile.geotagSourceLabel ?: "Phone")
                    scannerGps == null -> "No GPS on scanner"
                    else -> {
                        val acc = scannerGps.position?.acc ?: scannerGps.hdop?.let { it * 5 }
                        val type = if (scannerGps.fix >= 2) "${scannerGps.fix}D fix" else "searching"
                        "$type · ${scannerGps.sats} sats" + (acc?.let { " · " + CoordFormat.accuracy(it, miles) } ?: "")
                    }
                }
                Text(text, style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"), color = c, modifier = Modifier.weight(1f))
                if (tagSource == GeotagSource.SCANNER) GeotagTag()
            }
        }
    }
}

@Composable
private fun GeotagTag() {
    Box(
        Modifier.clip(RoundedCornerShape(6.dp)).background(NightRadar.Green.copy(alpha = 0.16f))
            .border(1.dp, NightRadar.Green.copy(alpha = 0.5f), RoundedCornerShape(6.dp)).padding(horizontal = 6.dp, vertical = 2.dp)
    ) {
        Text("GEOTAGGING", color = NightRadar.Green, fontSize = 9.sp, lineHeight = 11.sp, style = RadarText.sectionLabel.copy(letterSpacing = 0.6.sp))
    }
}

// --- Next turn -----------------------------------------------------------------

@Composable
fun NextTurnBanner(route: PlannedRoute?, me: PhoneFix?, modifier: Modifier = Modifier) {
    route ?: return
    val context = LocalContext.current
    val miles by UnitsPref.useMiles(context).collectAsState()
    val ahead = remember(route, me?.lat, me?.lon) { me?.let { NextTurn.find(route.points, route.turns, it.position) } }
    Row(
        modifier.clip(RoundedCornerShape(12.dp)).background(NightRadar.SurfaceInset.copy(alpha = 0.92f))
            .border(1.dp, NightRadar.MapRoute.copy(alpha = 0.6f), RoundedCornerShape(12.dp))
            .padding(horizontal = 10.dp, vertical = 6.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Default.TurnRight, contentDescription = null, tint = NightRadar.MapRoute, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(
            if (ahead == null) "Planned route · ${formatDistance(route.lengthM, miles)}"
            else "In ${formatDistance(ahead.meters, miles)}: ${TurnList.describe(ahead.turn)}",
            style = MaterialTheme.typography.bodySmall, color = NightRadar.TextPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

// --- Walk screen map card --------------------------------------------------------

/** The Walk screen's map hero: follow-me, no gestures; tap opens the full-screen map. */
@Composable
fun WalkMapCard(
    frame: MapFrame,
    route: PlannedRoute?,
    apCount: Int,
    stepsText: String?,
    modifier: Modifier,
    onExpand: () -> Unit,
) {
    Box(modifier.clip(CardShape).border(1.dp, NightRadar.Border, CardShape).background(NightRadar.SurfaceInset)) {
        RadarMap(Modifier.fillMaxSize(), frame, MapLayers(streets = true), follow = true, interactive = false)
        Box(Modifier.fillMaxSize().clickable(onClickLabel = "Open full-screen map", onClick = onExpand))
        Row(Modifier.align(Alignment.TopStart).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            MapPill("${formatCount(apCount)} networks", NightRadar.Green)
            stepsText?.let { MapPill(it, NightRadar.Cyan) }
        }
        LiveSourcePills(frame, Modifier.align(Alignment.TopStart).padding(start = 8.dp, top = 38.dp))
        Box(
            Modifier.align(Alignment.TopEnd).padding(6.dp).size(32.dp).clip(CircleShape)
                .background(NightRadar.SurfaceInset.copy(alpha = 0.85f)),
            contentAlignment = Alignment.Center,
        ) { Icon(Icons.Default.OpenInFull, contentDescription = null, tint = NightRadar.TextPrimary, modifier = Modifier.size(16.dp)) }
        if (frame.me == null) {
            Text("Waiting for GPS...", style = MaterialTheme.typography.labelSmall, color = NightRadar.Amber,
                modifier = Modifier.align(Alignment.Center).clip(RoundedCornerShape(8.dp)).background(NightRadar.SurfaceInset.copy(alpha = 0.85f)).padding(8.dp))
        }
        NextTurnBanner(route, frame.me, Modifier.align(Alignment.BottomCenter).padding(start = 8.dp, end = 8.dp, bottom = 22.dp))
    }
}

/** Labels the puck by source ("Pi GPS" / "Phone GPS") and flags a simulated walk. */
@Composable
fun LiveSourcePills(frame: MapFrame, modifier: Modifier = Modifier) {
    val status by WalkSessionState.status.collectAsState()
    val scanner by ScannerLink.state.collectAsState()
    val simulated = status.simulated || com.warwalking.app.service.SimulatedWalk.isSim(scanner)
    if (frame.me == null && !simulated) return
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (frame.me != null) {
            if (frame.meSource == GeotagSource.SCANNER) MapPill("Pi GPS", NightRadar.Band6) else MapPill("Phone GPS", NightRadar.Cyan)
        }
        if (simulated) MapPill("Simulated", NightRadar.Amber)
    }
}

@Composable
fun MapPill(text: String, color: Color, modifier: Modifier = Modifier) {
    Text(
        text.uppercase(),
        style = RadarText.sectionLabel.copy(fontSize = 10.sp, letterSpacing = 0.8.sp),
        color = color,
        modifier = modifier.clip(RoundedCornerShape(50)).background(NightRadar.SurfaceInset.copy(alpha = 0.88f))
            .border(1.dp, color.copy(alpha = 0.4f), RoundedCornerShape(50)).padding(horizontal = 8.dp, vertical = 4.dp),
    )
}

/** RADAR | MAP switch for the Walk screen hero. */
@Composable
fun HeroToggle(map: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.clip(RoundedCornerShape(50)).background(NightRadar.SurfaceInset).border(1.dp, NightRadar.Border, RoundedCornerShape(50)),
    ) {
        listOf(false to "RADAR", true to "MAP").forEach { (isMap, label) ->
            val sel = map == isMap
            Row(
                Modifier.clip(RoundedCornerShape(50)).background(if (sel) NightRadar.Green.copy(alpha = 0.18f) else Color.Transparent)
                    .clickable(onClickLabel = "Show $label") { onChange(isMap) }.padding(horizontal = 12.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(if (isMap) Icons.Default.GpsFixed else Icons.Default.Radar, contentDescription = null,
                    tint = if (sel) NightRadar.Green else NightRadar.TextSecondary, modifier = Modifier.size(13.dp))
                Spacer(Modifier.width(4.dp))
                Text(label, style = RadarText.sectionLabel.copy(fontSize = 10.sp), color = if (sel) NightRadar.Green else NightRadar.TextSecondary)
            }
        }
    }
}

@Composable
fun radarChipColors() = FilterChipDefaults.filterChipColors(
    containerColor = NightRadar.SurfaceInset,
    labelColor = NightRadar.TextSecondary,
    // Opaque: these chips sit on top of the map.
    selectedContainerColor = Color(0xFF0F3A2C),
    selectedLabelColor = NightRadar.Green,
)

/** Layer chips: Streets, Signal coverage (+ band). */
@Composable
fun LayerChips(layers: MapLayers, onChange: (MapLayers) -> Unit, showStreets: Boolean = true) {
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (showStreets) FilterChip(layers.streets, { onChange(layers.copy(streets = !layers.streets)) }, { Text("Streets") }, colors = radarChipColors())
        FilterChip(layers.coverage, { onChange(layers.copy(coverage = !layers.coverage)) }, { Text("Signal coverage") }, colors = radarChipColors())
        if (layers.coverage) {
            listOf(null to "All", "2.4" to "2.4", "5" to "5", "6" to "6", "ble" to "BLE").forEach { (w, l) ->
                FilterChip(layers.coverageBand == w, { onChange(layers.copy(coverageBand = w)) }, { Text(l) }, colors = radarChipColors())
            }
        }
    }
}

/** Band filter chips for network dots (History detail). */
@Composable
fun BandFilterChips(selected: Set<String>, onChange: (Set<String>) -> Unit) {
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        FilterChip(selected.isEmpty(), { onChange(emptySet()) }, { Text("All") }, colors = radarChipColors())
        listOf("2.4" to "2.4 GHz", "5" to "5 GHz", "6" to "6 GHz", "ble" to "BLE").forEach { (w, l) ->
            val on = w in selected
            FilterChip(on, { onChange(if (on) selected - w else selected + w) }, {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(8.dp).clip(CircleShape).background(NightRadar.band(w)))
                    Spacer(Modifier.width(5.dp)); Text(l)
                }
            }, colors = radarChipColors())
        }
    }
}

/** Full-screen live map: interactive, follow-me with recenter, layers, Targets, GPS. */
@Composable
fun FullScreenLiveMap(route: PlannedRoute?, isWalking: Boolean, onDismiss: () -> Unit) {
    var layers by remember { mutableStateOf(MapLayers()) }
    var follow by rememberSaveable { mutableStateOf(true) }
    var selected by remember { mutableStateOf<String?>(null) }
    var showTargets by remember { mutableStateOf(false) }
    val frame by rememberLiveFrame(route, layers.streets)
    val target = selected?.let { mac -> frame.targets.firstOrNull { it.mac == mac } }
    val highlight = remember(target, frame.sightings) {
        target?.let { t -> frame.sightings.filter { it.mac.equals(t.mac, true) } }.orEmpty()
    }
    val navBottom = rememberNavBarBottom()

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(NightRadar.BackgroundTop)) {
            RadarMap(
                Modifier.fillMaxSize(), frame.copy(highlight = highlight, highlightTarget = target), layers,
                follow = follow && target == null, interactive = true,
                onUserMoved = { follow = false }, onTargetTap = { selected = it },
            )
            Column(Modifier.fillMaxWidth().statusBarsPadding().padding(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onDismiss, modifier = Modifier.clip(CircleShape).background(NightRadar.SurfaceInset.copy(alpha = 0.9f))) {
                        Icon(Icons.Default.Close, contentDescription = "Close map", tint = NightRadar.TextPrimary)
                    }
                    Spacer(Modifier.width(8.dp))
                    MapPill(if (isWalking) "Live walk" else "Not walking", if (isWalking) NightRadar.Green else NightRadar.TextSecondary)
                    Spacer(Modifier.width(6.dp))
                    LiveSourcePills(frame)
                    Spacer(Modifier.weight(1f))
                    TextButton(
                        onClick = { showTargets = true },
                        modifier = Modifier.clip(RoundedCornerShape(50)).background(NightRadar.SurfaceInset.copy(alpha = 0.9f)),
                    ) { Text("Targets · ${formatCount(frame.targets.size)}", color = NightRadar.Cyan) }
                }
                Spacer(Modifier.height(6.dp))
                LayerChips(layers, { layers = it })
            }
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(start = 10.dp, end = 10.dp, top = 10.dp, bottom = 10.dp + navBottom)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                    NextTurnBanner(route, frame.me, Modifier.weight(1f, fill = false))
                    Spacer(Modifier.weight(1f))
                    if (!follow || target != null) {
                        SmallFloatingActionButton(
                            onClick = { follow = true; selected = null },
                            containerColor = NightRadar.SurfaceHigh, contentColor = NightRadar.Cyan,
                        ) { Icon(Icons.Default.MyLocation, contentDescription = "Recenter on me") }
                    }
                }
                Spacer(Modifier.height(8.dp))
                if (target != null) {
                    TargetDetailCard(target, highlight, frame.me, onClose = { selected = null })
                } else {
                    GpsStatusCard(isWalking)
                }
                Spacer(Modifier.height(18.dp)) // keeps the OSM attribution visible
            }
        }
    }
    if (showTargets) {
        TargetsDialog(
            title = "Targets · this walk",
            sightingsProvider = { frame.sightings },
            targets = frame.targets,
            here = frame.me?.position,
            onDismiss = { showTargets = false },
        )
    }
}
