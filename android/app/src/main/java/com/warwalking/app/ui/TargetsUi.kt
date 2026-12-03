package com.warwalking.app.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.CoordFormat
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.map.Sighting
import com.warwalking.app.map.Target
import com.warwalking.app.map.TargetFilter
import com.warwalking.app.map.TargetSort
import com.warwalking.app.map.Targets
import com.warwalking.app.scanner.UnitsPref
import com.warwalking.app.service.PhoneFix
import com.warwalking.app.ui.theme.BandChip
import com.warwalking.app.ui.theme.NewBadge
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import com.warwalking.app.ui.theme.SignalBars
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private val TIME = DateTimeFormatter.ofPattern("h:mm:ss a")

fun formatAgo(ms: Long, now: Long = System.currentTimeMillis()): String {
    val s = ((now - ms) / 1000).coerceAtLeast(0)
    return when {
        s < 60 -> "${s}s ago"
        s < 3600 -> "${s / 60}m ago"
        s < 86_400 -> "${s / 3600}h ago"
        else -> "${s / 86_400}d ago"
    }
}

private fun clock(ms: Long) = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).format(TIME)

/** RSSI over time for one target. */
@Composable
fun SignalTrend(sightings: List<Sighting>, modifier: Modifier = Modifier) {
    val pts = remember(sightings) { sightings.sortedBy { it.timeMs } }
    if (pts.size < 2) {
        Text("One sighting so far.", style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary, modifier = modifier)
        return
    }
    val t0 = pts.first().timeMs
    val span = (pts.last().timeMs - t0).coerceAtLeast(1)
    Canvas(modifier.fillMaxWidth().height(56.dp).semantics {
        contentDescription = "Signal trend: ${pts.size} sightings, best ${pts.maxOf { it.rssi }} dBm"
    }) {
        val lo = -100f; val hi = -30f
        fun y(r: Int) = size.height * (1 - ((r.coerceIn(-100, -30) - lo) / (hi - lo)))
        listOf(-60, -80).forEach { r ->
            drawLine(NightRadar.Border, Offset(0f, y(r)), Offset(size.width, y(r)))
        }
        val path = Path()
        pts.forEachIndexed { i, s ->
            val x = size.width * (s.timeMs - t0).toFloat() / span
            if (i == 0) path.moveTo(x, y(s.rssi)) else path.lineTo(x, y(s.rssi))
        }
        drawPath(path, NightRadar.Cyan, style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round))
        pts.forEach { s ->
            drawCircle(NightRadar.Cyan, 2.dp.toPx(), Offset(size.width * (s.timeMs - t0).toFloat() / span, y(s.rssi)))
        }
    }
}

/** A target's detail: identity, estimated position, first/last seen, best signal, trend. */
@Composable
fun TargetDetailCard(target: Target, sightings: List<Sighting>, me: PhoneFix?, onClose: () -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val settings by MapPrefs.settings(context).collectAsState()
    val miles by UnitsPref.useMiles(context).collectAsState()
    RadarCard(modifier.fillMaxWidth(), borderColor = NightRadar.band(target.band).copy(alpha = 0.5f), contentPadding = PaddingValues(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(target.ssid.ifBlank { "(hidden)" }, style = MaterialTheme.typography.titleMedium, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (target.isNew) { Spacer(Modifier.width(6.dp)); NewBadge() }
                    if (target.open) {
                        Spacer(Modifier.width(6.dp))
                        Icon(Icons.Default.LockOpen, contentDescription = "Open network", tint = NightRadar.Amber, modifier = Modifier.size(14.dp))
                    }
                }
                Text(target.mac, style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextSecondary)
            }
            BandChip(target.band)
            IconButton(onClick = onClose) { Icon(Icons.Default.Close, contentDescription = "Close target", tint = NightRadar.TextSecondary) }
        }
        Spacer(Modifier.height(6.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Fact("Best", "${target.bestRssi} dBm")
            Fact("Sightings", "${target.sightings}")
            Fact("First", clock(target.firstSeenMs))
            Fact("Last", formatAgo(target.lastSeenMs))
        }
        Spacer(Modifier.height(6.dp))
        val dist = me?.let { formatDistance(Geo.distance(it.position, target.position), miles) }
        Text(
            "Estimated position ${CoordFormat.format(target.lat, target.lon, settings.coordStyle)}" + (dist?.let { " · $it away" } ?: ""),
            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextSecondary,
        )
        Text("Signal-weighted centre of where it was heard (gold); its sightings are coloured by signal.",
            style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
        Spacer(Modifier.height(6.dp))
        SectionLabel("Signal trend")
        SignalTrend(sightings)
    }
}

@Composable
private fun Fact(label: String, value: String) {
    Column {
        SectionLabel(label)
        Text(value, style = RadarText.smallNumber.copy(fontSize = 13.sp, lineHeight = 16.sp), color = NightRadar.TextPrimary)
    }
}


@Composable
fun TargetRow(t: Target, here: LatLon?, miles: Boolean, onClick: () -> Unit) {
    val color = NightRadar.band(t.band)
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = "Show on map", onClick = onClick).padding(vertical = 8.dp)
            .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(3.dp).height(34.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(50)).background(color))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t.ssid.ifBlank { "(hidden)" }, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = if (t.ssid.isBlank()) NightRadar.TextSecondary else NightRadar.TextPrimary, modifier = Modifier.weight(1f, fill = false))
                if (t.isNew) { Spacer(Modifier.width(6.dp)); NewBadge() }
                if (t.open) { Spacer(Modifier.width(4.dp)); Icon(Icons.Default.LockOpen, contentDescription = "open", tint = NightRadar.Amber, modifier = Modifier.size(12.dp)) }
            }
            val dist = here?.let { " · " + formatDistance(Geo.distance(it, t.position), miles) } ?: ""
            Text("${t.sightings}x · last ${formatAgo(t.lastSeenMs)}$dist",
                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextSecondary, maxLines = 1)
        }
        BandChip(t.band)
        Spacer(Modifier.width(8.dp))
        SignalBars(t.bestRssi, color)
        Text("${t.bestRssi}", style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
            color = NightRadar.TextSecondary, modifier = Modifier.width(34.dp).padding(start = 4.dp))
    }
}

