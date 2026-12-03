package com.warwalking.app.ui.theme

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.warwalking.app.service.LiveScanEntry
import kotlin.math.cos
import kotlin.math.sin

/** How long a blip stays on the scope after its network was last heard. */
private const val BLIP_LIFE_MS = 20_000L

/**
 * The walk dashboard's radar scope: range rings, a rotating sweep and one
 * band-colored blip per recently heard network, fading as it ages. The blip's
 * bearing is a stable hash of the MAC (there is no real bearing) and its
 * distance from center follows signal strength - closer means stronger.
 * Sweeps fast while [active], slowly when idle, and holds still when the
 * system "Remove animations" setting is on.
 */
@Composable
fun RadarView(entries: List<LiveScanEntry>, active: Boolean, modifier: Modifier = Modifier) {
    val reduce = rememberReduceMotion()
    val transition = rememberInfiniteTransition(label = "radar")
    val period = if (active) 3600 else 9000
    val sweep by transition.animateFloat(
        initialValue = 0f, targetValue = 360f,
        animationSpec = infiniteRepeatable(tween(period, easing = LinearEasing), RepeatMode.Restart),
        label = "sweep",
    )

    // A frame clock so blips fade smoothly; read only in the draw phase, so it
    // redraws the canvas without recomposing anything.
    val now = remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(active, reduce, entries) {
        now.longValue = System.currentTimeMillis()
        if (!active || reduce) return@LaunchedEffect
        while (true) withFrameMillis { now.longValue = System.currentTimeMillis() }
    }

    val ring = NightRadar.Green.copy(alpha = 0.16f)
    val green = NightRadar.Green
    val description = if (active) "Radar, ${entries.size} networks nearby" else "Radar, idle"

    Canvas(modifier.semantics { contentDescription = description }) {
        val r = size.minDimension / 2f
        val c = Offset(size.width / 2f, size.height / 2f)

        drawCircle(
            Brush.radialGradient(listOf(Color(0xFF0F2A2E), NightRadar.SurfaceInset), center = c, radius = r),
            radius = r, center = c,
        )
        for (i in 1..4) drawCircle(ring, radius = r * i / 4f, center = c, style = Stroke(width = 1.dp.toPx()))
        val dash = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx()))
        drawLine(ring, Offset(c.x - r, c.y), Offset(c.x + r, c.y), strokeWidth = 1.dp.toPx(), pathEffect = dash)
        drawLine(ring, Offset(c.x, c.y - r), Offset(c.x, c.y + r), strokeWidth = 1.dp.toPx(), pathEffect = dash)
        drawCircle(green.copy(alpha = 0.35f), radius = r, center = c, style = Stroke(width = 1.5.dp.toPx()))

        val angle = if (reduce) 315f else sweep
        val trail = if (active) 0.55f else 0.28f
        rotate(angle, pivot = c) {
            drawCircle(
                Brush.sweepGradient(
                    0f to Color.Transparent,
                    0.72f to Color.Transparent,
                    1f to green.copy(alpha = trail),
                    center = c,
                ),
                radius = r, center = c,
            )
            drawLine(green.copy(alpha = if (active) 0.95f else 0.6f), c, Offset(c.x + r, c.y), strokeWidth = 2.dp.toPx())
        }

        val t = now.longValue
        entries.forEach { e ->
            val age = t - e.lastSeenAt
            if (age < 0 || age > BLIP_LIFE_MS) return@forEach
            val life = 1f - age.toFloat() / BLIP_LIFE_MS
            val bearing = Math.toRadians(((e.mac.hashCode() and 0x7fffffff) % 360).toDouble())
            val strength = ((e.rssi + 95).coerceIn(0, 65)) / 65f
            val dist = r * (0.92f - 0.74f * strength)
            val p = Offset(c.x + (dist * cos(bearing)).toFloat(), c.y + (dist * sin(bearing)).toFloat())
            val color = NightRadar.band(e.band ?: if (e.type == "BLE") "ble" else null)
            drawCircle(color.copy(alpha = 0.28f * life), radius = 7.dp.toPx(), center = p)
            drawCircle(color.copy(alpha = 0.35f + 0.65f * life), radius = 3.dp.toPx(), center = p)
        }

        drawCircle(green.copy(alpha = 0.25f), radius = 7.dp.toPx(), center = c)
        drawCircle(green, radius = 3.5.dp.toPx(), center = c)
    }
}
