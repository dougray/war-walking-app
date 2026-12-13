package com.warwalking.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.MonitorHeart
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.health.connect.client.PermissionController
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.compose.viewModel
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.StreakCalculator
import com.warwalking.app.health.HealthConnectManager
import com.warwalking.app.service.WalkPhase
import com.warwalking.app.service.WalkSessionState
import com.warwalking.app.service.WarWalkingService
import com.warwalking.app.share.RecapReminder
import com.warwalking.app.ui.CredentialViewModel
import com.warwalking.app.ui.HistoryScreen
import com.warwalking.app.ui.HistoryViewModel
import com.warwalking.app.ui.MainDashboardView
import com.warwalking.app.ui.ProfileScreen
import com.warwalking.app.ui.ProfileViewModel
import com.warwalking.app.ui.SettingsScreen
import com.warwalking.app.ui.theme.NightRadar
import com.warwalking.app.ui.theme.NightRadarBackground
import com.warwalking.app.ui.theme.WarWalkingTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            WarWalkingTheme {
                NightRadarBackground {
                    WarWalkingApp()
                }
            }
        }
    }

    // Lets the service decide whether a finished walk's outcome can be shown
    // in-app or needs a notification instead.
    override fun onStart() {
        super.onStart()
        WalkSessionState.visibleScreens++
        // A new week, or one with walks saved since: put the recap reminder right.
        lifecycleScope.launch { RecapReminder.refresh(this@MainActivity) }
    }

    override fun onStop() {
        super.onStop()
        WalkSessionState.visibleScreens--
    }
}

private const val WALK_PREFS = "walk_prefs"
private const val KEY_STEPS_ASKED = "steps_permission_asked"

private data class Destination(val label: String, val icon: ImageVector)

private val destinations = listOf(
    Destination("Walk", Icons.Default.Home),
    Destination("Routes", Icons.Default.Map),
    Destination("Training", Icons.Default.MonitorHeart),
    Destination("Profile", Icons.Default.Person),
    Destination("History", Icons.Default.History),
    Destination("Settings", Icons.Default.Settings),
)

