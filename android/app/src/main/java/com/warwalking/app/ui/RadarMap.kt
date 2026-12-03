package com.warwalking.app.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.DotDecimator
import com.warwalking.app.map.HexGrid
import com.warwalking.app.map.Sighting
import com.warwalking.app.map.SignalCoverage
import com.warwalking.app.map.SignalLevel
import com.warwalking.app.map.Target
import com.warwalking.app.service.GeotagSource
import com.warwalking.app.service.PhoneFix
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.rememberReduceMotion
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.gestures.MoveGestureDetector
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.FillLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.Point
import org.maplibre.geojson.Polygon
import kotlin.math.cos
import kotlin.math.sin

/** Which optional layers are on. */
data class MapLayers(
    /** Nearby OSM streets: scanned (green) vs fresh (red). */
    val streets: Boolean = true,
    /** "Signal coverage" hexagons. */
    val coverage: Boolean = false,
    /** Coverage for one band ("2.4", "5", "6", "ble"), or null for all. */
    val coverageBand: String? = null,
    /** Network dots for these bands only (empty = all). */
    val dotBands: Set<String> = emptySet(),
)

/** Everything one map draws; built about once a second for the live walk. */
data class MapFrame(
    /** The fix the map centres on: the phone's, or the Pi scanner's when that is the one geotagging ([meSource]). */
    val me: PhoneFix? = null,
    /** Whose fix [me] is (labels the puck); null = the phone's. */
    val meSource: GeotagSource? = null,
    val track: List<LatLon> = emptyList(),
    val targets: List<Target> = emptyList(),
    val sightings: List<Sighting> = emptyList(),
    val scanned: List<List<LatLon>> = emptyList(),
    val fresh: List<List<LatLon>> = emptyList(),
    val route: List<LatLon> = emptyList(),
    /** A selected target's own sightings (target detail). */
    val highlight: List<Sighting> = emptyList(),
    val highlightTarget: Target? = null,
)

private const val SRC_HEX = "wl-hex"
private const val SRC_STREETS = "wl-streets"
private const val SRC_ROUTE = "wl-route"
private const val SRC_TRACK = "wl-track"
private const val SRC_HL = "wl-hl"
private const val SRC_DOTS = "wl-dots"
private const val SRC_ACC = "wl-acc"
private const val SRC_ME = "wl-me"
private const val LAYER_DOTS = "wl-dots-layer"
private const val ARROW = "wl-arrow"

fun Color.hex(): String = String.format("#%06X", 0xFFFFFF and toArgb())

fun bandHex(wire: String?): String = NightRadar.band(wire).hex()

fun signalHex(rssi: Int): String = when (SignalCoverage.level(rssi)) {
    SignalLevel.STRONG -> NightRadar.Green.hex()
    SignalLevel.MEDIUM -> NightRadar.Gold.hex()
    SignalLevel.WEAK -> NightRadar.Danger.hex()
}

/**
 * The app's one map: OSM streets (OpenFreeMap dark, attribution on), the
 * walk's track in radar green, network dots by band (gold ring = new to this
 * phone; clustered to ~10 px so thousands stay fast), "Signal coverage"
 * hexagons, nearby scanned/fresh streets, the planned route and the phone's
 * position with accuracy and heading. Built on [OsmMap], so MapLibre's
 * lifecycle (start/stop/destroy) follows the screen.
 */
