package com.warwalking.app.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.unit.dp
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import com.warwalking.app.scanner.UnitsPref
import com.warwalking.app.training.HrProfile
import com.warwalking.app.training.Splits
import com.warwalking.app.training.formatDuration
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.HeatmapLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.geojson.FeatureCollection

private const val SRC_HEAT = "ww-heat"
private const val SRC_SEGMENTS = "ww-segments"

@Composable
fun TrainingScreen(viewModel: TrainingViewModel, heartRateAllowed: Boolean?, onAllowHeartRate: () -> Unit) {
    val state by viewModel.state.collectAsState()
    val miles by UnitsPref.useMiles(LocalContext.current).collectAsState()
    val unitM = if (miles) Splits.MILE else Splits.KM
    val unit = if (miles) "mi" else "km"

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Training", style = MaterialTheme.typography.headlineSmall)
        if (!state.loading && !state.hasTracks) {
            Text("Finish a walk to see splits, pace, training load and best efforts here. Everything is computed on this phone.",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (heartRateAllowed == false) {
            Section("Heart rate") {
                Text("Heart-rate zones and training load use heart rate from Health Connect (from a watch or strap that syncs there). Without it, load is estimated from moving time.",
                    style = MaterialTheme.typography.bodySmall)
                OutlinedButton(onClick = onAllowHeartRate) { Text("Allow heart rate") }
            }
        }
        state.fitness.lastOrNull()?.let { today ->
            Section("Fitness, fatigue, form") {
                Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
                    Stat("Fitness", "%.0f".format(today.ctl), "CTL 42d", NightRadar.Green)
                    Stat("Fatigue", "%.0f".format(today.atl), "ATL 7d", NightRadar.Danger)
                    Stat("Form", "%+.0f".format(today.tsb), "TSB", NightRadar.Cyan)
                }
                FitnessChart(state.fitness.map { it.ctl }, state.fitness.map { it.atl }, state.fitness.map { it.tsb })
                Text("Last 90 days. Green fitness, red fatigue, cyan form. Load is TRIMP (heart rate) or an estimate from moving time.",
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (state.weeks.any { it.runs > 0 }) {
            Section("Weekly volume") {
                Bars(state.weeks.map { (it.distanceM / unitM).toFloat() })
                val thisWeek = state.weeks.last()
                Text("This week: ${"%.1f".format(thisWeek.distanceM / unitM)} $unit, ${formatDuration(thisWeek.seconds)} moving, ${thisWeek.runs} walks",
                    style = MaterialTheme.typography.bodySmall)
            }
        }
        if (state.bests.any { it.seconds != null }) {
            Section("Best efforts") {
                state.bests.forEach { b ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(b.label)
                        Text(
                            b.seconds?.let { formatDuration(it) } ?: "--",
                            style = RadarText.smallNumber,
                            color = if (b.seconds != null) NightRadar.Gold else NightRadar.TextSecondary,
                        )
                    }
                }
            }
        }
        state.selected?.let { w ->
            Section("Walk") {
                WalkPicker(state, viewModel)
                Text("${"%.2f".format(w.distanceM / unitM)} $unit · ${formatDuration(w.movingSeconds)} moving · " +
                    (if (w.distanceM > 0) "${formatDuration(w.movingSeconds / (w.distanceM / unitM))} /$unit" else "--") +
                    (w.avgHr?.let { " · avg $it bpm" } ?: ""), style = MaterialTheme.typography.bodyMedium)
                Text("Load ${"%.0f".format(w.load)}${if (w.loadFromHr) "" else " (estimated)"}", style = MaterialTheme.typography.bodySmall)
                Spacer(Modifier.height(6.dp))
                SectionLabel("Splits", Modifier.padding(top = 4.dp))
                (if (miles) w.splitsMi else w.splitsKm).forEach { s ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("${s.index}${if (s.distanceM < unitM - 1) " (${"%.2f".format(s.distanceM / unitM)} $unit)" else ""}")
                        Text("${formatDuration(s.pacePer(unitM))} /$unit", style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"), color = NightRadar.Cyan)
                        Text("+${"%.0f".format(s.elevationGainM)} m", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                w.hrZones?.let { zones ->
                    Spacer(Modifier.height(6.dp))
                    SectionLabel("Heart-rate zones (max ${state.profile.maxHr})", Modifier.padding(top = 4.dp))
                    val total = zones.sum().coerceAtLeast(1.0)
                    val floors = state.profile.zoneFloors()
                    zones.forEachIndexed { i, secs ->
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
                            Text("Z${i + 1} ${floors[i]}+", modifier = Modifier.width(72.dp), style = MaterialTheme.typography.labelSmall)
                            val frac = (secs / total).toFloat()
                            val color = ZONE_COLORS[i.coerceIn(0, ZONE_COLORS.lastIndex)]
                            Canvas(Modifier.weight(1f).height(12.dp)) {
                                val r = CornerRadius(size.height / 2, size.height / 2)
                                drawRoundRect(NightRadar.Border, size = size, cornerRadius = r)
                                drawRoundRect(color, size = Size(size.width * frac, size.height), cornerRadius = r)
                            }
                            Text(" ${formatDuration(secs)}", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }
        }
        if (state.heat.isNotEmpty()) {
            Section("Personal heatmap") {
                HeatmapMap(state)
                Text("Every walk on this phone; brighter = walked more often. Yellow lines are your personal segments.",
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (state.segments.isNotEmpty()) {
            Section("Personal segments") {
                state.segments.take(10).forEach { s ->
                    val best = s.best
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("${s.id.removePrefix("seg-").let { "Segment $it" }} · ${"%.2f".format(s.lengthM / unitM)} $unit")
                        Text("${s.efforts.size}x · best ${best?.let { formatDuration(it.seconds) } ?: "--"}", fontWeight = FontWeight.Bold, color = NightRadar.MapRoute)
                    }
                }
                Text("Stretches you've walked in the same direction on two or more walks.", style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Section("Heart-rate profile") { HrProfileEditor(state.profile, viewModel::setProfile) }
    }
}

/** HR zones Z1..Z5, cool to hot. */
private val ZONE_COLORS = listOf(NightRadar.Band24, NightRadar.Band5, NightRadar.Green, NightRadar.Gold, NightRadar.Danger)

@Composable
private fun Section(title: String, content: @Composable ColumnScope.() -> Unit) {
    RadarCard(Modifier.fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 4.dp)) {
                Box(Modifier.size(6.dp).clip(CircleShape).background(NightRadar.Green))
                Spacer(Modifier.width(8.dp))
                SectionLabel(title, color = NightRadar.TextPrimary)
            }
            content()
        }
    }
}

@Composable
private fun Stat(label: String, value: String, sub: String, accent: Color) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        SectionLabel(label, color = accent)
        Text(value, style = RadarText.number, color = NightRadar.TextPrimary)
        Text(sub, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun FitnessChart(ctl: List<Double>, atl: List<Double>, tsb: List<Double>) {
    val all = ctl + atl + tsb
    if (all.isEmpty()) return
    val max = all.max().coerceAtLeast(1.0)
    val min = all.min().coerceAtMost(0.0)
    Canvas(Modifier.fillMaxWidth().height(120.dp)) {
        fun line(values: List<Double>, color: Color) {
            val path = Path()
            values.forEachIndexed { i, v ->
                val x = size.width * i / (values.size - 1).coerceAtLeast(1)
                val y = size.height * (1 - ((v - min) / (max - min)).toFloat())
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            drawPath(path, color, style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        val zeroY = size.height * (1 - ((0 - min) / (max - min)).toFloat())
        drawLine(NightRadar.Border, Offset(0f, zeroY), Offset(size.width, zeroY), pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f)))
        line(tsb, NightRadar.Cyan)
        line(atl, NightRadar.Danger)
        line(ctl, NightRadar.Green)
    }
}

@Composable
private fun Bars(values: List<Float>) {
    val max = values.maxOrNull()?.coerceAtLeast(0.1f) ?: 1f
    Canvas(Modifier.fillMaxWidth().height(80.dp)) {
        val w = size.width / values.size
        val r = CornerRadius(w * 0.18f, w * 0.18f)
        values.forEachIndexed { i, v ->
            val h = size.height * v / max
            if (h <= 0f) return@forEachIndexed
            drawRoundRect(
                Brush.verticalGradient(listOf(NightRadar.Cyan, NightRadar.Green), startY = size.height - h, endY = size.height),
                Offset(i * w + w * 0.15f, size.height - h), Size(w * 0.7f, h), cornerRadius = r,
            )
        }
    }
}

@Composable
private fun WalkPicker(state: TrainingUiState, vm: TrainingViewModel) {
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }) { Text("${state.selected?.title ?: "Pick a walk"} ▾") }
    DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
        state.walks.take(30).forEach { w ->
            DropdownMenuItem(text = { Text(w.title) }, onClick = { vm.select(w.id); open = false })
        }
    }
}

@Composable
private fun HrProfileEditor(profile: HrProfile, onSave: (HrProfile) -> Unit) {
    var max by remember(profile) { mutableStateOf(profile.maxHr.toString()) }
    var rest by remember(profile) { mutableStateOf(profile.restHr.toString()) }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(max, { max = it.filter(Char::isDigit).take(3) }, label = { Text("Max HR") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
        OutlinedTextField(rest, { rest = it.filter(Char::isDigit).take(3) }, label = { Text("Rest HR") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
        TextButton(onClick = {
            val m = max.toIntOrNull()?.coerceIn(120, 230) ?: profile.maxHr
            val r = rest.toIntOrNull()?.coerceIn(30, m - 10) ?: profile.restHr
            onSave(HrProfile(m, r))
        }) { Text("Save") }
    }
}

@Composable
private fun HeatmapMap(state: TrainingUiState) {
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var style by remember { mutableStateOf<Style?>(null) }
    val center = state.heat.maxByOrNull { it.count }?.let { LatLon(it.lat, it.lon) }
    LaunchedEffect(style, state.heat, state.segments) {
        val s = style ?: return@LaunchedEffect
        s.geoJson(SRC_HEAT)?.setGeoJson(FeatureCollection.fromFeatures(state.heat.map { pointFeature(LatLon(it.lat, it.lon), it.count.toDouble()) }))
        s.geoJson(SRC_SEGMENTS)?.setGeoJson(FeatureCollection.fromFeatures(state.segments.map { lineFeature(it.points) }))
        map?.fit(BBox.of(state.heat.map { LatLon(it.lat, it.lon) }), 40)
    }
    OsmMap(Modifier.fillMaxWidth().height(260.dp), center, 13.0) { m, s ->
        s.ensureSource(SRC_HEAT)
        s.ensureSource(SRC_SEGMENTS)
        s.addLayer(HeatmapLayer(SRC_HEAT, SRC_HEAT).withProperties(
            // Night Radar ramp: transparent → cyan → radar green → gold.
            PropertyFactory.heatmapColor(Expression.interpolate(Expression.linear(), Expression.heatmapDensity(),
                Expression.stop(0, Expression.rgba(0, 0, 0, 0)),
                Expression.stop(0.25, Expression.rgba(54, 214, 255, 0.55)),
                Expression.stop(0.6, Expression.rgb(61, 255, 162)),
                Expression.stop(1, Expression.rgb(255, 216, 77)))),
            PropertyFactory.heatmapWeight(Expression.interpolate(Expression.linear(), Expression.get("w"),
                Expression.stop(1, 0.3), Expression.stop(10, 1.0))),
            PropertyFactory.heatmapRadius(Expression.interpolate(Expression.linear(), Expression.zoom(),
                Expression.stop(10, 4), Expression.stop(16, 18))),
            PropertyFactory.heatmapOpacity(0.85f),
        ))
        s.addLayer(LineLayer(SRC_SEGMENTS, SRC_SEGMENTS).withProperties(
            PropertyFactory.lineColor(android.graphics.Color.parseColor(NightRadar.MAP_ROUTE)),
            PropertyFactory.lineWidth(3f),
        ))
        map = m
        style = s
    }
}
