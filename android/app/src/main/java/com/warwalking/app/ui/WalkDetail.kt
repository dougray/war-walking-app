package com.warwalking.app.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DeleteForever
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.decodeRoutePoints
import com.warwalking.app.data.formatCount
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.share.ShareCardRenderer
import com.warwalking.app.share.toShareCard
import com.warwalking.app.map.Sighting
import com.warwalking.app.map.SightingStore
import com.warwalking.app.map.Targets
import com.warwalking.app.network.UploadQueue
import com.warwalking.app.network.UploadState
import com.warwalking.app.scanner.UnitsPref
import com.warwalking.app.storage.RunLog
import com.warwalking.app.training.TrackCodec
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import com.warwalking.app.ui.theme.StatChip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private val WHEN = DateTimeFormatter.ofPattern("EEE MMM d, h:mm a")

fun WalkSessionEntity.trackLatLon(): List<LatLon> {
    val track = TrackCodec.decodeTrack(trackPoints)
    return if (track.isNotEmpty()) track.map { LatLon(it.lat, it.lon) } else decodeRoutePoints().map { LatLon(it.first, it.second) }
}

/** This walk's saved sightings (empty for walks saved before maps). */
@Composable
fun rememberWalkSightings(startTime: Long): List<Sighting> {
    val context = LocalContext.current
    val state by produceState(emptyList<Sighting>(), startTime) {
        value = withContext(Dispatchers.IO) { SightingStore.load(context, startTime) }
    }
    return state
}

/**
 * The end-of-walk summary ([isSummary]) and History's walk detail: a real
 * map of the walk (track + network dots, band filter, signal coverage),
 * stats, the WiGLE upload with live state, Targets, and the Run log.
 */
@Composable
fun WalkDetailDialog(
    sessionId: Long,
    viewModel: HistoryViewModel,
    isSummary: Boolean,
    onDismiss: () -> Unit,
    onAddKey: () -> Unit,
) {
    val sessions by viewModel.sessions.collectAsState()
    val uploading by viewModel.uploading.collectAsState()
    val signedIn by viewModel.signedIn.collectAsState()
    val checking by viewModel.checking.collectAsState()
    val session = sessions.firstOrNull { it.id == sessionId } ?: return
    val context = LocalContext.current
    val miles by UnitsPref.useMiles(context).collectAsState()
    val sightings = rememberWalkSightings(session.startTime)
    val track = remember(session.trackPoints, session.routePoints) { session.trackLatLon() }
    val targets = remember(sightings) { Targets.build(sightings) }
    val fit = remember(track, targets) { BBox.of(track + targets.map { it.position })?.expand(30.0) }
    var layers by remember { mutableStateOf(MapLayers(streets = false)) }
    var showTargets by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<String?>(null) }
    val target = selected?.let { m -> targets.firstOrNull { it.mac == m } }
    val highlight = remember(target) { target?.let { t -> sightings.filter { it.mac.equals(t.mac, true) } }.orEmpty() }

    val navBottom = rememberNavBarBottom()
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(NightRadar.backgroundBrush).padding(bottom = navBottom)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onDismiss) { Icon(Icons.Default.Close, contentDescription = "Close", tint = NightRadar.TextPrimary) }
                Column(Modifier.weight(1f)) {
                    SectionLabel((if (isSummary) "Walk complete" else "Walk") + if (session.simulated == true) " · Simulated" else "",
                        color = if (session.simulated == true) NightRadar.Amber else NightRadar.Green)
                    Text(
                        session.title?.takeIf { it.isNotBlank() } ?: Instant.ofEpochMilli(session.startTime).atZone(ZoneId.systemDefault()).format(WHEN),
                        style = MaterialTheme.typography.titleMedium, maxLines = 1,
                    )
                }
            }
            Box(Modifier.fillMaxWidth().height(300.dp)) {
                if (track.size < 2 && targets.isEmpty()) {
                    Box(Modifier.fillMaxSize().background(NightRadar.SurfaceInset), contentAlignment = Alignment.Center) {
                        Text("No GPS track was recorded on this walk.", color = NightRadar.TextSecondary, style = MaterialTheme.typography.bodySmall)
                    }
                } else {
                    RadarMap(
                        Modifier.fillMaxSize(),
                        MapFrame(track = track, targets = targets, sightings = sightings, highlight = highlight, highlightTarget = target),
                        layers, fitTo = fit, onTargetTap = { selected = it },
                    )
                }
                Column(Modifier.align(Alignment.TopStart).padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    BandFilterChips(layers.dotBands) { layers = layers.copy(dotBands = it) }
                    if (sightings.isNotEmpty()) LayerChips(layers, { layers = it }, showStreets = false)
                }
            }
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (target != null) TargetDetailCard(target, highlight, null, onClose = { selected = null })
                WalkStats(session, miles)
                GradientButton(
                    "Share run card",
                    onClick = {
                        val data = session.toShareCard(
                            sessions, track, miles, MapPrefs.settings(context).value.shareHidesEnds,
                            Instant.ofEpochMilli(session.startTime).atZone(ZoneId.systemDefault()).format(WHEN), "WarWalker run",
                        )
                        ShareCardRenderer.share(context, data)
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                WigleUploadCard(
                    session = session,
                    state = UploadQueue.state(session, session.id in uploading, signedIn == true),
                    checking = checking,
                    onUpload = { viewModel.upload(session) },
                    onCheck = { viewModel.checkWigle() },
                    onAddKey = onAddKey,
                )
                RadarCard(Modifier.fillMaxWidth(), onClick = { showTargets = true }, onClickLabel = "Open targets") {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            SectionLabel("Targets", color = NightRadar.Cyan)
                            Text(
                                if (targets.isEmpty()) "No geotagged networks saved for this walk."
                                else "${formatCount(targets.size)} networks · ${formatCount(targets.count { it.isNew })} new · ${formatCount(targets.count { it.open })} open",
                                style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary,
                            )
                        }
                        Text("Search  ›", color = NightRadar.Cyan, style = MaterialTheme.typography.labelLarge)
                    }
                }
                RunLogCard(session.startTime, key = session)
                DeleteWalkCard(uploading = session.id in uploading, onDelete = { confirmDelete = true })
                Spacer(Modifier.height(12.dp))
            }
        }
    }
    if (showTargets) {
        TargetsDialog("Targets", { sightings }, targets, null, onDismiss = { showTargets = false })
    }
    if (confirmDelete) {
        DeleteWalkDialog(
            deleting = deleting,
            onCancel = { if (!deleting) confirmDelete = false },
            onConfirm = {
                if (deleting) return@DeleteWalkDialog
                deleting = true
                viewModel.deleteWalk(session) { confirmDelete = false; onDismiss() }
            },
        )
    }
}