@Composable
fun RadarMap(
    modifier: Modifier,
    frame: MapFrame,
    layers: MapLayers = MapLayers(),
    /** Keep the camera on [MapFrame.me]. */
    follow: Boolean = false,
    /** False: no gestures (a preview card; tap handled by the caller). */
    interactive: Boolean = true,
    /** Fit the camera to this box once it's known (and whenever it changes). */
    fitTo: BBox? = null,
    initialZoom: Double = 16.5,
    onUserMoved: () -> Unit = {},
    onTargetTap: ((String) -> Unit)? = null,
) {
    val reduceMotion = rememberReduceMotion()
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    var style by remember { mutableStateOf<Style?>(null) }
    var cameraTick by remember { mutableIntStateOf(0) }
    val movedCallback by rememberUpdatedState(onUserMoved)
    val tapCallback by rememberUpdatedState(onTargetTap)
    val start = frame.me?.position ?: fitTo?.center ?: frame.track.firstOrNull() ?: frame.targets.firstOrNull()?.position

    OsmMap(modifier, start, initialZoom) { m, s ->
        addRadarLayers(s)
        m.uiSettings.setAllGesturesEnabled(interactive)
        m.uiSettings.isRotateGesturesEnabled = false
        m.uiSettings.isCompassEnabled = false
        m.addOnCameraIdleListener { cameraTick++ }
        m.addOnMoveListener(object : MapLibreMap.OnMoveListener {
            override fun onMoveBegin(detector: MoveGestureDetector) = movedCallback()
            override fun onMove(detector: MoveGestureDetector) = Unit
            override fun onMoveEnd(detector: MoveGestureDetector) = Unit
        })
        m.addOnMapClickListener { ll ->
            val cb = tapCallback ?: return@addOnMapClickListener false
            val p = m.projection.toScreenLocation(ll)
            val box = android.graphics.RectF(p.x - 24, p.y - 24, p.x + 24, p.y + 24)
            val hit = m.queryRenderedFeatures(box, LAYER_DOTS).firstOrNull()?.getStringProperty("mac")
            if (hit != null) { cb(hit); true } else false
        }
        map = m
        style = s
    }

    // Static layers (everything but the dots): pushed when the frame changes, at most ~1 Hz for a live walk.
    LaunchedEffect(style, frame, layers) {
        val s = style ?: return@LaunchedEffect
        val hexes = if (layers.coverage) withContext(Dispatchers.Default) { hexFeatures(frame.sightings, layers.coverageBand) } else emptyList()
        if (!s.isFullyLoaded) return@LaunchedEffect
        s.geoJson(SRC_HEX)?.setGeoJson(FeatureCollection.fromFeatures(hexes))
        val streets = if (!layers.streets) emptyList() else
            frame.fresh.filter { it.size >= 2 }.map { lineFeature(it, "s" to "fresh") } +
                frame.scanned.filter { it.size >= 2 }.map { lineFeature(it, "s" to "scanned") }
        s.geoJson(SRC_STREETS)?.setGeoJson(FeatureCollection.fromFeatures(streets))
        s.geoJson(SRC_ROUTE)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(frame.route.takeIf { it.size >= 2 }?.let { lineFeature(it) })))
        s.geoJson(SRC_TRACK)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(frame.track.takeIf { it.size >= 2 }?.let { lineFeature(it) })))
        s.geoJson(SRC_HL)?.setGeoJson(FeatureCollection.fromFeatures(highlightFeatures(frame)))
        val me = frame.me
        s.geoJson(SRC_ACC)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(me?.accuracyM?.takeIf { it > 3 }?.let { accuracyCircle(me.position, it) })))
        s.geoJson(SRC_ME)?.setGeoJson(FeatureCollection.fromFeatures(listOfNotNull(me?.let { f ->
            Feature.fromGeometry(Point.fromLngLat(f.lon, f.lat)).apply {
                val b = f.bearing
                if (b != null && f.moving) addNumberProperty("b", b) else addNumberProperty("b", -1)
                // Pi scanner fix: violet puck; phone: cyan.
                addStringProperty("c", if (frame.meSource == GeotagSource.SCANNER) NightRadar.Band6.hex() else NightRadar.Cyan.hex())
            }
        })))
    }

    // Dots: re-clustered when the targets change or the zoom settles.
    LaunchedEffect(style, frame.targets, layers.dotBands, cameraTick) {
        val s = style ?: return@LaunchedEffect
        val m = map ?: return@LaunchedEffect
        val zoom = m.cameraPosition.zoom
        val targets = frame.targets
        val features = withContext(Dispatchers.Default) {
            val shown = if (layers.dotBands.isEmpty()) targets else targets.filter { (it.band ?: "") in layers.dotBands }
            val lat = shown.firstOrNull()?.lat ?: 0.0
            DotDecimator.decimate(shown, DotDecimator.metersForPixels(10.0, zoom, lat)).map { d ->
                Feature.fromGeometry(Point.fromLngLat(d.lon, d.lat)).apply {
                    addStringProperty("mac", d.mac)
                    addStringProperty("c", bandHex(d.band))
                    addNumberProperty("r", (3.5 + kotlin.math.min(d.count, 25) * 0.25))
                    addStringProperty("sc", if (d.isNew) NightRadar.Gold.hex() else "#0A1222")
                    addNumberProperty("sw", if (d.isNew) 2.0 else 1.0)
                }
            }
        }
        if (s.isFullyLoaded) s.geoJson(SRC_DOTS)?.setGeoJson(FeatureCollection.fromFeatures(features))
    }

    // Follow-me camera.
    LaunchedEffect(map, follow, frame.me) {
        val m = map ?: return@LaunchedEffect
        val me = frame.me ?: return@LaunchedEffect
        if (!follow) return@LaunchedEffect
        // First fix (map still at the continent view): jump straight in to street level.
        if (m.cameraPosition.zoom < 12) {
            m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(me.lat, me.lon), initialZoom))
            cameraTick++
            return@LaunchedEffect
        }
        val update = CameraUpdateFactory.newLatLng(LatLng(me.lat, me.lon))
        if (reduceMotion) m.moveCamera(update) else m.easeCamera(update, 700)
    }

    LaunchedEffect(map, fitTo) {
        val m = map ?: return@LaunchedEffect
        val box = fitTo ?: return@LaunchedEffect
        if (box.north - box.south < 1e-6 && box.east - box.west < 1e-6) {
            m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(box.south, box.west), 16.0))
        } else {
            runCatching {
                // Extra room at the top for the chips that sit over the map.
                val d = android.content.res.Resources.getSystem().displayMetrics.density
                m.moveCamera(CameraUpdateFactory.newLatLngBounds(
                    org.maplibre.android.geometry.LatLngBounds.from(box.north, box.east, box.south, box.west),
                    (24 * d).toInt(), (100 * d).toInt(), (24 * d).toInt(), (24 * d).toInt()))
            }
        }
        cameraTick++
    }
}

