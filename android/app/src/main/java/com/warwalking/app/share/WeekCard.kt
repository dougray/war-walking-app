package com.warwalking.app.share

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.isSimulated
import com.warwalking.app.data.pointsEarned
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.WeekFields
import java.util.Locale

/** This week's totals for the weekly goal and the recap card. Simulated walks never count. */
data class WeekStats(
    val walks: Int = 0,
    val networks: Int = 0,
    val newToYou: Int = 0,
    val distanceM: Double = 0.0,
    val movingSeconds: Long = 0,
    val points: Long = 0,
) {
    /** 0..1, or null when no goal is set. */
    fun progress(goal: Int): Double? = if (goal > 0) minOf(1.0, networks.toDouble() / goal) else null

    companion object {
        val GOAL_CHOICES = listOf(0, 100, 250, 500, 1000, 2500)

        /** First day of the week containing [today], for the locale. */
        fun weekStart(today: LocalDate, locale: Locale = Locale.getDefault()): LocalDate {
            val first = WeekFields.of(locale).firstDayOfWeek
            var d = today
            while (d.dayOfWeek != first) d = d.minusDays(1)
            return d
        }

        fun compute(
            sessions: List<WalkSessionEntity>,
            today: LocalDate = LocalDate.now(),
            zone: ZoneId = ZoneId.systemDefault(),
            locale: Locale = Locale.getDefault(),
        ): WeekStats {
            val start = weekStart(today, locale)
            val end = start.plusDays(7)
            var w = WeekStats()
            for (s in sessions) {
                if (s.isSimulated) continue
                val day = Instant.ofEpochMilli(s.endTime).atZone(zone).toLocalDate()
                if (day.isBefore(start) || !day.isBefore(end)) continue
                w = w.copy(
                    walks = w.walks + 1, networks = w.networks + s.apDiscovered, newToYou = w.newToYou + (s.newToMe ?: 0),
                    distanceM = w.distanceM + (s.distanceM ?: 0.0),
                    movingSeconds = w.movingSeconds + ((s.movingSeconds ?: ((s.endTime - s.startTime) / 1000.0)).toLong()),
                    points = w.points + s.pointsEarned,
                )
            }
            return w
        }
    }
}

object WeekCardRenderer {
    fun render(w: WeekStats, goal: Int, streak: Int, miles: Boolean, weekLabel: String): Bitmap {
        val R = ShareCardRenderer
        val W = R.WIDTH; val H = R.HEIGHT
        val bmp = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawRect(0f, 0f, W.toFloat(), H.toFloat(), Paint().apply {
            shader = LinearGradient(0f, 0f, 0f, H.toFloat(), R.BG_TOP, R.BG_BOTTOM, Shader.TileMode.CLAMP)
        })
        val left = 64f; val right = W - 64f
        c.drawText("My week", left, 150f, R.paint(R.TEXT, 60f))
        c.drawText(weekLabel, left, 200f, R.paint(R.MUTED, 30f))
        var big = R.paint(R.GREEN, 260f)
        val count = "%,d".format(w.networks)
        while (big.measureText(count) > right - left && big.textSize > 80f) big = R.paint(R.GREEN, big.textSize - 10f)
        c.drawText(count, left, 470f, big)
        c.drawText(if (w.networks == 1) "network found" else "networks found", left, 540f, R.paint(R.TEXT, 46f))
        c.drawText("${"%,d".format(w.newToYou)} new to me", left, 590f, R.paint(R.MUTED, 32f))

        val p = w.progress(goal)
        if (p != null) {
            c.drawText("Weekly goal", left, 700f, R.paint(R.GOLD, 26f))
            c.drawText("${"%,d".format(w.networks)} / ${"%,d".format(goal)}", right, 700f, R.paint(R.TEXT, 26f, align = Paint.Align.RIGHT))
            val track = RectF(left, 722f, right, 750f)
            c.drawRoundRect(track, 14f, 14f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = R.SURFACE })
            val fill = RectF(left, 722f, left + maxOf(28f, (right - left) * p.toFloat()), 750f)
            c.drawRoundRect(fill, 14f, 14f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = LinearGradient(left, 0f, right, 0f, 0xFF36D6FF.toInt(), R.GREEN, Shader.TileMode.CLAMP)
            })
        }

        val unitLabel = if (miles) "MI" else "KM"
        val tiles = buildList {
            add("${w.walks}" to if (w.walks == 1) "WALK" else "WALKS")
            add("%.2f".format(w.distanceM / (if (miles) 1609.344 else 1000.0)) to unitLabel)
            val s = w.movingSeconds
            add((if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s % 3600 / 60, s % 60) else "%d:%02d".format(s / 60, s % 60)) to "TIME")
            if (streak > 0) add("$streak" to "DAY STREAK")
        }
        val gap = 18f; val tw = (right - left - gap * (tiles.size - 1)) / tiles.size
        tiles.forEachIndexed { i, (v, l) ->
            val x = left + i * (tw + gap)
            c.drawRoundRect(RectF(x, 810f, x + tw, 938f), 20f, 20f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = R.SURFACE })
            val vp = R.paint(R.TEXT, 44f, align = Paint.Align.CENTER)
            c.drawText(R.fit(v, vp, tw - 20f), x + tw / 2, 874f, vp)
            c.drawText(l, x + tw / 2, 912f, R.paint(R.MUTED, 20f, align = Paint.Align.CENTER))
        }
        c.drawText("WarWalker", left, 1294f, R.paint(R.GREEN, 38f))
        c.drawText("Listens only. Never connects.", right, 1292f, R.paint(R.MUTED, 26f, align = Paint.Align.RIGHT))
        return bmp
    }
}