/** Bottom of the walk detail: the destructive "Delete walk" action (confirmed first). */
@Composable
private fun DeleteWalkCard(uploading: Boolean, onDelete: () -> Unit) {
    RadarCard(Modifier.fillMaxWidth(), borderColor = NightRadar.Danger.copy(alpha = 0.35f)) {
        SectionLabel("Delete walk", color = NightRadar.Danger)
        Text(
            if (uploading) "Wait for the WiGLE upload to finish before deleting this walk."
            else "Removes this walk and its files from this phone.",
            style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary,
            modifier = Modifier.padding(top = 4.dp, bottom = 10.dp),
        )
        GradientButton(
            "Delete walk", onClick = onDelete, modifier = Modifier.fillMaxWidth(),
            icon = Icons.Default.DeleteForever, destructive = true, enabled = !uploading,
        )
    }
}

/** "Delete this walk?": says exactly what goes, what stays, and that it can't be undone. */
@Composable
private fun DeleteWalkDialog(deleting: Boolean, onCancel: () -> Unit, onConfirm: () -> Unit) {
    Dialog(onDismissRequest = onCancel) {
        RadarCard(Modifier.fillMaxWidth(), borderColor = NightRadar.Danger.copy(alpha = 0.5f), contentPadding = PaddingValues(20.dp)) {
            SectionLabel("Delete walk", color = NightRadar.Danger)
            Text("Delete this walk?", style = MaterialTheme.typography.titleMedium, color = NightRadar.TextPrimary, modifier = Modifier.padding(top = 4.dp))
            Spacer(Modifier.height(10.dp))
            Text(
                "This deletes the walk, its track, its local scan file and its run log from this phone. " +
                    "Anything already uploaded to WiGLE or Strava stays there.",
                style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary,
            )
            Spacer(Modifier.height(8.dp))
            Text("This can't be undone.", style = MaterialTheme.typography.bodySmall, color = NightRadar.Danger)
            Spacer(Modifier.height(16.dp))
            GradientButton(
                "Delete walk", onClick = onConfirm, modifier = Modifier.fillMaxWidth(),
                destructive = true, loading = deleting,
            )
            TextButton(onClick = onCancel, enabled = !deleting, modifier = Modifier.fillMaxWidth().padding(top = 4.dp)) {
                Text("Cancel", color = NightRadar.Cyan)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WalkStats(s: WalkSessionEntity, miles: Boolean) {
    RadarCard(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth()) {
            BigStat("Networks", formatCount(s.apDiscovered), NightRadar.Green, Modifier.weight(1f))
            BigStat("Distance", s.distanceM?.let { formatDistance(it, miles) } ?: "--", NightRadar.Cyan, Modifier.weight(1f))
            val mins = ((s.endTime - s.startTime) / 60_000).coerceAtLeast(0)
            BigStat("Time", if (mins >= 60) "${mins / 60}h ${mins % 60}m" else "${mins}m", NightRadar.TextPrimary, Modifier.weight(1f))
        }
        Spacer(Modifier.height(10.dp))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (s.wifi24Count != null) {
                StatChip("2.4", "${s.wifi24Count}", NightRadar.Band24)
                StatChip("5", "${s.wifi5Count ?: 0}", NightRadar.Band5)
                StatChip("6", "${s.wifi6Count ?: 0}", NightRadar.Band6)
                StatChip("BLE", "${s.bleCount ?: 0}", NightRadar.BandBle)
            }
            s.newToMe?.let { StatChip("New to you", "$it", NightRadar.Gold) }
            s.newToWigle?.let { StatChip("New to WiGLE", "$it", NightRadar.Gold) }
            if (s.usedScanner == true) StatChip("Pi", "scanner", NightRadar.Band6)
            if (s.simulated == true) StatChip("Simulated", "test data", NightRadar.Amber)
        }
    }
}

@Composable
private fun BigStat(label: String, value: String, color: Color, modifier: Modifier) {
    Column(modifier) {
        SectionLabel(label)
        Text(value, style = RadarText.number.copy(fontSize = 22.sp, lineHeight = 26.sp), color = color, maxLines = 1)
    }
}

/**
 * WiGLE section with live state: uploading -> uploaded (transaction id) ->
 * processed results; failed with the reason and Retry; "Add your WiGLE key"
 * when there is none.
 */
@Composable
fun WigleUploadCard(
    session: WalkSessionEntity,
    state: UploadState,
    checking: Boolean,
    onUpload: () -> Unit,
    onCheck: () -> Unit,
    onAddKey: () -> Unit,
) {
    val context = LocalContext.current
    // While WiGLE is still processing, look again every 30 s (10 tries) while this is on screen.
    if (state == UploadState.UPLOADED && session.wigleTransId != "UPLOADED") {
        LaunchedEffect(session.id) {
            repeat(10) { delay(30_000); onCheck() }
        }
    }
    val accent = when (state) {
        UploadState.PROCESSED, UploadState.UPLOADED -> NightRadar.Green
        UploadState.FAILED -> NightRadar.Danger
        UploadState.NEEDS_KEY, UploadState.WAITING -> NightRadar.Amber
        UploadState.UPLOADING -> NightRadar.Cyan
        UploadState.SIMULATED -> NightRadar.Amber
        else -> NightRadar.TextSecondary
    }
    RadarCard(Modifier.fillMaxWidth(), borderColor = accent.copy(alpha = 0.5f)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            val icon = when (state) {
                UploadState.PROCESSED -> Icons.Default.Verified
                UploadState.UPLOADED -> Icons.Default.CloudDone
                UploadState.FAILED -> Icons.Default.ErrorOutline
                UploadState.NEEDS_KEY -> Icons.Default.Key
                UploadState.NOTHING, UploadState.NOT_KEPT, UploadState.SIMULATED -> Icons.Default.CloudOff
                else -> Icons.Default.CloudUpload
            }
            if (state == UploadState.UPLOADING) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = accent)
            else Icon(icon, contentDescription = null, tint = accent, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                SectionLabel("WiGLE upload", color = accent)
                Text(
                    when (state) {
                        UploadState.UPLOADING -> "Uploading to WiGLE..."
                        UploadState.UPLOADED -> "Uploaded. WiGLE is processing it."
                        UploadState.PROCESSED -> "Processed by WiGLE"
                        UploadState.FAILED -> "Upload failed"
                        UploadState.NEEDS_KEY -> "Add your WiGLE key to upload"
                        UploadState.WAITING -> "Waiting to upload"
                        UploadState.NOTHING -> "Nothing to upload: no networks were found."
                        UploadState.NOT_KEPT -> "Not uploaded. This walk's scan data wasn't kept."
                        UploadState.SIMULATED -> "Simulated walk: never uploaded"
                    },
                    style = MaterialTheme.typography.bodyMedium, color = NightRadar.TextPrimary,
                )
            }
        }
        val muted = MaterialTheme.typography.labelSmall
        when (state) {
            UploadState.UPLOADED, UploadState.PROCESSED -> {
                session.wigleTransId?.takeIf { it != "UPLOADED" }?.let {
                    Text("Transaction $it", style = muted.copy(fontFamily = FontFamily.Monospace), color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 6.dp))
                }
                if (state == UploadState.PROCESSED) {
                    Text("${formatCount(session.newToWigle ?: 0)} networks were new to WiGLE.",
                        style = RadarText.smallNumber, color = NightRadar.Gold, modifier = Modifier.padding(top = 4.dp))
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("WiGLE results usually appear within a few minutes.", style = muted, color = NightRadar.TextSecondary, modifier = Modifier.weight(1f))
                        TextButton(onClick = onCheck, enabled = !checking) { Text(if (checking) "Checking..." else "Check now", color = NightRadar.Cyan) }
                    }
                }
                TextButton(onClick = {
                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://wigle.net/uploads")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }, contentPadding = PaddingValues(0.dp)) { Text("See it on wigle.net", color = NightRadar.Cyan) }
            }
            UploadState.FAILED -> {
                Text(session.syncError ?: "", style = muted, color = NightRadar.Danger, modifier = Modifier.padding(top = 6.dp))
                Text("The scan data stays on this phone until it uploads.", style = muted, color = NightRadar.TextSecondary)
                Spacer(Modifier.height(8.dp))
                GradientButton("Retry upload", onClick = onUpload, modifier = Modifier.fillMaxWidth())
            }
            UploadState.NEEDS_KEY -> {
                Text("The scan data is saved on this phone. Add your WiGLE API Name and Token (wigle.net > Account > API), then upload.",
                    style = muted, color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 6.dp))
                Spacer(Modifier.height(8.dp))
                GradientButton("Add your WiGLE key", onClick = onAddKey, modifier = Modifier.fillMaxWidth())
            }
            UploadState.SIMULATED -> {
                Text("Recorded with a simulated scanner (invented networks and GPS). It is never sent to WiGLE or Strava and doesn't count toward streaks, points or coverage.",
                    style = muted, color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 6.dp))
            }
            UploadState.WAITING -> {
                Text("Set to upload on Wi-Fi only, or not tried yet.", style = muted, color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 6.dp))
                Spacer(Modifier.height(8.dp))
                GradientButton("Upload now", onClick = onUpload, modifier = Modifier.fillMaxWidth())
            }
            else -> Unit
        }
    }
}