private fun hexFeatures(sightings: List<Sighting>, band: String?): List<Feature> {
    val grid = HexGrid()
    return SignalCoverage.bin(sightings, band, grid).map { c ->
        val ring = grid.corners(c.q, c.r).map { Point.fromLngLat(it.second, it.first) }
        Feature.fromGeometry(Polygon.fromLngLats(listOf(ring + ring.first()))).apply {
            addStringProperty("c", signalHex(c.bestRssi))
        }
    }
}

private fun highlightFeatures(frame: MapFrame): List<Feature> {
    val out = frame.highlight.map { s ->
        Feature.fromGeometry(Point.fromLngLat(s.lon, s.lat)).apply {
            addStringProperty("c", signalHex(s.rssi))
            addNumberProperty("r", 4.0)
        }
    }.toMutableList()
    frame.highlightTarget?.let { t ->
        out += Feature.fromGeometry(Point.fromLngLat(t.lon, t.lat)).apply {
            addStringProperty("c", NightRadar.Gold.hex())
            addNumberProperty("r", 9.0)
        }
    }
    return out
}

/** A 48-point polygon of [radiusM] around [c] (the GPS accuracy halo). */
private fun accuracyCircle(c: LatLon, radiusM: Double): Feature {
    val dLat = radiusM / Geo.METERS_PER_DEG_LAT
    val dLon = radiusM / (Geo.METERS_PER_DEG_LAT * cos(Math.toRadians(c.lat)).coerceAtLeast(0.01))
    val ring = (0..48).map { i ->
        val a = 2 * Math.PI * i / 48
        Point.fromLngLat(c.lon + dLon * cos(a), c.lat + dLat * sin(a))
    }
    return Feature.fromGeometry(Polygon.fromLngLats(listOf(ring)))
}

private fun color(hex: String) = android.graphics.Color.parseColor(hex)

