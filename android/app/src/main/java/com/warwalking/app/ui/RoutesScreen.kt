package com.warwalking.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.material3.FilterChipDefaults
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.GaugeBar
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import com.warwalking.app.routes.RouteMode
import com.warwalking.app.routes.TurnList
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.scanner.UnitsPref
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.geojson.FeatureCollection

private const val SRC_STREETS = "ww-streets"
private const val SRC_ROUTE = "ww-route"
private const val SRC_START = "ww-start"

private const val COLOR_SCANNED = NightRadar.MAP_SCANNED
private const val COLOR_FRESH = NightRadar.MAP_FRESH
private const val COLOR_ROUTE = NightRadar.MAP_ROUTE

@Composable
fun RoutesScreen(viewModel: RoutesViewModel) {
    val state by viewModel.state.collectAsState()
    val context = androidx.compose.ui.platform.LocalContext.current
    val useMiles by UnitsPref.useMiles(context).collectAsState()
    val scanner by ScannerLink.state.collectAsState()
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var style by remember { mutableStateOf<Style?>(null) }
    val view = if (state.showCity) state.cityView else state.area

    LaunchedEffect(style, view) {
        val s = style ?: return@LaunchedEffect
        val features = view?.network?.segments?.mapIndexed { i, seg ->
            lineFeature(seg.points, "s" to if (view.coverage.getOrNull(i)?.covered == true) "scanned" else "fresh")
        }.orEmpty()
        s.geoJson(SRC_STREETS)?.setGeoJson(FeatureCollection.fromFeatures(features))
    }
    LaunchedEffect(style, state.route, state.showCity) {
        val s = style ?: return@LaunchedEffect
        val route = state.route.takeIf { !state.showCity }
        s.geoJson(SRC_ROUTE)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(route?.let { lineFeature(it.points) })))
        if (route != null) map?.fit(BBox.of(route.points))
    }
    LaunchedEffect(style, state.start) {
        val s = style ?: return@LaunchedEffect
        s.geoJson(SRC_START)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(state.start?.let { pointFeature(it) })))
    }
    LaunchedEffect(map, state.showCity, state.cityView) {
        if (state.showCity) map?.fit(state.cityView?.network?.nodes?.values?.let { BBox.of(it) })
    }

    Column(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().weight(0.5f)) {
            OsmMap(Modifier.fillMaxSize(), state.start, 14.5) { m, s ->
                addRouteLayers(s)
                m.addOnMapLongClickListener { p -> viewModel.setStart(LatLon(p.latitude, p.longitude)); true }
                map = m
                style = s
            }
            Row(Modifier.align(Alignment.TopEnd).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(selected = !state.showCity, onClick = { viewModel.showCity(false) }, label = { Text("Route") }, colors = mapChipColors())
                FilterChip(selected = state.showCity, onClick = { viewModel.showCity(true) }, label = { Text("City") }, colors = mapChipColors())
            }
        }
        Column(
            Modifier.fillMaxWidth().weight(0.5f).verticalScroll(rememberScrollState()).padding(16.dp)
        ) {
            state.busy?.let {
                LinearProgressIndicator(Modifier.fillMaxWidth())
                Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(vertical = 6.dp))
            }
            state.error?.let {
                Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium)
                TextButton(onClick = viewModel::dismissError) { Text("OK") }
            }
            if (state.showCity) CityPanel(state, viewModel) else RoutePanel(state, viewModel, useMiles, scanner.link == ScannerLinkState.CONNECTED)
            Spacer(Modifier.height(12.dp))
            Legend()
            Text(
                "Streets and boundaries: OpenStreetMap via the Overpass API, cached on this phone. Long-press the map to move the start.",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 8.dp)
            )
        }
    }
}

