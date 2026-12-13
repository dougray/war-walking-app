package com.warwalking.app.ui

import androidx.compose.foundation.Canvas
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
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.warwalking.app.data.StreakCalculator
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.formatCount
import com.warwalking.app.data.pluralize
import com.warwalking.app.data.pointsEarned
import com.warwalking.app.data.realWalks
import com.warwalking.app.network.WigleUserStandings
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.RadarCard
import com.warwalking.app.ui.theme.RadarText
import com.warwalking.app.ui.theme.SectionLabel
import com.warwalking.app.ui.theme.StatTile
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

@Composable
fun ProfileScreen(viewModel: ProfileViewModel, onAddKey: () -> Unit = {}) {
    val state by viewModel.uiState.collectAsState()
    val localHistory by viewModel.localHistory.collectAsState()

    LaunchedEffect(Unit) { viewModel.refresh() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp)
    ) {
        StreakHero(localHistory)
        Spacer(Modifier.height(12.dp))
        WeeklyGoalCard(localHistory)
        Spacer(Modifier.height(12.dp))
        when (val current = state) {
            is ProfileUiState.NotSignedIn -> RadarCard(Modifier.fillMaxWidth(), borderColor = NightRadar.Cyan.copy(alpha = 0.4f)) {
                SectionLabel("WiGLE account", color = NightRadar.Cyan)
                Spacer(Modifier.height(6.dp))
                Text("Connect your own WiGLE account to upload walks and see your rank, totals and this month's progress here. " +
                    "WarWalker talks to WiGLE directly with your key; nothing goes anywhere else.",
                    style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary)
                Spacer(Modifier.height(10.dp))
                com.warwalking.app.ui.theme.GradientButton("Add your WiGLE key", onClick = onAddKey, modifier = Modifier.fillMaxWidth())
            }
            is ProfileUiState.Loading -> Box(
                Modifier.fillMaxWidth().padding(24.dp),
                contentAlignment = Alignment.Center
            ) { CircularProgressIndicator() }
            is ProfileUiState.Error -> RadarCard(Modifier.fillMaxWidth(), borderColor = NightRadar.Danger.copy(alpha = 0.5f)) {
                Text(current.message, color = MaterialTheme.colorScheme.error)
                androidx.compose.material3.TextButton(onClick = { viewModel.refresh() }) { Text("Try again", color = NightRadar.Cyan) }
            }
            is ProfileUiState.Success -> WigleAccountCard(current.stats)
        }

        Spacer(Modifier.height(12.dp))
        LocalHistoryCard(localHistory)
    }
}

/** Gradient hero: streak flame, total walks and networks on this phone. */
@Composable
private fun StreakHero(sessions: List<WalkSessionEntity>) {
    // Simulated (test) walks never count.
    val real = remember(sessions) { sessions.realWalks() }
    val streak = remember(real) { StreakCalculator.currentStreak(real) }
    val networks = remember(real) { real.sumOf { it.apDiscovered.toLong() } }
    RadarCard(
        modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        borderColor = NightRadar.Green.copy(alpha = 0.35f),
        background = Brush.linearGradient(
            listOf(NightRadar.Green.copy(alpha = 0.22f), NightRadar.Cyan.copy(alpha = 0.10f), Color.Transparent)
        ),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(contentAlignment = Alignment.Center) {
                Canvas(Modifier.width(64.dp).height(64.dp)) {
                    drawCircle(Brush.radialGradient(listOf(NightRadar.DangerEnd.copy(alpha = 0.45f), Color.Transparent)))
                }
                Text("🔥", fontSize = 36.sp, modifier = Modifier.clearAndSetSemantics {})
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                SectionLabel("Current streak", color = NightRadar.Gold)
                Text(
                    "${pluralize(streak, "Day")} Active",
                    style = RadarText.bigNumber.copy(fontSize = 28.sp, lineHeight = 32.sp),
                    color = NightRadar.TextPrimary,
                )
                Text(
                    "${pluralize(real.size, "walk")} · ${formatCount(networks)} networks logged",
                    style = MaterialTheme.typography.bodySmall,
                    color = NightRadar.TextSecondary,
                )
            }
        }
    }
}

