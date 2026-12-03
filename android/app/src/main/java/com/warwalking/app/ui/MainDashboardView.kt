package com.warwalking.app.ui

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.warwalking.app.data.formatCount
import com.warwalking.app.data.pluralize
import com.warwalking.app.scanner.RadioBand
import com.warwalking.app.service.LiveScanEntry
import com.warwalking.app.service.LiveScanState
import com.warwalking.app.service.StepTracking
import com.warwalking.app.service.WalkPhase
import com.warwalking.app.service.WalkStatus
import com.warwalking.app.ui.theme.AnimatedCounter
import com.warwalking.app.ui.theme.BandChip
import com.warwalking.app.ui.theme.GaugeBar
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.NewBadge
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.PulsingDot
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.RadarView
import com.warwalking.app.ui.theme.SectionLabel
import com.warwalking.app.ui.theme.SignalBars
import com.warwalking.app.ui.theme.StatTile

/** A row counts as "new" for this long after it first shows up in the list. */
private const val NEW_BADGE_MS = 10_000L

@Composable
fun MainDashboardView(
    currentStreak: Int,
    walkStatus: WalkStatus,
    healthConnectReady: Boolean?,
    onStartWalk: () -> Unit,
    onStopWalk: () -> Unit,
    onEnableSteps: () -> Unit,
    plannedRoute: com.warwalking.app.routes.PlannedRoute? = null,
) {
    val scanEntries by LiveScanState.entries.collectAsState()
    val context = LocalContext.current
    val mapSettings by com.warwalking.app.map.MapPrefs.settings(context).collectAsState()
    var fullMap by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf(false) }
    var showTargets by remember { androidx.compose.runtime.mutableStateOf(false) }
    val isWalking = walkStatus.phase == WalkPhase.WALKING

    // While a walk runs the service reports why steps are or aren't counted;
    // between walks, the permission alone decides whether to offer "Turn on".
    val stepTracking = if (walkStatus.phase == WalkPhase.IDLE) {
        val permitted = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.ACTIVITY_RECOGNITION) ==
            PackageManager.PERMISSION_GRANTED
        if (permitted) StepTracking.UNKNOWN else StepTracking.NO_PERMISSION
    } else {
        walkStatus.stepTracking
    }

    val header: @Composable () -> Unit = { DashboardHeader(currentStreak) }
    val heroMap = mapSettings.heroMap
    val scope: @Composable (Modifier) -> Unit = { mod ->
        HeroControls(
            heroMap = heroMap,
            count = walkStatus.apCount,
            onToggle = { on -> com.warwalking.app.map.MapPrefs.update(context) { it.copy(heroMap = on) } },
            onTargets = { showTargets = true },
        )
        if (heroMap) {
            val frame by rememberLiveFrame(plannedRoute, streets = true)
            WalkMapCard(
                frame = frame, route = plannedRoute, apCount = walkStatus.apCount,
                stepsText = if (stepTracking == StepTracking.COUNTING) "${formatCount(walkStatus.liveSteps)} steps" else null,
                modifier = mod.fillMaxWidth(), onExpand = { fullMap = true },
            )
        } else {
            ScopeRow(scanEntries, isWalking, walkStatus, stepTracking, onEnableSteps, mod)
        }
        Spacer(Modifier.height(8.dp))
        GpsStatusCard(isWalking)
    }
    val button: @Composable () -> Unit = {
        Spacer(Modifier.height(12.dp))
        StartStopButton(walkStatus.phase, onStartWalk, onStopWalk)
        Spacer(Modifier.height(12.dp))
    }
    val metrics: @Composable () -> Unit = {
        BandCountsRow(walkStatus)
        ScannerStatusCard()
        if (heroMap && stepTracking == StepTracking.NO_PERMISSION) {
            TextButton(onClick = onEnableSteps) { Text("Live steps are off · Turn on", color = NightRadar.Cyan, style = MaterialTheme.typography.labelLarge) }
        }
        PointsEstimate(isWalking, walkStatus, stepTracking, healthConnectReady)
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth > maxHeight && maxWidth >= 560.dp
        val scopeHeight = when {
            heroMap && maxHeight >= 760.dp -> 230.dp
            heroMap -> 190.dp
            maxHeight >= 760.dp -> 196.dp
            else -> 168.dp
        }
        when {
            // Landscape / large screens: radar, controls and numbers on the
            // left, the live list gets the full height on the right.
            wide -> Row(Modifier.fillMaxSize().padding(16.dp)) {
                Column(Modifier.weight(1f).fillMaxHeight().verticalScroll(rememberScrollState())) {
                    header()
                    scope(Modifier.height(200.dp))
                    button()
                    metrics()
                }
                Spacer(Modifier.width(16.dp))
                LiveScanPanel(scanEntries, isWalking, Modifier.weight(1f).fillMaxHeight())
            }
            // Tall enough: live list fills the rest.
            maxHeight >= 640.dp -> Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 12.dp)) {
                header()
                scope(Modifier.height(scopeHeight))
                button()
                metrics()
                Spacer(Modifier.height(10.dp))
                LiveScanPanel(scanEntries, isWalking, Modifier.weight(1f).fillMaxWidth())
            }
            // Short windows or large font scales: scroll instead of letting
            // the weighted list collapse and push the numbers off-screen.
            else -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)) {
                header()
                scope(Modifier.height(if (heroMap) 220.dp else 168.dp))
                button()
                metrics()
                Spacer(Modifier.height(10.dp))
                LiveScanPanel(scanEntries, isWalking, Modifier.fillMaxWidth().height(260.dp))
            }
        }
    }
    if (fullMap) FullScreenLiveMap(plannedRoute, isWalking, onDismiss = { fullMap = false })
    if (showTargets) LiveTargetsDialog(onDismiss = { showTargets = false })
}

