package com.warwalking.app.share

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import androidx.core.content.FileProvider
import com.warwalking.app.data.StreakCalculator
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.isSimulated
import com.warwalking.app.data.pointsEarned
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import java.io.File
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min

/**
 * Share card: a 1080x1350 image of a finished walk for Instagram, Messages and so on.
 *
 * Privacy: the route is drawn on a plain grid with no map tiles or place names, and by
 * default the first and last [TRIM_METERS] of the route are cut off so the card never
 * shows where you start and finish (usually home). Same rules as the iOS card.
 */
object RouteTrim {
    const val TRIM_METERS = 150.0

    fun length(pts: List<LatLon>): Double = pts.zipWithNext().sumOf { (a, b) -> Geo.distance(a, b) }

    /**
     * Points whose path distance from the start AND from the end is at least [meters].
     * A route too short to keep anything after trimming gives an empty list (the card
     * then shows no route rather than a sliver that could give the start away).
     */
    fun trim(pts: List<LatLon>, meters: Double): List<LatLon> {
        if (meters <= 0) return pts
        if (pts.size < 2 || length(pts) <= meters * 2) return emptyList()
        val cum = ArrayList<Double>(pts.size).apply { add(0.0) }
        for (i in 1 until pts.size) cum.add(cum[i - 1] + Geo.distance(pts[i - 1], pts[i]))
        val total = cum.last()
        return pts.filterIndexed { i, _ -> cum[i] >= meters && total - cum[i] >= meters }
    }
}

/** Fits lat/lon into a rectangle (equirectangular, aspect preserved, north up). */
object RouteProjector {
    fun project(route: List<LatLon>, width: Float, height: Float, padding: Float): List<Pair<Float, Float>> {
        if (route.isEmpty()) return emptyList()
        val midLat = (route.minOf { it.lat } + route.maxOf { it.lat }) / 2
        val k = cos(Math.toRadians(midLat))
        val xs = route.map { it.lon * k }
        val ys = route.map { -it.lat }
        val minX = xs.min(); val maxX = xs.max(); val minY = ys.min(); val maxY = ys.max()
        val w = max(maxX - minX, 1e-9); val h = max(maxY - minY, 1e-9)
        val scale = min((width - padding * 2) / w, (height - padding * 2) / h)
        val offX = (width - w * scale) / 2; val offY = (height - h * scale) / 2
        return xs.indices.map { i -> ((offX + (xs[i] - minX) * scale).toFloat()) to ((offY + (ys[i] - minY) * scale).toFloat()) }
    }
}

data class ShareCardData(
    val title: String,
    val date: String,
    val distance: String,
    val unitLabel: String,
    val duration: String,
    val pace: String,
    val networks: Int,
    val newToYou: Int,
    val points: Long,
    val streak: Int,
    val wifi24: Int,
    val wifi5: Int,
    val wifi6: Int,
    val ble: Int,
    val demo: Boolean,
    val route: List<LatLon>,
)

object ShareCardRenderer {
    const val WIDTH = 1080
    const val HEIGHT = 1350

    internal const val BG_TOP = 0xFF070B14.toInt()
    internal const val BG_BOTTOM = 0xFF0B1424.toInt()
    internal const val SURFACE = 0xFF111A2E.toInt()
    internal const val STROKE = 0xFF1F2B45.toInt()
    internal const val GREEN = 0xFF3DFFA2.toInt()
    internal const val GOLD = 0xFFFFD84D.toInt()
    internal const val AMBER = 0xFFFFB547.toInt()
    internal const val TEXT = 0xFFEAF2FF.toInt()
    internal const val MUTED = 0xFF8A9BB8.toInt()

