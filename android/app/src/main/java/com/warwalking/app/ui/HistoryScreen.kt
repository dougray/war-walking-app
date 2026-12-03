package com.warwalking.app.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.DirectionsRun
import androidx.compose.material3.Icon
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.unit.sp
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import com.warwalking.app.ui.theme.StatChip
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.decodeRoutePoints
import com.warwalking.app.data.summary
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.cos
import kotlin.math.min

private val displayTimeFormat: DateTimeFormatter = DateTimeFormatter.ofPattern("MMM d, h:mm a")

@Composable
fun HistoryScreen(viewModel: HistoryViewModel, onAddKey: () -> Unit = {}) {
    val sessions by viewModel.sessions.collectAsState()
    val signedIn by viewModel.signedIn.collectAsState()
    val uploading by viewModel.uploading.collectAsState()
    val stravaConnected by viewModel.stravaConnected.collectAsState()
    val stravaBusy by viewModel.stravaBusy.collectAsState()
    var editing by remember { mutableStateOf<WalkSessionEntity?>(null) }
    var detail by remember { mutableStateOf<Long?>(null) }
    val queue = remember(sessions, uploading, signedIn) {
        com.warwalking.app.network.UploadQueue.summary(sessions, uploading, signedIn == true)
    }

    if (sessions.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
            Text(
                "Your completed walks will show up here after your first walk.",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
        }
    } else {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (!queue.isEmpty) item(key = "uploads") { UploadsCard(queue, signedIn == true, viewModel::uploadAll, onAddKey) }
            item { SectionLabel("History · ${sessions.size} walks", Modifier.padding(start = 4.dp, bottom = 2.dp)) }
            items(sessions, key = { it.id }) { session ->
                HistorySessionCard(
                    session = session,
                    signedIn = signedIn == true,
                    isUploading = session.id in uploading,
                    onRename = { editing = session },
                    onUpload = { viewModel.upload(session) },
                    stravaConnected = stravaConnected,
                    stravaBusy = session.id in stravaBusy,
                    onStrava = { viewModel.sendToStrava(session) },
                    onOpen = { detail = session.id },
                )
            }
        }
    }

    detail?.let { id ->
        WalkDetailDialog(id, viewModel, isSummary = false, onDismiss = { detail = null }, onAddKey = { detail = null; onAddKey() })
    }

    editing?.let { session ->
        EditSessionDialog(
            session = session,
            onDismiss = { editing = null },
            onSave = { title ->
                viewModel.renameSession(session, title)
                editing = null
            }
        )
    }
}

@Composable
private fun HistorySessionCard(
    session: WalkSessionEntity,
    signedIn: Boolean,
    isUploading: Boolean,
    onRename: () -> Unit,
    onUpload: () -> Unit,
    stravaConnected: Boolean = false,
    stravaBusy: Boolean = false,
    onStrava: () -> Unit = {},
    onOpen: () -> Unit = {},
) {
    RadarCard(
        modifier = Modifier.fillMaxWidth(),
        // TalkBack: "Double-tap to rename walk", not just "activate".
        onClick = onRename,
        onClickLabel = "Rename walk",
    ) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f)) {
                Text(
                    session.title?.takeIf { it.isNotBlank() } ?: "Untitled walk",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold
                )
                Text(
                    formatTimestamp(session.createdAt),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Column(horizontalAlignment = Alignment.End) {
                Text(
                    com.warwalking.app.data.formatCount(session.apDiscovered),
                    style = RadarText.number,
                    color = NightRadar.Green,
                )
                SectionLabel("networks")
            }
        }
        Spacer(Modifier.height(10.dp))
        Box(Modifier.clip(RoundedCornerShape(12.dp)).clickable(onClickLabel = "Open walk map", onClick = onOpen)) {
            RouteSketch(session.decodeRoutePoints())
            Text(
                "MAP & DETAILS ›",
                style = RadarText.sectionLabel.copy(fontSize = 10.sp),
                color = NightRadar.Cyan,
                modifier = Modifier.align(Alignment.BottomEnd).padding(8.dp)
                    .clip(RoundedCornerShape(50)).background(NightRadar.SurfaceInset.copy(alpha = 0.85f))
                    .padding(horizontal = 8.dp, vertical = 3.dp),
            )
        }
        Spacer(Modifier.height(10.dp))
        val summary = session.summary()
        Text(summary.line, style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"))
        summary.note?.let {
            Spacer(Modifier.height(2.dp))
            Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        WalkExtras(session)
        Spacer(Modifier.height(8.dp))
        SyncStatus(session, signedIn, isUploading, onUpload)
        StravaStatus(session, stravaConnected, stravaBusy, onStrava)
    }
}

@Composable
private fun SyncStatus(session: WalkSessionEntity, signedIn: Boolean, isUploading: Boolean, onUpload: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    when {
        session.simulated == true ->
            Text("Simulated walk (test data): never uploaded to WiGLE or Strava.", style = MaterialTheme.typography.labelSmall, color = NightRadar.Amber)
        session.wigleTransId != null -> Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.CloudDone, contentDescription = null, tint = NightRadar.Green, modifier = Modifier.size(14.dp))
            Spacer(Modifier.width(6.dp))
            Text("Synced to WiGLE", style = MaterialTheme.typography.labelSmall, color = NightRadar.Green)
        }
        session.csvPath != null -> {
            session.syncError?.let {
                Text(
                    "Last upload failed: $it",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.error
                )
                Spacer(Modifier.height(4.dp))
            }
            if (signedIn) {
                if (session.syncError == null) {
                    Text("Waiting to upload (Wi-Fi only, or not tried yet).", style = MaterialTheme.typography.labelSmall, color = NightRadar.Amber)
                    Spacer(Modifier.height(4.dp))
                }
                OutlinedButton(onClick = onUpload, enabled = !isUploading) {
                    if (isUploading) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(8.dp))
                        Text("Uploading...")
                    } else {
                        Text("Upload to WiGLE")
                    }
                }
            } else {
                Text(
                    "Scan data saved on this phone. Add your WiGLE API keys in Settings to upload it.",
                    style = MaterialTheme.typography.labelSmall,
                    color = muted
                )
            }
        }
        session.apDiscovered == 0 ->
            Text("Nothing to upload: no networks were found.", style = MaterialTheme.typography.labelSmall, color = muted)
        else ->
            // Walks saved before scan data was kept on failed/skipped uploads.
            Text(
                "Not uploaded. This walk's scan data wasn't kept.",
                style = MaterialTheme.typography.labelSmall,
                color = muted
            )
    }
}