/** Targets for the walk in progress (or the last one), refreshed about once a second. */
@Composable
private fun LiveTargetsDialog(onDismiss: () -> Unit) {
    val frame by rememberLiveFrame(null, streets = false)
    TargetsDialog("Targets · this walk", { frame.sightings }, frame.targets, frame.me?.position, onDismiss)
}

@Composable
private fun HeroControls(heroMap: Boolean, count: Int, onToggle: (Boolean) -> Unit, onTargets: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(
            "TARGETS" + if (count > 0) " · ${formatCount(count)}" else "",
            style = RadarText.sectionLabel.copy(fontSize = 10.sp),
            color = NightRadar.Cyan,
            modifier = Modifier.clip(RoundedCornerShape(50)).background(NightRadar.SurfaceInset)
                .border(1.dp, NightRadar.Cyan.copy(alpha = 0.4f), RoundedCornerShape(50))
                .clickable(onClickLabel = "Open targets", onClick = onTargets)
                .padding(horizontal = 12.dp, vertical = 6.dp),
        )
        Spacer(Modifier.weight(1f))
        HeroToggle(heroMap, onToggle)
    }
}

/** App name on the left, streak flame chip on the right. */
@Composable
private fun DashboardHeader(currentStreak: Int) {
    Row(
        Modifier.fillMaxWidth().padding(bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        // The wordmark always stays on one line; on narrow phones the streak chip shrinks.
        Text(
            "WARWALKER",
            style = RadarText.sectionLabel.copy(fontSize = 15.sp, lineHeight = 18.sp, letterSpacing = 2.sp),
            color = NightRadar.TextPrimary,
            maxLines = 1,
            softWrap = false,
            modifier = Modifier.padding(end = 10.dp),
        )
        StreakBanner(currentStreak, Modifier.weight(1f, fill = false))
    }
}

@Composable
private fun StreakBanner(currentStreak: Int, modifier: Modifier = Modifier) {
    val hot = currentStreak > 0
    val edge = if (hot) NightRadar.DangerEnd else NightRadar.TextSecondary
    Row(
        modifier
            .clip(RoundedCornerShape(50))
            .background(
                if (hot) Brush.horizontalGradient(listOf(NightRadar.Danger.copy(alpha = 0.22f), NightRadar.Gold.copy(alpha = 0.14f)))
                else Brush.horizontalGradient(listOf(NightRadar.Surface, NightRadar.Surface))
            )
            .border(1.dp, edge.copy(alpha = 0.45f), RoundedCornerShape(50))
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("🔥", fontSize = 15.sp, modifier = Modifier.clearAndSetSemantics {})
        Spacer(Modifier.width(6.dp))
        Text(
            "$currentStreak-day",
            style = RadarText.smallNumber.copy(fontSize = 13.sp, lineHeight = 16.sp),
            color = if (hot) NightRadar.Gold else NightRadar.TextPrimary,
            maxLines = 1,
            softWrap = false,
        )
        Text(
            " streak", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Radar scope beside the two headline tiles (networks found, live steps). */
@Composable
private fun ScopeRow(
    entries: List<LiveScanEntry>,
    isWalking: Boolean,
    walkStatus: WalkStatus,
    stepTracking: StepTracking,
    onEnableSteps: () -> Unit,
    modifier: Modifier,
) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        RadarView(entries, isWalking, Modifier.fillMaxHeight().aspectRatio(1f))
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            StatTile(
                label = "APs Discovered",
                value = formatCount(walkStatus.apCount),
                accent = NightRadar.Green,
                valueStyle = RadarText.bigNumber.copy(fontSize = 30.sp, lineHeight = 34.sp),
                modifier = Modifier.fillMaxWidth().weight(1f).semantics(mergeDescendants = true) {},
            )
            StepsTile(walkStatus.liveSteps, stepTracking, onEnableSteps, Modifier.fillMaxWidth().weight(1f))
        }
    }
}

@Composable
private fun StepsTile(liveSteps: Int, stepTracking: StepTracking, onEnableSteps: () -> Unit, modifier: Modifier) {
    when (stepTracking) {
        StepTracking.NO_PERMISSION -> StatTile(
            label = "Live Steps", value = "Off", accent = NightRadar.Cyan,
            modifier = modifier.semantics(mergeDescendants = true) {},
        ) {
            TextButton(onClick = onEnableSteps, contentPadding = PaddingValues(0.dp), modifier = Modifier.height(28.dp)) {
                Text("Turn on", color = NightRadar.Cyan, style = MaterialTheme.typography.labelLarge)
            }
        }
        StepTracking.NO_SENSOR -> StatTile(
            label = "Live Steps", value = "--", accent = NightRadar.Cyan, sub = "No step sensor",
            modifier = modifier.semantics(mergeDescendants = true) {},
        )
        StepTracking.COUNTING, StepTracking.UNKNOWN -> StatTile(
            label = "Live Steps", value = formatCount(liveSteps), accent = NightRadar.Cyan,
            modifier = modifier.semantics(mergeDescendants = true) {},
        )
    }
}

@Composable
private fun PointsEstimate(
    isWalking: Boolean,
    walkStatus: WalkStatus,
    stepTracking: StepTracking,
    healthConnectReady: Boolean?,
) {
    AnimatedVisibility(
        visible = isWalking,
        enter = fadeIn() + expandVertically(),
        exit = fadeOut() + shrinkVertically()
    ) {
        Column(
            Modifier.fillMaxWidth().padding(top = 8.dp).semantics(mergeDescendants = true) {},
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            val counting = stepTracking == StepTracking.COUNTING
            Row(verticalAlignment = Alignment.CenterVertically) {
                SectionLabel("Current Est. Points")
                Spacer(Modifier.width(8.dp))
                AnimatedCounter(
                    if (counting) formatCount(walkStatus.liveSteps.toLong() * walkStatus.apCount) else "--",
                    RadarText.number.copy(fontSize = 20.sp, lineHeight = 24.sp),
                    NightRadar.Gold,
                )
            }
            val note = when {
                !counting -> "Points need step counting."
                healthConnectReady != true -> "Estimate only: saved points need Health Connect step data."
                else -> null
            }
            if (note != null) {
                Text(
                    note,
                    style = MaterialTheme.typography.bodySmall,
                    color = NightRadar.TextSecondary,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 2.dp)
                )
            }
        }
    }
}