private fun addRouteLayers(style: Style) {
    style.ensureSource(SRC_STREETS)
    style.ensureSource(SRC_ROUTE)
    style.ensureSource(SRC_START)
    style.addLayer(LineLayer(SRC_STREETS, SRC_STREETS).withProperties(
        PropertyFactory.lineColor(Expression.match(Expression.get("s"), Expression.color(android.graphics.Color.parseColor(COLOR_FRESH)),
            Expression.stop("scanned", Expression.color(android.graphics.Color.parseColor(COLOR_SCANNED))))),
        PropertyFactory.lineWidth(2.2f),
        PropertyFactory.lineOpacity(0.75f),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(LineLayer(SRC_ROUTE, SRC_ROUTE).withProperties(
        PropertyFactory.lineColor(android.graphics.Color.parseColor(COLOR_ROUTE)),
        PropertyFactory.lineWidth(5f),
        PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(CircleLayer(SRC_START, SRC_START).withProperties(
        PropertyFactory.circleRadius(8f),
        PropertyFactory.circleColor(android.graphics.Color.parseColor("#36D6FF")),
        PropertyFactory.circleStrokeColor(android.graphics.Color.parseColor("#EAF2FF")),
        PropertyFactory.circleStrokeWidth(3f),
    ))
}

/** Chips floating over the map: solid navy so they read on any tile. */
@Composable
private fun mapChipColors() = FilterChipDefaults.filterChipColors(
    containerColor = NightRadar.Surface.copy(alpha = 0.92f),
    labelColor = NightRadar.TextPrimary,
    selectedContainerColor = NightRadar.Green,
    selectedLabelColor = NightRadar.OnAccent,
)

@Composable
private fun Legend() {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        LegendItem(COLOR_SCANNED, "Scanned by you")
        LegendItem(COLOR_FRESH, "Fresh")
        LegendItem(COLOR_ROUTE, "Route")
    }
}

@Composable
private fun LegendItem(hex: String, label: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.width(16.dp).height(5.dp).clip(RoundedCornerShape(50))
                .background(androidx.compose.ui.graphics.Color(android.graphics.Color.parseColor(hex)))
        )
        Spacer(Modifier.width(6.dp))
        Text(label, style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary)
    }
}

/** Quick-pick loop lengths in km (about 12, 35 and 70 minutes at a walking pace). */
val QUICK_PICKS_KM = listOf(1f, 3f, 6f)

fun formatDistance(meters: Double, miles: Boolean): String =
    if (miles) "%.2f mi".format(meters / 1609.344) else "%.2f km".format(meters / 1000)

@Composable
private fun RoutePanel(state: RoutesUiState, vm: RoutesViewModel, useMiles: Boolean, scannerConnected: Boolean) {
    SectionLabel("Find a route", color = NightRadar.Green)
    Spacer(Modifier.height(8.dp))
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        RouteMode.entries.forEachIndexed { i, mode ->
            SegmentedButton(
                selected = state.mode == mode,
                onClick = { vm.setMode(mode) },
                shape = SegmentedButtonDefaults.itemShape(i, RouteMode.entries.size),
                colors = SegmentedButtonDefaults.colors(
                    activeContainerColor = NightRadar.Green.copy(alpha = 0.18f),
                    activeContentColor = NightRadar.Green,
                    activeBorderColor = NightRadar.Green.copy(alpha = 0.6f),
                    inactiveContainerColor = NightRadar.Surface,
                    inactiveContentColor = NightRadar.TextSecondary,
                    inactiveBorderColor = NightRadar.Border,
                ),
            ) { Text(mode.label, style = MaterialTheme.typography.labelSmall, maxLines = 1) }
        }
    }
    Text(
        when (state.mode) {
            RouteMode.FRESH_FOR_ME -> "Streets you haven't scanned yet."
            RouteMode.FRESH_FOR_EVERYONE -> "Areas with few networks on WiGLE (uses your WiGLE key; fills in over a few days)."
            RouteMode.STALE -> "Areas WiGLE hasn't seen updated in a long time."
        },
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(top = 4.dp)
    )
    Spacer(Modifier.height(8.dp))
    val shown = if (useMiles) state.targetKm / 1.609344f else state.targetKm
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Distance", style = MaterialTheme.typography.bodyMedium, color = NightRadar.TextSecondary, modifier = Modifier.weight(1f))
        Text("${"%.1f".format(shown)} ${if (useMiles) "mi" else "km"}", style = RadarText.smallNumber, color = NightRadar.TextPrimary)
    }
    Slider(value = state.targetKm, onValueChange = { vm.setTarget((it * 2).toInt() / 2f) }, valueRange = 1f..21f)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        GradientButton("Find route", onClick = vm::findRoute, enabled = state.busy == null && state.start != null, height = 44.dp)
        OutlinedButton(onClick = vm::useMyLocation) { Text("Start here") }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 6.dp)) {
        Text("Loop from here:", style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary)
        QUICK_PICKS_KM.forEach { km ->
            OutlinedButton(onClick = { vm.quickPick(km) }, enabled = state.busy == null) {
                Text(if (useMiles) "%.1f mi".format(km / 1.609344f) else "${km.toInt()} km")
            }
        }
    }
    if (state.start == null) {
        Text("Long-press the map to choose a start point.", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 6.dp))
    }
    state.area?.let { a ->
        Text(
            "This area: ${"%.0f".format(a.completion.fraction * 100)}% of streets scanned " +
                "(${formatDistance(a.completion.coveredM, useMiles)} of ${formatDistance(a.completion.totalM, useMiles)})",
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(top = 10.dp, bottom = 4.dp)
        )
        GaugeBar(a.completion.fraction.toFloat(), NightRadar.Green)
    }
    state.note?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary) }

    state.route?.let { r ->
        Spacer(Modifier.height(12.dp))
        RadarCard(Modifier.fillMaxWidth(), borderColor = NightRadar.MapRoute.copy(alpha = 0.45f)) {
            Column {
                Text("${formatDistance(r.lengthM, useMiles)} loop", style = RadarText.number, color = NightRadar.MapRoute)
                Text("${"%.0f".format(r.freshFraction * 100)}% fresh (${state.mode.label.lowercase()}) · ${r.turns.size} turns")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 6.dp)) {
                    OutlinedButton(onClick = vm::sendToScanner, enabled = scannerConnected) {
                        Text(if (state.sentToScanner) "Sent to scanner" else "Send to scanner")
                    }
                    TextButton(onClick = vm::clearRoute) { Text("Clear") }
                }
                if (!scannerConnected) {
                    Text("Connect the Pi scanner to show this on its e-ink map.", style = MaterialTheme.typography.labelSmall)
                }
                HorizontalDivider(Modifier.padding(vertical = 8.dp))
                SectionLabel("Turns")
                r.turns.forEachIndexed { i, t ->
                    Text("${i + 1}. ${TurnList.describe(t)}", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(vertical = 2.dp))
                }
            }
        }
    }
}