/** "Run log": the walk's plain-text diary; view it all or share it. */
@Composable
fun RunLogCard(walkStartMs: Long, key: Any?) {
    val context = LocalContext.current
    val text by produceState<String?>(null, walkStartMs, key) {
        value = withContext(Dispatchers.IO) { RunLog.read(context, walkStartMs) }
    }
    var expanded by remember { mutableStateOf(false) }
    RadarCard(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionLabel("Run log", color = NightRadar.TextSecondary, modifier = Modifier.weight(1f))
            if (text != null) {
                TextButton(onClick = { expanded = !expanded }) { Text(if (expanded) "Less" else "View all", color = NightRadar.Cyan) }
                TextButton(onClick = {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                        .putExtra(Intent.EXTRA_SUBJECT, "WarWalker run log")
                        .putExtra(Intent.EXTRA_TEXT, text)
                    context.startActivity(Intent.createChooser(send, "Share run log").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }) { Text("Share", color = NightRadar.Cyan) }
            }
        }
        val lines = text?.lines().orEmpty()
        if (lines.isEmpty()) {
            Text("No run log for this walk (walks saved before run logs have none).", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
        } else {
            Text("Start/stop, GPS fix found/lost, scanner link, uploads and a heartbeat each minute. Never includes locations.",
                style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
            Spacer(Modifier.height(6.dp))
            val shown = if (expanded) lines else lines.takeLast(6)
            Column(
                Modifier.fillMaxWidth().clip(androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).background(NightRadar.SurfaceInset)
                    .padding(8.dp).heightIn(max = if (expanded) 2000.dp else 200.dp)
                    .horizontalScroll(rememberScrollState()),
            ) {
                shown.forEach { Text(it, fontFamily = FontFamily.Monospace, fontSize = 10.sp, lineHeight = 13.sp, color = NightRadar.TextPrimary, softWrap = false) }
            }
        }
    }
}