@Composable
private fun StartStopButton(phase: WalkPhase, onStartWalk: () -> Unit, onStopWalk: () -> Unit) {
    GradientButton(
        text = when (phase) {
            WalkPhase.WALKING -> "STOP WALK"
            WalkPhase.SAVING -> "SAVING..."
            WalkPhase.IDLE -> "START WALK"
        },
        onClick = {
            when (phase) {
                WalkPhase.WALKING -> onStopWalk()
                WalkPhase.IDLE -> onStartWalk()
                WalkPhase.SAVING -> Unit
            }
        },
        icon = if (phase == WalkPhase.WALKING) Icons.Default.Stop else Icons.Default.PlayArrow,
        enabled = phase != WalkPhase.SAVING,
        loading = phase == WalkPhase.SAVING,
        destructive = phase == WalkPhase.WALKING,
        height = 60.dp,
        textStyle = RadarText.sectionLabel.copy(fontSize = 18.sp, lineHeight = 22.sp, letterSpacing = 2.sp),
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun LiveScanPanel(entries: List<LiveScanEntry>, isWalking: Boolean, modifier: Modifier = Modifier) {
    // When each MAC first showed up in this list (UI-only, for the NEW badge).
    val firstShown = remember { mutableStateMapOf<String, Long>() }
    RadarCard(modifier = modifier, contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (isWalking) PulsingDot(NightRadar.Green, size = 6.dp)
            SectionLabel(if (isWalking) "LIVE SCAN" else "LAST SCAN", color = if (isWalking) NightRadar.Green else NightRadar.TextSecondary)
            Spacer(Modifier.weight(1f))
            if (entries.isNotEmpty()) {
                Text("${entries.size} nearby", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
            }
        }
        Spacer(Modifier.height(4.dp))

        if (entries.isEmpty()) {
            Box(Modifier.fillMaxSize().heightIn(min = 60.dp).padding(bottom = 10.dp), contentAlignment = Alignment.Center) {
                Text(
                    if (isWalking) "Scanning..." else "Start a walk to see nearby networks appear here.",
                    color = NightRadar.TextSecondary,
                    style = MaterialTheme.typography.bodySmall,
                    textAlign = TextAlign.Center,
                )
            }
        } else {
            val now = System.currentTimeMillis()
            LazyColumn(contentPadding = PaddingValues(bottom = 8.dp)) {
                items(entries, key = { it.mac }) { entry ->
                    val first = firstShown.getOrPut(entry.mac) { now }
                    ScanEntryRow(entry, isNew = isWalking && now - first < NEW_BADGE_MS)
                }
            }
        }
    }
}

@Composable
private fun ScanEntryRow(entry: LiveScanEntry, isNew: Boolean) {
    val wire = entry.band ?: if (entry.type == "BLE") "ble" else null
    val color = NightRadar.band(wire)
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.width(3.dp).height(30.dp).clip(RoundedCornerShape(50)).background(color))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    entry.ssid.ifBlank { "(hidden)" },
                    style = MaterialTheme.typography.bodyMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    color = if (entry.ssid.isBlank()) NightRadar.TextSecondary else NightRadar.TextPrimary,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (isNew) {
                    Spacer(Modifier.width(6.dp))
                    NewBadge()
                }
            }
            Text(
                entry.mac + if (entry.source == "scanner") "  ·  Pi" else "",
                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                color = NightRadar.TextSecondary,
                maxLines = 1,
            )
        }
        Spacer(Modifier.width(8.dp))
        BandChip(wire, label = if (wire == null) entry.type else null)
        Spacer(Modifier.width(8.dp))
        SignalBars(entry.rssi, color)
        Text(
            "${entry.rssi}dBm",
            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
            color = NightRadar.TextSecondary,
            textAlign = TextAlign.End,
            maxLines = 1,
            modifier = Modifier.width(52.dp),
        )
    }
}

