package com.warwalking.app.ui

import android.view.Gravity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.LineString
import org.maplibre.geojson.Point

/**
 * Map rendering: MapLibre Android (open source, no API key) with
 * OpenFreeMap's "dark" style, which is built from OpenStreetMap data and is
 * free with no key or usage limit. MapLibre keeps an on-disk tile cache.
 * Attribution (OpenFreeMap, OpenMapTiles, OpenStreetMap contributors) stays on.
 */
const val MAP_STYLE_URL = "https://tiles.openfreemap.org/styles/dark"

@Composable
fun rememberMapView(): MapView {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // Night Radar navy while the style loads, instead of MapLibre's default beige.
    val mapView = remember {
        val options = org.maplibre.android.maps.MapLibreMapOptions.createFromAttributes(context)
            .foregroundLoadColor(android.graphics.Color.parseColor("#0A1222"))
        MapView(context, options).apply { onCreate(null) }
    }
    DisposableEffect(lifecycle, mapView) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> mapView.onStart()
                Lifecycle.Event.ON_RESUME -> mapView.onResume()
                Lifecycle.Event.ON_PAUSE -> mapView.onPause()
                Lifecycle.Event.ON_STOP -> mapView.onStop()
                else -> {}
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) mapView.onPause()
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) mapView.onStop()
            mapView.onDestroy()
        }
    }
    return mapView
}

/** A MapLibre map; [onReady] runs once the OSM style has loaded (add sources/layers there). */
@Composable
fun OsmMap(
    modifier: Modifier,
    center: LatLon?,
    zoom: Double,
    onReady: (MapLibreMap, Style) -> Unit,
) {
    val mapView = rememberMapView()
    LaunchedEffect(mapView) {
        mapView.getMapAsync { m ->
            m.uiSettings.isLogoEnabled = false
            m.uiSettings.isAttributionEnabled = true
            m.uiSettings.attributionGravity = Gravity.BOTTOM or Gravity.START
            m.uiSettings.isRotateGesturesEnabled = false
            m.cameraPosition = CameraPosition.Builder()
                .target(center?.let { org.maplibre.android.geometry.LatLng(it.lat, it.lon) } ?: org.maplibre.android.geometry.LatLng(39.0, -98.0))
                .zoom(if (center != null) zoom else 3.0)
                .build()
            m.setStyle(Style.Builder().fromUri(MAP_STYLE_URL)) { style -> onReady(m, style) }
        }
    }
    AndroidView(factory = { mapView }, modifier = modifier)
}

fun Style.geoJson(id: String): GeoJsonSource? = getSourceAs(id)

fun Style.ensureSource(id: String): GeoJsonSource =
    geoJson(id) ?: GeoJsonSource(id, FeatureCollection.fromFeatures(emptyList())).also { addSource(it) }

fun lineFeature(points: List<LatLon>, vararg props: Pair<String, String>): Feature =
    Feature.fromGeometry(LineString.fromLngLats(points.map { Point.fromLngLat(it.lon, it.lat) })).apply {
        props.forEach { (k, v) -> addStringProperty(k, v) }
    }

fun pointFeature(p: LatLon, weight: Double? = null): Feature =
    Feature.fromGeometry(Point.fromLngLat(p.lon, p.lat)).apply { weight?.let { addNumberProperty("w", it) } }

fun MapLibreMap.fit(box: BBox?, paddingPx: Int = 60) {
    box ?: return
    if (box.north - box.south < 1e-6 && box.east - box.west < 1e-6) {
        animateCamera(CameraUpdateFactory.newLatLngZoom(org.maplibre.android.geometry.LatLng(box.south, box.west), 15.0))
        return
    }
    runCatching { animateCamera(CameraUpdateFactory.newLatLngBounds(LatLngBounds.from(box.north, box.east, box.south, box.west), paddingPx)) }
}