@Composable
private fun InfoCard(message: String, isError: Boolean = false) {
    RadarCard(
        modifier = Modifier.fillMaxWidth(),
        borderColor = if (isError) NightRadar.Danger.copy(alpha = 0.5f) else NightRadar.Border,
    ) {
        Text(
            message,
            color = if (isError) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun LocalHistoryCard(sessions: List<WalkSessionEntity>) {
    RadarCard(modifier = Modifier.fillMaxWidth()) {
        SectionLabel("Last 7 Days (local)", color = NightRadar.Green)
        Spacer(Modifier.height(4.dp))
        Text(
            "Points per day, tracked entirely on this device - WiGLE has no concept of steps or session scoring.",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(Modifier.height(16.dp))

        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        val days = (6 downTo 0).map { today.minusDays(it.toLong()) }
        val pointsByDay = sessions
            .groupBy { Instant.ofEpochMilli(it.endTime).atZone(zone).toLocalDate() }
            .mapValues { (_, daySessions) -> daySessions.sumOf { it.pointsEarned } }
        val bars = days.map { day -> day.format(DateTimeFormatter.ofPattern("EEE")) to (pointsByDay[day] ?: 0L) }

        BarChart(bars)
    }
}

@Composable
private fun BarChart(bars: List<Pair<String, Long>>, modifier: Modifier = Modifier) {
    val maxValue = (bars.maxOfOrNull { it.second } ?: 0L).coerceAtLeast(1L)

    Column(modifier = modifier.fillMaxWidth()) {
        val description = "Points per day, last 7 days: " +
            bars.joinToString(", ") { (label, value) -> "$label ${formatCount(value)}" }
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(120.dp)
                .semantics { contentDescription = description }
        ) {
            val slotWidth = size.width / bars.size
            val barWidth = slotWidth * 0.5f
            val radius = CornerRadius(barWidth / 3, barWidth / 3)
            bars.forEachIndexed { index, (_, value) ->
                val x = index * slotWidth + (slotWidth - barWidth) / 2f
                // Empty days still get a faint track so the week reads as seven slots.
                drawRoundRect(NightRadar.Border, Offset(x, 0f), Size(barWidth, size.height), radius)
                val barHeight = size.height * (value.toFloat() / maxValue.toFloat())
                if (barHeight > 0f) {
                    val today = index == bars.lastIndex
                    drawRoundRect(
                        brush = Brush.verticalGradient(
                            if (today) listOf(NightRadar.Gold, NightRadar.Green) else listOf(NightRadar.Cyan, NightRadar.Green),
                            startY = size.height - barHeight, endY = size.height,
                        ),
                        topLeft = Offset(x, size.height - barHeight),
                        size = Size(barWidth, barHeight),
                        cornerRadius = radius,
                    )
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        // Day labels are already in the chart's description.
        Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, horizontalArrangement = Arrangement.SpaceEvenly) {
            bars.forEachIndexed { i, (label, _) ->
                Text(
                    label,
                    style = MaterialTheme.typography.labelSmall,
                    color = if (i == bars.lastIndex) NightRadar.Gold else MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/** WiGLE account: user, ranks, totals, this month vs last month, link to wigle.net. */
@Composable
private fun WigleAccountCard(response: com.warwalking.app.network.WigleUserStatsResponse) {
    val stats = response.statistics
    if (stats == null) {
        InfoCard("WiGLE didn't return any statistics for this account yet.")
        return
    }
    val context = androidx.compose.ui.platform.LocalContext.current
    val user = response.user ?: stats.userName
    RadarCard(modifier = Modifier.fillMaxWidth(), borderColor = NightRadar.Cyan.copy(alpha = 0.35f)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                SectionLabel("WiGLE account", color = NightRadar.Cyan)
                Text(user ?: "Signed in", style = MaterialTheme.typography.titleMedium, color = NightRadar.TextPrimary)
            }
            androidx.compose.material3.TextButton(onClick = {
                context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse("https://wigle.net/stats#userstats"))
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text("wigle.net ›", color = NightRadar.Cyan) }
        }
        Spacer(Modifier.height(10.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            StatTile("Global Rank", "#${formatCount(stats.rank)}", NightRadar.Green, Modifier.weight(1f))
            StatTile("Month Rank", "#${formatCount(stats.monthRank)}", NightRadar.Cyan, Modifier.weight(1f))
        }
        Spacer(Modifier.height(10.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            StatTile("Wi-Fi (GPS)", formatCount(stats.discoveredWiFiGPS), NightRadar.Band24, Modifier.weight(1f), valueStyle = RadarText.smallNumber)
            StatTile("BT (GPS)", formatCount(stats.discoveredBtGPS), NightRadar.BandBle, Modifier.weight(1f), valueStyle = RadarText.smallNumber)
            StatTile("Cell (GPS)", formatCount(stats.discoveredCellGPS), NightRadar.Band6, Modifier.weight(1f), valueStyle = RadarText.smallNumber)
        }
        Spacer(Modifier.height(12.dp))
        SectionLabel("This month vs last month")
        Spacer(Modifier.height(6.dp))
        val max = maxOf(stats.eventMonthCount, stats.eventPrevMonthCount, 1).toFloat()
        MonthBar("This month", stats.eventMonthCount, stats.eventMonthCount / max, NightRadar.Green)
        Spacer(Modifier.height(4.dp))
        MonthBar("Last month", stats.eventPrevMonthCount, stats.eventPrevMonthCount / max, NightRadar.TextSecondary)
        val delta = stats.eventMonthCount - stats.eventPrevMonthCount
        Text(
            (if (delta >= 0) "▲ " else "▼ ") + formatCount(kotlin.math.abs(delta)) + if (delta >= 0) " ahead of last month" else " behind last month",
            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
            color = if (delta >= 0) NightRadar.Green else NightRadar.Amber, modifier = Modifier.padding(top = 4.dp),
        )
        Text("Totals: ${formatCount(stats.discoveredWiFi)} Wi-Fi · ${formatCount(stats.discoveredBt)} BT · ${formatCount(stats.discoveredCell)} cell",
            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"), color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 2.dp))
    }
}

@Composable
private fun MonthBar(label: String, value: Int, fraction: Float, color: Color) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.semantics(mergeDescendants = true) {}) {
        Text(label, style = MaterialTheme.typography.labelSmall, color = NightRadar.TextSecondary, modifier = Modifier.width(78.dp))
        com.warwalking.app.ui.theme.GaugeBar(fraction, color, Modifier.weight(1f), height = 8.dp)
        Text(formatCount(value), style = RadarText.smallNumber.copy(fontSize = 12.sp, lineHeight = 14.sp), color = NightRadar.TextPrimary,
            modifier = Modifier.width(64.dp).padding(start = 8.dp), textAlign = androidx.compose.ui.text.style.TextAlign.End)
    }
}

/** This week's progress toward a networks goal, a goal picker, and a shareable week recap. */
@Composable
private fun WeeklyGoalCard(sessions: List<WalkSessionEntity>) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val settings by com.warwalking.app.map.MapPrefs.settings(context).collectAsState()
    val miles by com.warwalking.app.scanner.UnitsPref.useMiles(context).collectAsState()
    val week = remember(sessions) { com.warwalking.app.share.WeekStats.compute(sessions) }
    val streak = remember(sessions) { StreakCalculator.currentStreak(sessions) }
    var menu by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    var refused by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    fun setReminder(on: Boolean) = com.warwalking.app.map.MapPrefs.update(context) { it.copy(recapReminder = on) }
    val askToNotify = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestPermission()
    ) { granted -> refused = !granted; setReminder(granted) }
    // Any change to the walks, the goal or the switch moves or rewrites the reminder.
    androidx.compose.runtime.LaunchedEffect(sessions, settings.weeklyGoal, settings.recapReminder) {
        com.warwalking.app.share.RecapReminder.refresh(context)
    }
    RadarCard(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionLabel("This week", color = NightRadar.Gold)
            Spacer(Modifier.weight(1f))
            androidx.compose.foundation.layout.Box {
                androidx.compose.material3.TextButton(onClick = { menu = true }) {
                    Text(if (settings.weeklyGoal == 0) "No goal" else "${formatCount(settings.weeklyGoal)} networks", color = NightRadar.Cyan)
                }
                androidx.compose.material3.DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    com.warwalking.app.share.WeekStats.GOAL_CHOICES.forEach { g ->
                        androidx.compose.material3.DropdownMenuItem(
                            text = { Text(if (g == 0) "No goal" else "${formatCount(g)} networks") },
                            onClick = { com.warwalking.app.map.MapPrefs.update(context) { it.copy(weeklyGoal = g) }; menu = false },
                        )
                    }
                }
            }
        }
        val p = week.progress(settings.weeklyGoal)
        if (p != null) {
            androidx.compose.material3.LinearProgressIndicator(
                progress = { p.toFloat() }, modifier = Modifier.fillMaxWidth().height(8.dp),
                color = NightRadar.Green, trackColor = NightRadar.Border,
            )
            Text("${formatCount(week.networks)} of ${formatCount(settings.weeklyGoal)} networks" + if (p >= 1.0) " · goal reached" else "",
                style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary, modifier = Modifier.padding(top = 6.dp))
        } else {
            Text("${formatCount(week.networks)} networks this week. Pick a goal to track it.",
                style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary)
        }
        Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Weekly recap reminder", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            androidx.compose.material3.Switch(checked = settings.recapReminder, onCheckedChange = { on ->
                refused = false
                val needsAsk = on && android.os.Build.VERSION.SDK_INT >= 33 &&
                    context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED
                if (needsAsk) askToNotify.launch(android.Manifest.permission.POST_NOTIFICATIONS) else setReminder(on)
            })
        }
        if (refused) Text("Notifications are off for WarWalker. Turn them on in system settings.",
            style = MaterialTheme.typography.bodySmall, color = NightRadar.TextSecondary)
        androidx.compose.material3.TextButton(onClick = {
            val start = com.warwalking.app.share.WeekStats.weekStart(java.time.LocalDate.now())
            val f = DateTimeFormatter.ofPattern("MMM d")
            val label = "${start.format(f)} – ${start.plusDays(6).format(f)}"
            com.warwalking.app.share.ShareCardRenderer.shareBitmap(
                context, com.warwalking.app.share.WeekCardRenderer.render(week, settings.weeklyGoal, streak, miles, label), "Share week recap",
            )
        }, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) { Text("Share week recap", color = NightRadar.Cyan) }
    }
}
