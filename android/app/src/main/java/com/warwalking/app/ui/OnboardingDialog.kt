package com.warwalking.app.ui

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Radar
import androidx.compose.material.icons.filled.Sensors
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.NightRadar
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Whether the first-launch intro should show. Reopened from Settings > Show intro again. */
object IntroPref {
    private const val FILE = "intro_prefs"
    private const val KEY = "seen_v1"
    @Volatile private var flow: MutableStateFlow<Boolean>? = null

    /** True while the intro should be on screen. Starts true on a fresh install. */
    fun visible(context: Context): StateFlow<Boolean> = state(context).asStateFlow()

    private fun state(context: Context): MutableStateFlow<Boolean> = flow ?: synchronized(this) {
        flow ?: MutableStateFlow(!context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE).getBoolean(KEY, false))
            .also { flow = it }
    }

    fun markSeen(context: Context) {
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().putBoolean(KEY, true).apply()
        state(context).value = false
    }

    fun show(context: Context) { state(context).value = true }
}

data class IntroPage(val icon: ImageVector, val color: Color, val title: String, val body: String)

val introPages = listOf(
    IntroPage(Icons.Default.Radar, NightRadar.Green, "Listens only. Never connects.",
        "WarWalker maps the Wi-Fi and Bluetooth around you as you walk or run. It only listens. It never joins a network, never tries a password and never touches anyone's device."),
    IntroPage(Icons.Default.Lock, NightRadar.Cyan, "Your data stays on your phone.",
        "No account, no sign-up, no tracking. Walks, maps and points are stored on this phone. Uploading to WiGLE is optional and uses your own key."),
    IntroPage(Icons.Default.Sensors, NightRadar.Gold, "Walk with just your phone.",
        "Your phone scans on its own. For more range and every band, pair a small WarWalker Raspberry Pi scanner later in Settings. Finish a walk and you get a card to share."),
)

/** Three skippable pages. */
@Composable
fun OnboardingDialog(onDone: () -> Unit) {
    var page by remember { mutableIntStateOf(0) }
    Dialog(onDismissRequest = onDone, properties = DialogProperties(usePlatformDefaultWidth = false, dismissOnBackPress = true)) {
        val navBottom = rememberNavBarBottom()
        Column(Modifier.fillMaxSize().background(NightRadar.backgroundBrush).statusBarsPadding()
            .padding(start = 24.dp, end = 24.dp, top = 24.dp, bottom = 24.dp + navBottom + 40.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = onDone) { Text("Skip", color = NightRadar.TextSecondary) }
            }
            val p = introPages[page]
            Column(Modifier.weight(1f).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                Spacer(Modifier.height(32.dp))
                Icon(p.icon, contentDescription = null, tint = p.color, modifier = Modifier.size(84.dp))
                Spacer(Modifier.height(24.dp))
                Text(p.title, style = MaterialTheme.typography.headlineSmall, color = NightRadar.TextPrimary, textAlign = TextAlign.Center)
                Spacer(Modifier.height(16.dp))
                Text(p.body, style = MaterialTheme.typography.bodyLarge, color = NightRadar.TextSecondary, textAlign = TextAlign.Center)
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 16.dp), horizontalArrangement = Arrangement.Center) {
                introPages.indices.forEach { i ->
                    Spacer(Modifier.size(10.dp).clip(CircleShape).background(if (i == page) NightRadar.Green else NightRadar.Border))
                    Spacer(Modifier.size(8.dp))
                }
            }
            val last = page == introPages.lastIndex
            GradientButton(if (last) "Get started" else "Next", onClick = { if (last) onDone() else page++ }, modifier = Modifier.fillMaxWidth())
        }
    }
}