// A relative-shape sketch, not a real map - no streets, no scale, no tiles,
// no network call or API key (see the "keep this free" note in the repo).
// Just the walk's own points connected by lines, scaled to fit the box while
// preserving aspect ratio so a straight walk doesn't get stretched into a
// diagonal fill. Longitude degrees cover less real distance than latitude
// degrees away from the equator, corrected by cos(latitude) so the sketch's
// proportions roughly match how the walk actually looked.
@Composable
private fun RouteSketch(points: List<Pair<Double, Double>>) {
    val sketchShape = RoundedCornerShape(12.dp)
    val sketchModifier = Modifier
        .fillMaxWidth()
        .height(96.dp)
        .clip(sketchShape)
        .background(
            Brush.radialGradient(listOf(Color(0xFF0F2A2E), NightRadar.SurfaceInset))
        )
        .border(1.dp, NightRadar.Border, sketchShape)
    if (points.size < 2) {
        Box(sketchModifier, contentAlignment = Alignment.Center) {
            Text(
                "No route recorded",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        return
    }

    val routeColor = NightRadar.Green
    val endColor = NightRadar.Cyan
    val gridColor = NightRadar.Green.copy(alpha = 0.06f)

    Canvas(
        modifier = sketchModifier
            .semantics { contentDescription = "Route sketch, ${points.size} location points" }
    ) {
        val lats = points.map { it.first }
        val lons = points.map { it.second }
        val minLat = lats.min()
        val maxLat = lats.max()
        val minLon = lons.min()
        val maxLon = lons.max()
        val latSpan = (maxLat - minLat).coerceAtLeast(0.00001)
        val lonSpan = (maxLon - minLon).coerceAtLeast(0.00001)

        // Faint map grid behind the route.
        val step = 16.dp.toPx()
        var gx = step
        while (gx < size.width) { drawLine(gridColor, Offset(gx, 0f), Offset(gx, size.height)); gx += step }
        var gy = step
        while (gy < size.height) { drawLine(gridColor, Offset(0f, gy), Offset(size.width, gy)); gy += step }

        val padding = 14.dp.toPx()
        val availW = size.width - padding * 2
        val availH = size.height - padding * 2

        val lonCorrection = cos(Math.toRadians((minLat + maxLat) / 2.0)).coerceAtLeast(0.1)
        val correctedLonSpan = (lonSpan * lonCorrection).toFloat()
        val scale = min(availW / correctedLonSpan, availH / latSpan.toFloat())
        // Center the sketch in the box instead of pinning it to the top-left.
        val offX = (availW - correctedLonSpan * scale) / 2f
        val offY = (availH - latSpan.toFloat() * scale) / 2f

        fun project(lat: Double, lon: Double): Offset {
            val x = padding + offX + ((lon - minLon) * lonCorrection).toFloat() * scale
            val y = padding + offY + (maxLat - lat).toFloat() * scale // screen y grows down; north should be up
            return Offset(x, y)
        }

        val path = Path()
        points.forEachIndexed { index, (lat, lon) ->
            val offset = project(lat, lon)
            if (index == 0) path.moveTo(offset.x, offset.y) else path.lineTo(offset.x, offset.y)
        }
        // Soft glow under a crisp line.
        drawPath(path, color = routeColor.copy(alpha = 0.18f), style = Stroke(width = 9.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        drawPath(path, color = routeColor, style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))

        val start = project(points.first().first, points.first().second)
        val end = project(points.last().first, points.last().second)
        drawCircle(color = endColor, radius = 4.dp.toPx(), center = start)
        drawCircle(color = NightRadar.SurfaceInset, radius = 2.dp.toPx(), center = start)
        drawCircle(color = routeColor.copy(alpha = 0.3f), radius = 8.dp.toPx(), center = end)
        drawCircle(color = routeColor, radius = 4.dp.toPx(), center = end)
    }
}

@Composable
private fun EditSessionDialog(session: WalkSessionEntity, onDismiss: () -> Unit, onSave: (String?) -> Unit) {
    var title by remember { mutableStateOf(session.title ?: "") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Rename walk") },
        text = {
            OutlinedTextField(
                value = title,
                onValueChange = { title = it },
                label = { Text("Title") },
                modifier = Modifier.fillMaxWidth()
            )
        },
        confirmButton = {
            TextButton(onClick = { onSave(title.trim().ifBlank { null }) }) { Text("Save") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}

private fun formatTimestamp(epochMillis: Long): String =
    Instant.ofEpochMilli(epochMillis).atZone(ZoneId.systemDefault()).format(displayTimeFormat)

/** Per-band counts, new-to-me / new-to-WiGLE and distance, for walks saved since v4. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WalkExtras(session: WalkSessionEntity) {
    val chips = buildList<@Composable () -> Unit> {
        session.distanceM?.takeIf { it > 0 }?.let { add { StatChip("Dist", "%.2f km".format(it / 1000), NightRadar.Cyan) } }
        if (session.wifi24Count != null) {
            add { StatChip("2.4", "${session.wifi24Count}", NightRadar.Band24) }
            add { StatChip("5", "${session.wifi5Count ?: 0}", NightRadar.Band5) }
            add { StatChip("6", "${session.wifi6Count ?: 0}", NightRadar.Band6) }
            add { StatChip("BLE", "${session.bleCount ?: 0}", NightRadar.BandBle) }
        }
        session.newToMe?.let { add { StatChip("New to you", "$it", NightRadar.Gold) } }
        session.newToWigle?.let { add { StatChip("New to WiGLE", "$it", NightRadar.Gold) } }
        if (session.usedScanner == true) add { StatChip("Pi", "scanner", NightRadar.Band6) }
        if (session.simulated == true) add { StatChip("Simulated", "test data", NightRadar.Amber) }
    }
    if (chips.isEmpty()) return
    Spacer(Modifier.height(8.dp))
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        chips.forEach { it() }
    }
}

@Composable
private fun StravaStatus(session: WalkSessionEntity, connected: Boolean, busy: Boolean, onStrava: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    when {
        session.simulated == true -> Unit
        session.stravaActivityId != null ->
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 2.dp)) {
                Icon(Icons.Default.DirectionsRun, contentDescription = null, tint = NightRadar.BandBle, modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(6.dp))
                Text("On Strava", style = MaterialTheme.typography.labelSmall, color = NightRadar.BandBle)
            }
        !connected || session.trackPoints == null -> Unit
        else -> {
            session.stravaError?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error) }
            OutlinedButton(onClick = onStrava, enabled = !busy) {
                Text(if (busy) "Sending to Strava..." else "Send to Strava")
            }
        }
    }
}

/** Top of History: walks waiting or failed to upload, with one button to send them all. */
@Composable
private fun UploadsCard(
    queue: com.warwalking.app.network.UploadQueue.Summary,
    signedIn: Boolean,
    onUploadAll: () -> Unit,
    onAddKey: () -> Unit,
) {
    val accent = if (queue.failed > 0) NightRadar.Danger else NightRadar.Amber
    RadarCard(Modifier.fillMaxWidth(), borderColor = accent.copy(alpha = 0.55f)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(androidx.compose.material.icons.Icons.Default.CloudUpload, contentDescription = null, tint = accent, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                SectionLabel("WiGLE uploads", color = accent)
                val parts = buildList {
                    if (queue.uploading > 0) add("${queue.uploading} uploading")
                    if (queue.waiting > 0) add("${queue.waiting} waiting")
                    if (queue.failed > 0) add("${queue.failed} failed")
                    if (queue.needsKey > 0) add("${queue.needsKey} need your WiGLE key")
                    if (queue.simulated > 0) add("${queue.simulated} simulated (never uploaded)")
                }
                Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodyMedium, color = NightRadar.TextPrimary)
            }
        }
        Spacer(Modifier.height(10.dp))
        if (signedIn) {
            com.warwalking.app.ui.theme.GradientButton(
                if (queue.uploading > 0) "Uploading..." else "Upload all now",
                onClick = onUploadAll, enabled = queue.uploading == 0, loading = queue.uploading > 0,
                modifier = Modifier.fillMaxWidth(),
            )
        } else {
            Text("Scan data is kept on this phone until it uploads.", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
            Spacer(Modifier.height(8.dp))
            com.warwalking.app.ui.theme.GradientButton("Add your WiGLE key", onClick = onAddKey, modifier = Modifier.fillMaxWidth())
        }
    }
}