@Composable
private fun WarWalkingApp() {
    val context = LocalContext.current
    val appContext = context.applicationContext
    val coroutineScope = rememberCoroutineScope()
    val healthConnectManager = remember { HealthConnectManager(appContext) }
    val walkPrefs = remember { appContext.getSharedPreferences(WALK_PREFS, Context.MODE_PRIVATE) }

    // Real ViewModels: they survive rotation (an in-flight verify or upload
    // isn't lost) and are cleared with the Activity, so viewModelScope can't leak.
    val credentialViewModel: CredentialViewModel = viewModel { CredentialViewModel(appContext) }
    val historyViewModel: HistoryViewModel = viewModel { HistoryViewModel(appContext) }
    val profileViewModel: ProfileViewModel = viewModel { ProfileViewModel(appContext) }
    val routesViewModel: com.warwalking.app.ui.RoutesViewModel = viewModel { com.warwalking.app.ui.RoutesViewModel(appContext) }
    val trainingViewModel: com.warwalking.app.ui.TrainingViewModel = viewModel { com.warwalking.app.ui.TrainingViewModel(appContext) }
    var heartRateAllowed by remember { mutableStateOf<Boolean?>(null) }

    var selectedTab by rememberSaveable { mutableStateOf(0) }
    var showStepsRationale by rememberSaveable { mutableStateOf(false) }
    var showPreciseNeeded by rememberSaveable { mutableStateOf(false) }
    var healthConnectReady by remember { mutableStateOf<Boolean?>(null) }

    // The service owns walk state; this screen only reflects it, so rotation or
    // Activity recreation can never make a running walk look stopped.
    val walkStatus by WalkSessionState.status.collectAsState()
    val walkResult by WalkSessionState.result.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }

    fun showMessage(message: String) {
        coroutineScope.launch { snackbarHostState.showSnackbar(message, duration = SnackbarDuration.Long) }
    }

    LaunchedEffect(walkResult) {
        val result = walkResult ?: return@LaunchedEffect
        WalkSessionState.consumeResult(result.id)
        // Shown from the screen's own scope: consuming the result re-keys this
        // effect, which would otherwise cancel the snackbar straight away.
        coroutineScope.launch {
            snackbarHostState.showSnackbar(result.message, withDismissAction = true, duration = SnackbarDuration.Long)
        }
    }

    // Recomputed from the full local session history on every change - see
    // StreakCalculator for why that's a correctness improvement over the
    // incremental version this replaced.
    val allSessions by remember { AppDatabase.get(appContext).walkSessionDao().observeAll() }
        .collectAsState(initial = emptyList())
    val currentStreak = remember(allSessions) { StreakCalculator.currentStreak(allSessions) }

    suspend fun refreshHealthConnect() {
        healthConnectReady = healthConnectManager.isAvailable && healthConnectManager.hasPermissions()
        heartRateAllowed = if (healthConnectManager.isAvailable) healthConnectManager.hasHeartRatePermission() else null
    }
    LaunchedEffect(Unit) {
        refreshHealthConnect()
        // Reconnect a paired Pi scanner so its status shows before a walk starts.
        if (com.warwalking.app.scanner.ScannerLink.hasConnectPermission()) com.warwalking.app.scanner.ScannerLink.connect()
        // "New to WiGLE" counts for recent uploads, once WiGLE has processed them.
        runCatching { com.warwalking.app.network.WigleFollowUp.run(appContext) }
        // A walk Android stopped mid-way (process killed) resumes now that the app is open.
        if (WalkSessionState.status.value.phase == WalkPhase.IDLE &&
            com.warwalking.app.service.ActiveWalkStore.load(appContext) != null &&
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        ) {
            runCatching {
                ContextCompat.startForegroundService(
                    appContext, Intent(appContext, WarWalkingService::class.java).setAction(WarWalkingService.ACTION_RESUME)
                )
            }
        }
        // Walks only waiting (Wi-Fi-only uploads, or saved before the key was added) go up now if allowed.
        historyViewModel.autoUploadWaiting()
    }

    // End-of-walk summary: opened by the service as soon as the walk is saved;
    // its WiGLE section follows the upload live.
    val summaryId by WalkSessionState.summary.collectAsState()
    var openSummary by rememberSaveable { mutableStateOf<Long?>(null) }
    LaunchedEffect(summaryId) {
        summaryId?.let { openSummary = it; WalkSessionState.consumeSummary() }
    }
    openSummary?.let { id ->
        com.warwalking.app.ui.WalkDetailDialog(
            id, historyViewModel, isSummary = true,
            onDismiss = { openSummary = null },
            onAddKey = { openSummary = null; selectedTab = 5 },
        )
    }
    val showIntro by com.warwalking.app.ui.IntroPref.visible(appContext).collectAsState()
    if (showIntro) com.warwalking.app.ui.OnboardingDialog(onDone = { com.warwalking.app.ui.IntroPref.markSeen(appContext) })
    val routesState by routesViewModel.state.collectAsState()

    val healthPermissionLauncher = rememberLauncherForActivityResult(
        PermissionController.createRequestPermissionResultContract()
    ) { coroutineScope.launch { refreshHealthConnect() } }

    fun granted(permission: String) =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    // Walks need *precise* location: Wi-Fi scan results and phone geotags are
    // withheld with "Approximate" only, so such a walk would log nothing.
    fun hasLocationPermission() = granted(Manifest.permission.ACCESS_FINE_LOCATION)
    fun hasApproximateOnly() = !hasLocationPermission() && granted(Manifest.permission.ACCESS_COARSE_LOCATION)

    fun hasStepPermission() =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || granted(Manifest.permission.ACTIVITY_RECOGNITION)

    fun startService() {
        val intent = Intent(context, WarWalkingService::class.java).setAction(WarWalkingService.ACTION_START)
        ContextCompat.startForegroundService(context, intent)
        // Health Connect is best-effort and never gates the walk; asked after
        // the runtime prompts so two permission sheets don't collide.
        coroutineScope.launch {
            if (healthConnectManager.isAvailable && !healthConnectManager.hasPermissions()) {
                healthPermissionLauncher.launch(healthConnectManager.requestedPermissions)
            }
        }
    }

    val runtimePermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        // startForeground(type=location) throws SecurityException if fired before this
        // grant lands, so the service is only ever started from here or from the
        // already-granted fast path below - never optimistically alongside the request.
        val locationGranted = results[Manifest.permission.ACCESS_FINE_LOCATION] == true || hasLocationPermission()
        val stepsDenied = results[Manifest.permission.ACTIVITY_RECOGNITION] == false
        when {
            !locationGranted && hasApproximateOnly() -> showPreciseNeeded = true
            !locationGranted -> showMessage("Location permission is required to start a walk.")
            else -> {
                startService()
                if (stepsDenied) {
                    showMessage("Walking without step counting. You can turn it on from the Live Steps card.")
                }
            }
        }
    }

    // Used from the "Steps off" card, during or between walks.
    val stepPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        if (isGranted && WalkSessionState.status.value.phase == WalkPhase.WALKING) {
            // ACTION_START on a running walk only re-checks the step counter.
            startService()
        } else if (!isGranted) {
            showMessage("Step counting stays off. Walks still scan and save normally.")
        }
    }

    fun requestWalkPermissions(includeSteps: Boolean) {
        val permissions = mutableListOf<String>()
        if (!hasLocationPermission()) {
            permissions += Manifest.permission.ACCESS_FINE_LOCATION
            permissions += Manifest.permission.ACCESS_COARSE_LOCATION
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (!granted(Manifest.permission.BLUETOOTH_SCAN)) permissions += Manifest.permission.BLUETOOTH_SCAN
            if (!granted(Manifest.permission.BLUETOOTH_CONNECT)) permissions += Manifest.permission.BLUETOOTH_CONNECT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !granted(Manifest.permission.POST_NOTIFICATIONS)) {
            permissions += Manifest.permission.POST_NOTIFICATIONS
        }
        if (includeSteps && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && !hasStepPermission()) {
            permissions += Manifest.permission.ACTIVITY_RECOGNITION
        }

        if (!hasLocationPermission() && hasApproximateOnly() && !permissions.contains(Manifest.permission.ACCESS_FINE_LOCATION)) {
            showPreciseNeeded = true
        } else if (permissions.isEmpty()) {
            startService()
        } else if (hasLocationPermission() && !includeSteps) {
            // Only optional extras are missing and they've been asked before:
            // don't hold the walk up behind a prompt.
            startService()
        } else {
            runtimePermissionLauncher.launch(permissions.toTypedArray())
        }
    }

    fun startWalk() {
        // START can never wipe a walk: it is only acted on when nothing is running.
        if (walkStatus.phase != WalkPhase.IDLE) return
        val askSteps = !hasStepPermission() && !walkPrefs.getBoolean(KEY_STEPS_ASKED, false)
        if (askSteps) {
            showStepsRationale = true
        } else {
            requestWalkPermissions(includeSteps = false)
        }
    }

    fun stopWalk() {
        // A plain start: the app is in the foreground, and ACTION_STOP never
        // needs the startForegroundService contract.
        context.startService(Intent(context, WarWalkingService::class.java).setAction(WarWalkingService.ACTION_STOP))
    }

    fun enableSteps() {
        val activity = context.findActivity()
        val asked = walkPrefs.getBoolean(KEY_STEPS_ASKED, false)
        val canPrompt = activity != null && (!asked ||
            ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.ACTIVITY_RECOGNITION))
        walkPrefs.edit().putBoolean(KEY_STEPS_ASKED, true).apply()
        if (canPrompt && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            stepPermissionLauncher.launch(Manifest.permission.ACTIVITY_RECOGNITION)
        } else {
            // Denied twice: Android won't show the prompt again, only Settings can.
            context.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
            )
        }
    }

    if (showPreciseNeeded) {
        AlertDialog(
            onDismissRequest = { showPreciseNeeded = false },
            title = { Text("Precise location needed") },
            text = {
                Text(
                    "WarWalker has \"Approximate\" location only. With it, Android hides Wi-Fi scan results " +
                        "and the phone can't place what it finds, so a walk would log nothing. " +
                        "Turn on \"Use precise location\" to walk."
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showPreciseNeeded = false
                    val activity = context.findActivity()
                    if (activity != null && ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.ACCESS_FINE_LOCATION)) {
                        // Android 12+ shows the "upgrade to precise" prompt.
                        runtimePermissionLauncher.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                    } else {
                        context.startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                        )
                    }
                }) { Text("Allow precise") }
            },
            dismissButton = { TextButton(onClick = { showPreciseNeeded = false }) { Text("Not now") } },
        )
    }

    if (showStepsRationale) {
        AlertDialog(
            onDismissRequest = {
                showStepsRationale = false
                walkPrefs.edit().putBoolean(KEY_STEPS_ASKED, true).apply()
                requestWalkPermissions(includeSteps = false)
            },
            title = { Text("Count your steps?") },
            text = {
                Text(
                    "WarWalker can use your phone's step counter to show live steps during a walk. " +
                        "Android lists this as \"Physical activity\". Step data stays on your phone. " +
                        "Without it, walks still scan and save; the step count just stays off."
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showStepsRationale = false
                    walkPrefs.edit().putBoolean(KEY_STEPS_ASKED, true).apply()
                    requestWalkPermissions(includeSteps = true)
                }) { Text("Continue") }
            },
            dismissButton = {
                TextButton(onClick = {
                    showStepsRationale = false
                    walkPrefs.edit().putBoolean(KEY_STEPS_ASKED, true).apply()
                    requestWalkPermissions(includeSteps = false)
                }) { Text("Not now") }
            }
        )
    }

    // NavigationRail on medium+ widths (tablets, foldables, landscape phones
    // wider than 600dp); the bottom bar everywhere else.
    val useRail = LocalConfiguration.current.screenWidthDp >= 600
    // Six tabs don't fit their labels on phone-width screens (a 411dp test phone
    // ellipsizes them to "Train..."), so there only the selected tab shows its label.
    val compactBar = LocalConfiguration.current.screenWidthDp < 480

    Scaffold(
        // The gradient behind every tab comes from NightRadarBackground.
        containerColor = Color.Transparent,
        snackbarHost = { SnackbarHost(snackbarHostState) },
        bottomBar = {
            if (!useRail) {
                NavigationBar(containerColor = NightRadar.BackgroundBottom, tonalElevation = 0.dp) {
                    destinations.forEachIndexed { index, destination ->
                        NavigationBarItem(
                            selected = selectedTab == index, onClick = { selectedTab = index },
                            // A visible label already names it; a description too would
                            // make TalkBack read it twice ("Walk, Walk"). Hidden labels
                            // (compact bar, unselected) need the description instead.
                            icon = {
                                Icon(
                                    destination.icon,
                                    contentDescription = if (compactBar && selectedTab != index) destination.label else null,
                                )
                            },
                            label = { NavLabel(destination.label) },
                            alwaysShowLabel = !compactBar,
                            colors = NavigationBarItemDefaults.colors(
                                selectedIconColor = NightRadar.Green,
                                selectedTextColor = NightRadar.Green,
                                indicatorColor = NightRadar.Green.copy(alpha = 0.16f),
                                unselectedIconColor = NightRadar.TextSecondary,
                                unselectedTextColor = NightRadar.TextSecondary,
                            ),
                        )
                    }
                }
            }
        }
    ) { padding ->
        Row(
            modifier = Modifier
                .padding(padding)
                // Lets screens add imePadding() without double-counting the
                // bars Scaffold already padded for.
                .consumeWindowInsets(padding)
                .fillMaxSize()
        ) {
            if (useRail) {
                NavigationRail(modifier = Modifier.fillMaxHeight(), containerColor = NightRadar.BackgroundBottom) {
                    destinations.forEachIndexed { index, destination ->
                        NavigationRailItem(
                            selected = selectedTab == index, onClick = { selectedTab = index },
                            icon = { Icon(destination.icon, contentDescription = null) },
                            label = { NavLabel(destination.label) },
                            colors = NavigationRailItemDefaults.colors(
                                selectedIconColor = NightRadar.Green,
                                selectedTextColor = NightRadar.Green,
                                indicatorColor = NightRadar.Green.copy(alpha = 0.16f),
                                unselectedIconColor = NightRadar.TextSecondary,
                                unselectedTextColor = NightRadar.TextSecondary,
                            ),
                        )
                    }
                }
            }
            Box(modifier = Modifier.weight(1f).fillMaxHeight()) {
                when (selectedTab) {
                    0 -> MainDashboardView(
                        currentStreak = currentStreak,
                        walkStatus = walkStatus,
                        healthConnectReady = healthConnectReady,
                        onStartWalk = ::startWalk,
                        onStopWalk = ::stopWalk,
                        onEnableSteps = ::enableSteps,
                        plannedRoute = routesState.route,
                    )
                    1 -> com.warwalking.app.ui.RoutesScreen(routesViewModel)
                    2 -> com.warwalking.app.ui.TrainingScreen(
                        viewModel = trainingViewModel,
                        heartRateAllowed = heartRateAllowed,
                        onAllowHeartRate = { healthPermissionLauncher.launch(healthConnectManager.requestedPermissions) },
                    )
                    3 -> ProfileScreen(profileViewModel, onAddKey = { selectedTab = 5 })
                    4 -> HistoryScreen(historyViewModel, onAddKey = { selectedTab = 5 })
                    5 -> SettingsScreen(
                        viewModel = credentialViewModel,
                        isWalking = walkStatus.phase == WalkPhase.WALKING,
                    )
                }
            }
        }
    }
}

private fun Context.findActivity(): Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        current = current.baseContext
    }
    return null
}

// Six tabs across a phone is tight: a dedicated smaller, single-line style
// keeps "Training"/"Settings" from wrapping to a second line.
@Composable
private fun NavLabel(text: String) {
    Text(text, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
}
