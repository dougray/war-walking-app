package com.warwalking.app.ui.theme

import android.provider.Settings
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

val CardShape: Shape = RoundedCornerShape(18.dp)

/** Honors Settings > Accessibility > "Remove animations" (animator scale 0). */
@Composable
fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }
}

/** Full-screen navy gradient every tab sits on. */
@Composable
fun NightRadarBackground(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    // No Surface above the tabs any more, so set the default text/icon color here
    // (otherwise un-styled Text falls back to black).
    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides NightRadar.TextPrimary) {
        Box(modifier.fillMaxSize().background(NightRadar.backgroundBrush), content = content)
    }
}

/** The standard card: #111A2E, 1 dp #1F2B45 border, 18 dp corners. */
@Composable
fun RadarCard(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    onClickLabel: String? = null,
    borderColor: Color = NightRadar.Border,
    background: Brush? = null,
    contentPadding: PaddingValues = PaddingValues(16.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    val clickModifier = if (onClick != null) Modifier.clickable(onClickLabel = onClickLabel, onClick = onClick) else Modifier
    Surface(
        modifier = modifier,
        shape = CardShape,
        color = NightRadar.Surface,
        contentColor = NightRadar.TextPrimary,
        border = BorderStroke(1.dp, borderColor),
    ) {
        Column(
            Modifier
                .then(if (background != null) Modifier.background(background) else Modifier)
                .then(clickModifier)
                .padding(contentPadding),
            content = content,
        )
    }
}

/** Uppercase, letter-spaced label that heads every card/section. */
@Composable
fun SectionLabel(text: String, modifier: Modifier = Modifier, color: Color = NightRadar.TextSecondary) {
    Text(text.uppercase(), style = RadarText.sectionLabel, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
}

/**
 * Primary action: green→cyan gradient pill (or red→orange when [destructive]).
 * Drawn by hand rather than via Button so the gradient fills the whole shape.
 */
@Composable
fun GradientButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    destructive: Boolean = false,
    loading: Boolean = false,
    height: Dp = 52.dp,
    textStyle: TextStyle = MaterialTheme.typography.labelLarge.copy(fontSize = 16.sp, letterSpacing = 0.6.sp),
) {
    val shape = RoundedCornerShape(height / 2)
    val brush = when {
        !enabled -> Brush.horizontalGradient(listOf(NightRadar.SurfaceHigh, NightRadar.SurfaceHigh))
        destructive -> NightRadar.dangerBrush
        else -> NightRadar.primaryBrush
    }
    val ink = if (enabled) NightRadar.OnAccent else NightRadar.TextSecondary
    Box(
        modifier
            .heightIn(min = height)
            .clip(shape)
            .background(brush)
            .then(if (!enabled) Modifier.border(1.dp, NightRadar.Border, shape) else Modifier)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 20.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
            if (loading) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.5.dp, color = ink)
                Spacer(Modifier.width(10.dp))
            } else if (icon != null) {
                // The label names the action; the icon is decoration for TalkBack.
                Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(24.dp))
                Spacer(Modifier.width(10.dp))
            }
            Text(text, style = textStyle, color = ink, maxLines = 1)
        }
    }
}

/** Small band pill: "2.4", "5", "6", "BLE" in that band's color. */
@Composable
fun BandChip(wire: String?, modifier: Modifier = Modifier, label: String? = null) {
    val color = NightRadar.band(wire)
    val text = label ?: when (wire?.lowercase()) {
        "ble" -> "BLE"
        null -> "WI-FI"
        else -> "$wire GHz"
    }
    Box(
        modifier
            .clip(RoundedCornerShape(6.dp))
            .background(color.copy(alpha = 0.16f))
            .border(1.dp, color.copy(alpha = 0.45f), RoundedCornerShape(6.dp))
            .padding(horizontal = 6.dp, vertical = 2.dp)
    ) {
        Text(text, color = color, fontSize = 10.sp, lineHeight = 12.sp, style = RadarText.sectionLabel.copy(letterSpacing = 0.6.sp), maxLines = 1)
    }
}

/** A tinted stat pill (history cards): colored dot + label + value. */
@Composable
fun StatChip(label: String, value: String, color: Color, modifier: Modifier = Modifier) {
    Row(
        modifier
            .clip(RoundedCornerShape(50))
            .background(color.copy(alpha = 0.12f))
            .border(1.dp, color.copy(alpha = 0.35f), RoundedCornerShape(50))
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(color))
        Spacer(Modifier.width(6.dp))
        Text(label, color = NightRadar.TextSecondary, fontSize = 11.sp, maxLines = 1)
        Spacer(Modifier.width(4.dp))
        Text(value, color = color, style = RadarText.smallNumber.copy(fontSize = 12.sp, lineHeight = 14.sp), maxLines = 1)
    }
}

/** Gold "NEW" tag for networks that just appeared. */
@Composable
fun NewBadge(modifier: Modifier = Modifier) {
    Box(
        modifier
            .clip(RoundedCornerShape(4.dp))
            .background(NightRadar.Gold)
            .padding(horizontal = 5.dp, vertical = 1.dp)
    ) {
        Text("NEW", color = Color(0xFF231A00), fontSize = 9.sp, lineHeight = 11.sp, style = RadarText.sectionLabel.copy(letterSpacing = 0.8.sp))
    }
}

