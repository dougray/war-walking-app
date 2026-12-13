package com.warwalking.app.share

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.warwalking.app.MainActivity
import com.warwalking.app.R
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.map.MapPrefs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId
import java.util.Locale

/**
 * A local notification with the week's totals, at 6 pm on the week's last day.
 * Worked out and (re)scheduled whenever the totals can change; nothing runs in the
 * background and nothing leaves the phone.
 */
object RecapReminder {
    data class Plan(val at: Instant, val text: String)

    private const val CHANNEL = "weekly_recap"
    private const val EXTRA_TEXT = "text"
    private const val ID = 4201

    /** Null when there is nothing to say: no walks, or this week's time has passed. */
    fun plan(
        week: WeekStats,
        goal: Int,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.getDefault(),
    ): Plan? {
        if (week.walks == 0) return null
        val lastDay = WeekStats.weekStart(now.atZone(zone).toLocalDate(), locale).plusDays(6)
        val at = lastDay.atTime(LocalTime.of(18, 0)).atZone(zone).toInstant()
        if (!at.isAfter(now)) return null
        fun n(value: Int) = String.format(locale, "%,d", value)
        val networks = if (week.networks == 1) "network" else "networks"
        val walks = "${n(week.walks)} ${if (week.walks == 1) "walk" else "walks"}"
        val text = when {
            goal <= 0 -> "${n(week.networks)} $networks from $walks (${n(week.newToYou)} new to you)."
            week.networks >= goal -> "Goal reached: ${n(week.networks)} $networks from $walks."
            else -> "${n(week.networks)} of ${n(goal)} networks from $walks."
        }
        return Plan(at, text)
    }

    /** Brings the scheduled reminder in line with the switch, the goal and the saved walks. */
    suspend fun refresh(context: Context) {
        val app = context.applicationContext
        val settings = MapPrefs.settings(app).value
        val plan = if (!settings.recapReminder) null else withContext(Dispatchers.IO) {
            plan(WeekStats.compute(AppDatabase.get(app).walkSessionDao().getAll()), settings.weeklyGoal)
        }
        val alarms = app.getSystemService(AlarmManager::class.java) ?: return
        val intent = Intent(app, RecapReceiver::class.java).putExtra(EXTRA_TEXT, plan?.text)
        val pending = PendingIntent.getBroadcast(app, ID, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        if (plan == null) alarms.cancel(pending)
        else alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, plan.at.toEpochMilli(), pending)
    }

    internal fun show(context: Context, intent: Intent) {
        val text = intent.getStringExtra(EXTRA_TEXT) ?: return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Weekly recap", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(
            context, ID, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        manager.notify(
            ID,
            NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_walk)
                .setContentTitle("Your week on WarWalker")
                .setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }
}

class RecapReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = RecapReminder.show(context, intent)
}