@Composable
private fun CityPanel(state: RoutesUiState, vm: RoutesViewModel) {
    var query by rememberSaveable { mutableStateOf("") }
    SectionLabel("City completion", color = NightRadar.Green)
    state.cityView?.let { v ->
        val c = v.completion
        Spacer(Modifier.height(6.dp))
        Text(state.city?.name ?: "", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Text("${"%.1f".format(c.fraction * 100)}% of streets scanned", style = RadarText.number, color = NightRadar.Green)
        GaugeBar(c.fraction.toFloat(), NightRadar.Green, Modifier.padding(vertical = 8.dp), height = 8.dp)
        Text("${c.coveredSegments} of ${c.totalSegments} street segments · ${"%.1f".format(c.coveredM / 1000)} of ${"%.1f".format(c.totalM / 1000)} km",
            style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.height(12.dp))
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedButton(onClick = vm::findCitiesHere, enabled = state.busy == null) { Text("City here") }
    }
    OutlinedTextField(
        value = query, onValueChange = { query = it }, singleLine = true,
        label = { Text("Search a city by name") }, modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
        trailingIcon = { TextButton(onClick = { vm.searchCities(query) }) { Text("Search") } }
    )
    state.cities.forEach { area ->
        TextButton(onClick = { vm.selectCity(area) }) {
            Text(listOfNotNull(area.name, area.tags["is_in:state"] ?: area.tags["is_in"], area.adminLevel?.let { "level $it" }).joinToString(" · "))
        }
    }
    if (state.busy != null && state.cityView == null) CircularProgressIndicator(Modifier.padding(8.dp))
}