    internal fun paint(color: Int, size: Float, bold: Boolean = true, align: Paint.Align = Paint.Align.LEFT) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color; textSize = size; textAlign = align
        typeface = Typeface.create(Typeface.DEFAULT, if (bold) Typeface.BOLD else Typeface.NORMAL)
    }

    fun render(d: ShareCardData): Bitmap {
        val bmp = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawRect(0f, 0f, WIDTH.toFloat(), HEIGHT.toFloat(), Paint().apply {
            shader = LinearGradient(0f, 0f, 0f, HEIGHT.toFloat(), BG_TOP, BG_BOTTOM, Shader.TileMode.CLAMP)
        })
        val left = 64f; val right = WIDTH - 64f

        // header
        c.drawText(fit(d.title, paint(TEXT, 54f), 700f), left, 130f, paint(TEXT, 54f))
        c.drawText(d.date, left, 182f, paint(MUTED, 30f))
        if (d.demo) {
            val p = paint(BG_TOP, 28f, align = Paint.Align.CENTER)
            val r = RectF(right - 128f, 70f, right, 120f)
            c.drawRoundRect(r, 25f, 25f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = AMBER })
            c.drawText("DEMO", r.centerX(), r.centerY() + 10f, p)
        }

        // route panel
        val panel = RectF(left, 216f, right, 686f)
        c.drawRoundRect(panel, 28f, 28f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = SURFACE })
        val grid = Paint().apply { color = (STROKE and 0x00FFFFFF) or (0x99 shl 24); strokeWidth = 1f }
        for (i in 1 until 8) {
            val x = panel.left + panel.width() * i / 8; val y = panel.top + panel.height() * i / 8
            c.drawLine(x, panel.top, x, panel.bottom, grid); c.drawLine(panel.left, y, panel.right, y, grid)
        }
        c.drawRoundRect(panel, 28f, 28f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = STROKE; style = Paint.Style.STROKE; strokeWidth = 2f })
        val pts = RouteProjector.project(d.route, panel.width(), panel.height(), 44f)
        if (pts.size >= 2) {
            val path = Path().apply {
                moveTo(panel.left + pts[0].first, panel.top + pts[0].second)
                for (i in 1 until pts.size) lineTo(panel.left + pts[i].first, panel.top + pts[i].second)
            }
            fun stroke(color: Int, w: Float) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                this.color = color; style = Paint.Style.STROKE; strokeWidth = w; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
            }
            c.drawPath(path, stroke((GREEN and 0x00FFFFFF) or (0x47 shl 24), 18f))
            c.drawPath(path, stroke(GREEN, 7f))
        } else {
            c.drawText("Route hidden for privacy", panel.centerX(), panel.centerY(), paint(MUTED, 28f, align = Paint.Align.CENTER))
        }

        // hero
        val big = paint(GREEN, 150f)
        val count = "%,d".format(d.networks)
        c.drawText(count, left, 880f, big)
        val tx = left + big.measureText(count) + 18f
        c.drawText(if (d.networks == 1) "network" else "networks", tx, 850f, paint(TEXT, 40f))
        c.drawText("found, ${"%,d".format(d.newToYou)} new to me", tx, 890f, paint(MUTED, 28f))
        if (d.streak > 0) {
            c.drawText("${d.streak}", right, 842f, paint(GOLD, 56f, align = Paint.Align.RIGHT))
            c.drawText("DAY STREAK", right, 880f, paint(GOLD, 20f, align = Paint.Align.RIGHT))
        }

        // stat tiles
        val tiles = buildList {
            add(d.distance to d.unitLabel.uppercase()); add(d.duration to "TIME")
            add(d.pace.removeSuffix(" /${d.unitLabel}") to "PACE /${d.unitLabel.uppercase()}")
            if (d.points > 0) add("%,d".format(d.points) to "POINTS")
        }
        val gap = 18f; val tw = (right - left - gap * (tiles.size - 1)) / tiles.size
        tiles.forEachIndexed { i, (v, l) ->
            val x = left + i * (tw + gap)
            c.drawRoundRect(RectF(x, 924f, x + tw, 1052f), 20f, 20f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = SURFACE })
            c.drawText(fit(v, paint(TEXT, 46f, align = Paint.Align.CENTER), tw - 20f), x + tw / 2, 988f, paint(TEXT, 46f, align = Paint.Align.CENTER))
            c.drawText(l, x + tw / 2, 1026f, paint(MUTED, 20f, align = Paint.Align.CENTER))
        }

        // band chips
        val chips = listOf(Triple("2.4 GHz", d.wifi24, 0xFF4DA3FF.toInt()), Triple("5 GHz", d.wifi5, 0xFF2EE6C9.toInt()),
            Triple("6 GHz", d.wifi6, 0xFFB57BFF.toInt()), Triple("BLE", d.ble, 0xFFFF9F43.toInt()))
        val cw = (right - left) / chips.size
        chips.forEachIndexed { i, (n, v, col) ->
            val label = "$n ${"%,d".format(v)}"
            val p = paint(TEXT, 24f)
            val total = 32f + p.measureText(label)
            val x = left + i * cw + (cw - total) / 2
            c.drawCircle(x + 8f, 1100f, 8f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = col })
            c.drawText(label, x + 32f, 1109f, p)
        }

        // footer
        c.drawText("WarWalker", left, 1294f, paint(GREEN, 38f))
        c.drawText("Listens only. Never connects.", right, 1292f, paint(MUTED, 26f, align = Paint.Align.RIGHT))
        return bmp
    }

    internal fun fit(text: String, p: Paint, maxWidth: Float): String {
        if (p.measureText(text) <= maxWidth) return text
        var s = text
        while (s.length > 1 && p.measureText("$s…") > maxWidth) s = s.dropLast(1)
        return "$s…"
    }

    /** Writes the card to the app's cache and opens the system share sheet. */
    fun share(context: Context, data: ShareCardData) = shareBitmap(context, render(data), "Share run card")

    fun shareBitmap(context: Context, bmp: Bitmap, chooserTitle: String) {
        val dir = File(context.cacheDir, "share").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, "warwalker-card.png")
        file.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.share", file)
        val send = Intent(Intent.ACTION_SEND).setType("image/png")
            .putExtra(Intent.EXTRA_STREAM, uri)
            // The chooser and the receiving app only get read access through the intent's ClipData
            // (the provider is not exported); without it they hit "Permission Denial" on the image.
            .apply { clipData = ClipData.newRawUri("WarWalker card", uri) }
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, chooserTitle).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