/** Unique networks per band this walk (phone + Pi scanner), plus distance. */
@Composable
private fun BandCountsRow(walkStatus: WalkStatus) {
    if (walkStatus.phase == WalkPhase.IDLE && walkStatus.bandCounts.isEmpty()) return
    val miles by com.warwalking.app.scanner.UnitsPref.useMiles(LocalContext.current).collectAsState()
    val max = (walkStatus.bandCounts.values.maxOrNull() ?: 0).coerceAtLeast(1)
    RadarCard(
        modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            RadioBand.entries.forEach { band ->
                val count = walkStatus.bandCounts[band] ?: 0
                val color = NightRadar.band(band.wire)
                Column(Modifier.weight(1f)) {
                    Text(band.label, style = RadarText.sectionLabel.copy(fontSize = 10.sp, letterSpacing = 0.6.sp), color = color, maxLines = 1)
                    AnimatedCounter(formatCount(count), RadarText.smallNumber, NightRadar.TextPrimary)
                    Spacer(Modifier.height(4.dp))
                    GaugeBar(count.toFloat() / max, color)
                }
            }
            Column(Modifier.weight(1.2f), horizontalAlignment = Alignment.End) {
                Text("DISTANCE", style = RadarText.sectionLabel.copy(fontSize = 10.sp, letterSpacing = 0.6.sp), color = NightRadar.TextSecondary, maxLines = 1)
                AnimatedCounter(formatDistance(walkStatus.distanceM, miles), RadarText.smallNumber, NightRadar.TextPrimary)
            }
        }
    }
}

