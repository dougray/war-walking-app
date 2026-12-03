package com.warwalking.app.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * "Night Radar": the shared WarWalker look (the iPhone app uses the same
 * tokens). Dark-first, navy base, radar-green primary with a cyan second
 * accent, and one fixed color per radio band so 2.4 / 5 / 6 GHz / BLE read the
 * same everywhere (chips, gauges, blips, history stats). Dynamic color stays
 * off: the band colors are part of the information, not decoration.
 */
object NightRadar {
    // Base
    val BackgroundTop = Color(0xFF070B14)
    val BackgroundBottom = Color(0xFF0B1424)
    val Surface = Color(0xFF111A2E)
    val SurfaceHigh = Color(0xFF16223A)
    val SurfaceInset = Color(0xFF0A1222)
    val Border = Color(0xFF1F2B45)

    // Accents
    val Green = Color(0xFF3DFFA2)
    val Cyan = Color(0xFF36D6FF)
    val Danger = Color(0xFFFF4D6D)
    val DangerEnd = Color(0xFFFF8A5B)
    val Amber = Color(0xFFFFB547)
    val Gold = Color(0xFFFFD84D)

    // Radio bands
    val Band24 = Color(0xFF4DA3FF)
    val Band5 = Color(0xFF2EE6C9)
    val Band6 = Color(0xFFB57BFF)
    val BandBle = Color(0xFFFF9F43)

    // Map layers (MapLibre wants hex strings)
    const val MAP_SCANNED = "#3DFFA2"
    const val MAP_FRESH = "#FF4D6D"
    const val MAP_ROUTE = "#FFC94D"
    val MapRoute = Color(0xFFFFC94D)

    // Text
    val TextPrimary = Color(0xFFEAF2FF)
    val TextSecondary = Color(0xFF8A9BB8)
    /** Dark ink for text on the green/cyan and red/orange gradients. */
    val OnAccent = Color(0xFF04140C)

    val backgroundBrush: Brush get() = Brush.verticalGradient(listOf(BackgroundTop, BackgroundBottom))
    val primaryBrush: Brush get() = Brush.horizontalGradient(listOf(Green, Cyan))
    val dangerBrush: Brush get() = Brush.horizontalGradient(listOf(Danger, DangerEnd))

    /** Band color from the wire name ("2.4", "5", "6", "ble") or the live row type ("BLE"). */
    fun band(wire: String?): Color = when (wire?.lowercase()) {
        "2.4" -> Band24
        "5" -> Band5
        "6" -> Band6
        "ble" -> BandBle
        else -> Cyan
    }
}

val WarWalkingColorScheme = darkColorScheme(
    primary = NightRadar.Green,
    onPrimary = NightRadar.OnAccent,
    primaryContainer = Color(0xFF0E3326),
    onPrimaryContainer = NightRadar.Green,
    inversePrimary = Color(0xFF00875A),

    secondary = NightRadar.Cyan,
    onSecondary = Color(0xFF021820),
    secondaryContainer = Color(0xFF0D2C3A),
    onSecondaryContainer = NightRadar.Cyan,

    tertiary = NightRadar.Gold,
    onTertiary = Color(0xFF1E1600),
    tertiaryContainer = Color(0xFF2E2810),
    onTertiaryContainer = NightRadar.Gold,

    background = NightRadar.BackgroundTop,
    onBackground = NightRadar.TextPrimary,
    surface = NightRadar.Surface,
    onSurface = NightRadar.TextPrimary,
    surfaceVariant = NightRadar.SurfaceHigh,
    onSurfaceVariant = NightRadar.TextSecondary,
    surfaceTint = Color.Transparent,
    inverseSurface = NightRadar.TextPrimary,
    inverseOnSurface = NightRadar.BackgroundTop,

    error = NightRadar.Danger,
    onError = Color(0xFF1A0710),
    errorContainer = Color(0xFF3A1220),
    onErrorContainer = NightRadar.Danger,

    // Text-field borders need 3:1 against the card (#5B6B8C is ~3.2:1 on #111A2E);
    // the 1 dp card border stays the quieter #1F2B45.
    outline = Color(0xFF5B6B8C),
    outlineVariant = NightRadar.Border,
    scrim = Color.Black,

    surfaceBright = Color(0xFF1C2944),
    surfaceDim = NightRadar.BackgroundTop,
    surfaceContainerLowest = NightRadar.BackgroundTop,
    surfaceContainerLow = NightRadar.BackgroundBottom,
    surfaceContainer = NightRadar.Surface,
    surfaceContainerHigh = NightRadar.SurfaceHigh,
    surfaceContainerHighest = Color(0xFF1C2944),
)

private val base = Typography()
private val Sans = FontFamily.SansSerif
private fun TextStyle.sans(weight: FontWeight? = null) = copy(fontFamily = Sans, fontWeight = weight ?: fontWeight)

val WarWalkingTypography = Typography(
    displayLarge = base.displayLarge.sans(),
    displayMedium = base.displayMedium.sans(),
    displaySmall = base.displaySmall.sans(),
    headlineLarge = base.headlineLarge.sans(FontWeight.Bold),
    headlineMedium = base.headlineMedium.sans(FontWeight.Bold),
    headlineSmall = base.headlineSmall.sans(FontWeight.Bold),
    titleLarge = base.titleLarge.sans(FontWeight.Bold),
    titleMedium = base.titleMedium.sans(FontWeight.SemiBold),
    titleSmall = base.titleSmall.sans(),
    bodyLarge = base.bodyLarge.sans(),
    bodyMedium = base.bodyMedium.sans(),
    bodySmall = base.bodySmall.sans(),
    labelLarge = base.labelLarge.sans(FontWeight.SemiBold),
    labelMedium = base.labelMedium.sans(),
    labelSmall = base.labelSmall.sans(),
)

/** Big readouts: heavy weight, tabular figures so counters don't jitter as digits change. */
object RadarText {
    val bigNumber = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Black, fontSize = 34.sp, lineHeight = 38.sp, fontFeatureSettings = "tnum")
    val number = TextStyle(fontFamily = Sans, fontWeight = FontWeight.ExtraBold, fontSize = 24.sp, lineHeight = 28.sp, fontFeatureSettings = "tnum")
    val smallNumber = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Bold, fontSize = 16.sp, lineHeight = 20.sp, fontFeatureSettings = "tnum")
    /** Uppercase, letter-spaced section labels. */
    val sectionLabel = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Bold, fontSize = 11.sp, lineHeight = 14.sp, letterSpacing = 1.6.sp)
}

@Composable
fun WarWalkingTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = WarWalkingColorScheme,
        typography = WarWalkingTypography,
        content = content,
    )
}