/** Pace as "m:ss", or "--:--" until 50 m are covered (same rule as iOS). */
fun paceText(distanceM: Double?, movingSeconds: Double?, miles: Boolean): String {
    if (distanceM == null || movingSeconds == null || distanceM < 50 || movingSeconds <= 0) return "--:--"
    val perUnit = Math.round(movingSeconds / distanceM * (if (miles) 1609.344 else 1000.0))
    return "%d:%02d".format(perUnit / 60, perUnit % 60)
}

fun WalkSessionEntity.toShareCard(
    all: List<WalkSessionEntity>, track: List<LatLon>, miles: Boolean, hideEnds: Boolean, whenText: String, fallbackTitle: String,
): ShareCardData {
    val secs = ((endTime - startTime) / 1000).coerceAtLeast(0)
    val dur = if (secs >= 3600) "%d:%02d:%02d".format(secs / 3600, secs % 3600 / 60, secs % 60) else "%d:%02d".format(secs / 60, secs % 60)
    val unit = if (miles) "mi" else "km"
    return ShareCardData(
        title = title?.takeIf { it.isNotBlank() } ?: fallbackTitle,
        date = whenText,
        distance = distanceM?.let { "%.2f".format(it / (if (miles) 1609.344 else 1000.0)) } ?: "--",
        unitLabel = unit,
        duration = dur,
        pace = paceText(distanceM, movingSeconds ?: secs.toDouble(), miles),
        networks = apDiscovered, newToYou = newToMe ?: 0,
        points = pointsEarned,
        streak = if (isSimulated) 0 else StreakCalculator.currentStreak(all),
        wifi24 = wifi24Count ?: 0, wifi5 = wifi5Count ?: 0, wifi6 = wifi6Count ?: 0, ble = bleCount ?: 0,
        demo = isSimulated,
        route = RouteTrim.trim(track, if (hideEnds) RouteTrim.TRIM_METERS else 0.0),
    )
}