/** Pi scanner link, battery, GPS and Wi-Fi adapter state; hidden until a scanner is paired. */
@Composable
private fun ScannerStatusCard() {
    val context = LocalContext.current
    val paired by com.warwalking.app.scanner.ScannerPrefs.paired(context).collectAsState()
    val state by com.warwalking.app.scanner.ScannerLink.state.collectAsState()
    if (paired == null) return
    val status = state.status
    val link = state.link
    val connected = link == com.warwalking.app.scanner.ScannerLinkState.CONNECTED
    // Green linked, amber connecting, red down.
    val dotColor = when (link) {
        com.warwalking.app.scanner.ScannerLinkState.CONNECTED -> NightRadar.Green
        com.warwalking.app.scanner.ScannerLinkState.CONNECTING -> NightRadar.Amber
        else -> NightRadar.Danger
    }
    RadarCard(
        modifier = Modifier.fillMaxWidth().padding(top = 8.dp).semantics(mergeDescendants = true) {},
        borderColor = if (connected) NightRadar.Border else dotColor.copy(alpha = 0.6f),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            PulsingDot(dotColor, pulse = link != com.warwalking.app.scanner.ScannerLinkState.DISCONNECTED, size = 6.dp)
            Spacer(Modifier.width(4.dp))
            Text(
                "SCANNER · " + when (link) {
                    com.warwalking.app.scanner.ScannerLinkState.CONNECTED -> "CONNECTED"
                    com.warwalking.app.scanner.ScannerLinkState.CONNECTING -> "CONNECTING"
                    else -> "DISCONNECTED"
                },
                style = RadarText.sectionLabel,
                color = dotColor,
            )
        }
        if (connected && status != null) {
            val profile = com.warwalking.app.scanner.ScannerProfile.from(state.hello)
            val battery = status.battery?.let { "$it%${if (status.charging) " charging" else ""}" } ?: "battery --"
            val lite = profile.liteSummary
            if (lite != null) {
                // Lite scanner (onboard radios, no GPS / 6E stick): how it is built, not a fault.
                Text("$battery · $lite", style = MaterialTheme.typography.bodySmall, color = NightRadar.TextPrimary)
            } else {
                val gps = status.gps
                val gpsText = when {
                    gps == null -> "no GPS"
                    gps.fix >= 2 -> "GPS ${gps.fix}D · ${gps.sats} sats"
                    else -> "GPS searching · ${gps.sats} sats"
                }
                Text(
                    "$battery · $gpsText · Wi-Fi 6E adapter ${if (status.adapter) "OK" else "missing"}",
                    style = MaterialTheme.typography.bodySmall,
                    color = NightRadar.TextPrimary,
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(top = 2.dp)) {
                Text("Scanner saw:", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
                profile.visibleBands.map { it.wire }.forEach { w ->
                    Text(
                        "${if (w == "ble") "BLE" else w} ${status.radios[w] ?: 0}",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = NightRadar.band(w),
                    )
                }
            }
        }
    }
}