/**
 * "Targets": every network of a walk, searchable, sorted newest / strongest /
 * nearest, filtered by band / new / open. Tapping one opens it on a map with
 * its sightings plotted and its signal trend.
 */
@Composable
fun TargetsDialog(
    title: String,
    sightingsProvider: () -> List<Sighting>,
    targets: List<Target>,
    here: LatLon?,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val miles by UnitsPref.useMiles(context).collectAsState()
    var filter by remember { mutableStateOf(TargetFilter()) }
    var sort by remember { mutableStateOf(TargetSort.NEWEST) }
    var selected by remember { mutableStateOf<Target?>(null) }
    val shown = remember(targets, filter, sort, here) { Targets.sort(Targets.filter(targets, filter), sort, here) }

    val navBottom = rememberNavBarBottom()
    Dialog(onDismissRequest = { if (selected != null) selected = null else onDismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(NightRadar.backgroundBrush).padding(bottom = navBottom)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { if (selected != null) selected = null else onDismiss() }) {
                    Icon(Icons.Default.Close, contentDescription = "Close", tint = NightRadar.TextPrimary)
                }
                SectionLabel(if (selected != null) "Target" else "$title · ${shown.size}/${targets.size}", color = NightRadar.Cyan)
            }
            val sel = selected
            if (sel != null) {
                val hl = remember(sel) { sightingsProvider().filter { it.mac.equals(sel.mac, true) } }
                val fit = remember(sel) { BBox.of(hl.map { LatLon(it.lat, it.lon) } + sel.position)?.expand(40.0) }
                RadarMap(
                    Modifier.fillMaxWidth().weight(1f), MapFrame(targets = listOf(sel), highlight = hl, highlightTarget = sel),
                    MapLayers(streets = false), fitTo = fit,
                )
                TargetDetailCard(sel, hl, null, onClose = { selected = null }, modifier = Modifier.padding(10.dp))
                return@Column
            }
            OutlinedTextField(
                value = filter.query, onValueChange = { filter = filter.copy(query = it) },
                placeholder = { Text("Search name or MAC") }, singleLine = true,
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                colors = OutlinedTextFieldDefaults.colors(unfocusedBorderColor = NightRadar.Border, focusedBorderColor = NightRadar.Cyan),
            )
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                TargetSort.entries.forEach { s -> FilterChip(sort == s, { sort = s }, { Text(s.label) }, colors = radarChipColors()) }
                Spacer(Modifier.width(6.dp))
                FilterChip(filter.newOnly, { filter = filter.copy(newOnly = !filter.newOnly) }, { Text("New") }, colors = radarChipColors())
                FilterChip(filter.openOnly, { filter = filter.copy(openOnly = !filter.openOnly) }, { Text("Open") }, colors = radarChipColors())
            }
            Box(Modifier.padding(horizontal = 12.dp)) { BandFilterChips(filter.bands) { filter = filter.copy(bands = it) } }
            if (shown.isEmpty()) {
                Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                    Text(if (targets.isEmpty()) "No networks yet. Targets appear as rows are geotagged." else "Nothing matches these filters.",
                        color = NightRadar.TextSecondary)
                }
            } else {
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)) {
                    items(shown, key = { it.mac }) { t -> TargetRow(t, here, miles) { selected = t } }
                }
            }
        }
    }
}