/** Four rising bars; how many are lit depends on [rssi]. */
@Composable
fun SignalBars(rssi: Int, color: Color, modifier: Modifier = Modifier) {
    val lit = when {
        rssi >= -55 -> 4
        rssi >= -67 -> 3
        rssi >= -78 -> 2
        else -> 1
    }
    Canvas(modifier.size(width = 18.dp, height = 14.dp)) {
        val gap = size.width * 0.08f
        val w = (size.width - gap * 3) / 4
        for (i in 0 until 4) {
            val h = size.height * (0.35f + 0.65f * (i + 1) / 4f)
            drawRoundRect(
                color = if (i < lit) color else NightRadar.Border,
                topLeft = Offset(i * (w + gap), size.height - h),
                size = Size(w, h),
                cornerRadius = CornerRadius(w / 3, w / 3),
            )
        }
    }
}

/** Status dot with a soft pulse ring; static when [pulse] is false or animations are off. */
@Composable
fun PulsingDot(color: Color, modifier: Modifier = Modifier, pulse: Boolean = true, size: Dp = 10.dp) {
    val reduce = rememberReduceMotion()
    val animate = pulse && !reduce
    val transition = rememberInfiniteTransition(label = "pulse")
    val phase by transition.animateFloat(
        initialValue = 0f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1400), RepeatMode.Restart), label = "pulsePhase",
    )
    Canvas(modifier.size(size * 2)) {
        val r = this.size.minDimension / 4
        if (animate) {
            drawCircle(color.copy(alpha = 0.45f * (1 - phase)), radius = r * (1 + phase))
        } else {
            drawCircle(color.copy(alpha = 0.18f), radius = r * 1.7f)
        }
        drawCircle(color, radius = r)
    }
}

/** Icon in a tinted rounded square (settings rows, section headers). */
@Composable
fun IconTile(icon: ImageVector, tint: Color, modifier: Modifier = Modifier, size: Dp = 34.dp) {
    Box(
        modifier
            .size(size)
            .clip(RoundedCornerShape(10.dp))
            .background(tint.copy(alpha = 0.16f))
            .border(1.dp, tint.copy(alpha = 0.30f), RoundedCornerShape(10.dp)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(size * 0.56f))
    }
}

/** Card header used by Settings / Training: icon tile + title (+ optional trailing). */
@Composable
fun SectionHeader(title: String, icon: ImageVector, tint: Color, modifier: Modifier = Modifier, subtitle: String? = null) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconTile(icon, tint)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = NightRadar.TextPrimary)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary)
        }
    }
}

/** A number that rolls up/down when it changes (instant when animations are off). */
@Composable
fun AnimatedCounter(text: String, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    val reduce = rememberReduceMotion()
    if (reduce) {
        Text(text, style = style, color = color, modifier = modifier, maxLines = 1)
        return
    }
    AnimatedContent(
        targetState = text,
        transitionSpec = {
            (slideInVertically { it / 2 } + fadeIn()) togetherWith (slideOutVertically { -it / 2 } + fadeOut())
        },
        label = "counter",
        modifier = modifier,
    ) { value -> Text(value, style = style, color = color, maxLines = 1) }
}

/** Label over a big animated number, tinted by [accent]. */
@Composable
fun StatTile(
    label: String,
    value: String,
    accent: Color,
    modifier: Modifier = Modifier,
    sub: String? = null,
    valueStyle: TextStyle = RadarText.number,
    extra: @Composable ColumnScope.() -> Unit = {},
) {
    RadarCard(
        modifier = modifier,
        background = Brush.verticalGradient(listOf(accent.copy(alpha = 0.10f), Color.Transparent)),
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
    ) {
        SectionLabel(label, color = accent.copy(alpha = 0.85f))
        Spacer(Modifier.height(4.dp))
        AnimatedCounter(value, valueStyle, NightRadar.TextPrimary)
        if (sub != null) Text(sub, style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary, maxLines = 1)
        extra()
    }
}

/** Horizontal gauge: rounded track with a band-colored fill. */
@Composable
fun GaugeBar(fraction: Float, color: Color, modifier: Modifier = Modifier, height: Dp = 6.dp) {
    Box(
        modifier
            .fillMaxWidth()
            .height(height)
            .clip(RoundedCornerShape(50))
            .background(NightRadar.Border)
    ) {
        Box(
            Modifier
                .fillMaxWidth(fraction.coerceIn(0f, 1f))
                .height(height)
                .clip(RoundedCornerShape(50))
                .background(Brush.horizontalGradient(listOf(color.copy(alpha = 0.7f), color)))
        )
    }
}

/** Dims content to signal "nothing here yet" without changing layout. */
fun Modifier.muted(muted: Boolean): Modifier = if (muted) alpha(0.55f) else this

@Composable
fun FillBox(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) =
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center, content = content)