private fun addRadarLayers(style: Style) {
    listOf(SRC_HEX, SRC_STREETS, SRC_ROUTE, SRC_TRACK, SRC_HL, SRC_DOTS, SRC_ACC, SRC_ME).forEach { style.ensureSource(it) }
    style.addImage(ARROW, arrowBitmap())
    style.addLayer(FillLayer("wl-hex-layer", SRC_HEX).withProperties(
        PropertyFactory.fillColor(Expression.toColor(Expression.get("c"))),
        PropertyFactory.fillOpacity(0.32f),
        PropertyFactory.fillOutlineColor(color("#0A1222")),
    ))
    style.addLayer(LineLayer("wl-streets-layer", SRC_STREETS).withProperties(
        PropertyFactory.lineColor(Expression.match(Expression.get("s"), Expression.color(color(NightRadar.MAP_FRESH)),
            Expression.stop("scanned", Expression.color(color(NightRadar.MAP_SCANNED))))),
        PropertyFactory.lineWidth(2.2f),
        PropertyFactory.lineOpacity(0.55f),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(LineLayer("wl-route-layer", SRC_ROUTE).withProperties(
        PropertyFactory.lineColor(color(NightRadar.MAP_ROUTE)),
        PropertyFactory.lineWidth(5f),
        PropertyFactory.lineOpacity(0.85f),
        PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(LineLayer("wl-track-glow", SRC_TRACK).withProperties(
        PropertyFactory.lineColor(color(NightRadar.MAP_SCANNED)),
        PropertyFactory.lineWidth(10f),
        PropertyFactory.lineOpacity(0.18f),
        PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(LineLayer("wl-track-layer", SRC_TRACK).withProperties(
        PropertyFactory.lineColor(color(NightRadar.MAP_SCANNED)),
        PropertyFactory.lineWidth(3f),
        PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
        PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
    ))
    style.addLayer(CircleLayer(LAYER_DOTS, SRC_DOTS).withProperties(
        PropertyFactory.circleColor(Expression.toColor(Expression.get("c"))),
        PropertyFactory.circleRadius(Expression.get("r")),
        PropertyFactory.circleOpacity(0.9f),
        PropertyFactory.circleStrokeColor(Expression.toColor(Expression.get("sc"))),
        PropertyFactory.circleStrokeWidth(Expression.get("sw")),
    ))
    style.addLayer(CircleLayer("wl-hl-layer", SRC_HL).withProperties(
        PropertyFactory.circleColor(Expression.toColor(Expression.get("c"))),
        PropertyFactory.circleRadius(Expression.get("r")),
        PropertyFactory.circleStrokeColor(color("#0A1222")),
        PropertyFactory.circleStrokeWidth(1.5f),
    ))
    style.addLayer(FillLayer("wl-acc-layer", SRC_ACC).withProperties(
        PropertyFactory.fillColor(color(NightRadar.Cyan.hex())),
        PropertyFactory.fillOpacity(0.14f),
        PropertyFactory.fillOutlineColor(color(NightRadar.Cyan.hex())),
    ))
    style.addLayer(SymbolLayer("wl-heading", SRC_ME).withProperties(
        PropertyFactory.iconImage(ARROW),
        PropertyFactory.iconRotate(Expression.get("b")),
        PropertyFactory.iconRotationAlignment(Property.ICON_ROTATION_ALIGNMENT_MAP),
        PropertyFactory.iconAllowOverlap(true),
        PropertyFactory.iconIgnorePlacement(true),
        PropertyFactory.iconOpacity(Expression.step(Expression.get("b"), Expression.literal(0f), Expression.stop(0, 1f))),
    ))
    style.addLayer(CircleLayer("wl-me-layer", SRC_ME).withProperties(
        PropertyFactory.circleColor(Expression.toColor(Expression.get("c"))),
        PropertyFactory.circleRadius(7f),
        PropertyFactory.circleStrokeColor(color("#EAF2FF")),
        PropertyFactory.circleStrokeWidth(2.5f),
    ))
}

/** Heading wedge drawn ahead of the position dot (points up = north; rotated by bearing). */
private fun arrowBitmap(): Bitmap {
    val size = 120
    val c0 = size / 2f
    val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val c = Canvas(bmp)
    val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = NightRadar.Cyan.toArgb(); alpha = 210 }
    // A wedge from just outside the dot to the top edge.
    val path = Path().apply {
        moveTo(c0, 4f)
        lineTo(c0 + 20f, c0 - 14f)
        lineTo(c0, c0 - 24f)
        lineTo(c0 - 20f, c0 - 14f)
        close()
    }
    c.drawPath(path, p)
    return bmp
}
