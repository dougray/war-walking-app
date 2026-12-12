package com.warwalking.app.service

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import com.warwalking.app.MainActivity
import com.warwalking.app.R
import com.warwalking.app.ScanSettings
import com.warwalking.app.ScanSettingsStore
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.STEP_SOURCE_HEALTH_CONNECT
import com.warwalking.app.data.STEP_SOURCE_NONE
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.encodeRoutePoints
import com.warwalking.app.data.pluralize
import com.warwalking.app.health.HealthConnectManager
import com.warwalking.app.network.UploadOutcome
import com.warwalking.app.network.WalkUploader
import com.warwalking.app.data.SeenNetworkEntity
import com.warwalking.app.scanner.BandCounter
import com.warwalking.app.scanner.FixResolver
import com.warwalking.app.scanner.GeoFix
import com.warwalking.app.scanner.RadioBand
import com.warwalking.app.scanner.RowDeduper
import com.warwalking.app.scanner.ScannerCommand
import com.warwalking.app.scanner.ScannerEvent
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.scanner.TimedFix
import com.warwalking.app.scanner.channelForFrequency
import com.warwalking.app.strava.StravaStore
import com.warwalking.app.strava.StravaUploader
import com.warwalking.app.training.Track
import com.warwalking.app.training.TrackCodec
import com.warwalking.app.training.TrackPoint
import com.warwalking.app.geo.Geo
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import com.warwalking.app.storage.SessionLogManager
import com.warwalking.app.scanner.ScannerPrefs
import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.FixPreference
import com.warwalking.app.map.MapPrefs
import com.warwalking.app.map.Sighting
import com.warwalking.app.map.SightingStore
import com.warwalking.app.map.Targets
import com.warwalking.app.storage.RunLog
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.time.Instant

/**
 * Foreground service that owns the full lifecycle of one walking session:
 * start scanning -> keep the radio + GPS alive while the screen is off ->
 * on stop, pull verified steps from Health Connect, save the session, try
 * the WiGLE upload, then shut itself down.
 *
 * It is also the source of truth for whether a walk is running: it publishes
 * [WalkSessionState], which the dashboard collects, so rotating the phone or
 * Android recreating the Activity can never make a running walk look stopped.
 * ACTION_START while a walk is running is a no-op - it never restarts or wipes
 * the session in progress.
 */
class WarWalkingService : Service(), SensorEventListener {

    companion object {
        const val ACTION_START = "com.warwalking.app.action.START"
        const val ACTION_STOP = "com.warwalking.app.action.STOP"
        /** Picks up a walk interrupted by Android (see [ActiveWalkStore]); sent by the app on launch. */
        const val ACTION_RESUME = "com.warwalking.app.action.RESUME"

        private const val CHANNEL_ID = "war_walking_channel"
        private const val RESULT_CHANNEL_ID = "walk_results"
        private const val NOTIFICATION_ID = 4224
        private const val RESULT_NOTIFICATION_ID = 4225
        /**
         * Android allows 4 Wi-Fi scans per 2 minutes per app (more are refused
         * silently), so asking every 10 s left bursty gaps. 30 s keeps every
         * request inside the budget. With Developer options > "Wi-Fi scan
         * throttling" off (Android 11+ can tell), scans go every 10 s.
         */
        private const val SCAN_INTERVAL_MS = 30_000L
        private const val SCAN_INTERVAL_UNTHROTTLED_MS = 10_000L
        private const val NOTIFICATION_UPDATE_MIN_MS = 5_000L
        private const val WAKELOCK_SAFETY_TIMEOUT_MS = 6 * 60 * 60 * 1000L // 6h safety net
        private const val STATS_INTERVAL_MS = 5_000L
        /** GPS fixes worse than this don't go into the training track. */
        private const val TRACK_MAX_ACCURACY_M = 30f
        /** Run log heartbeat; also renews the wake lock, so walks have no time limit. */
        private const val HEARTBEAT_MS = 60_000L
        private val SESSION_NAME = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH-mm-ss").withZone(ZoneId.systemDefault())
    }

    private lateinit var wifiManager: WifiManager
    private lateinit var locationManager: LocationManager
    private lateinit var sensorManager: SensorManager
    private lateinit var sessionLogManager: SessionLogManager
    private lateinit var healthConnectManager: HealthConnectManager
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var settingsJob: Job? = null

    private var bluetoothLeScanner: android.bluetooth.le.BluetoothLeScanner? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var receiverRegistered = false
    private var stepListenerRegistered = false

    private val handler = Handler(Looper.getMainLooper())
    private var lastLocation: Location? = null
    private var trackWriter: ActiveWalkStore.Appender? = null
    private var seqWriter: ActiveWalkStore.Appender? = null
    /** Phone BLE: the second, filtered scan that keeps running with the screen off. */
    private val blePocketCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) { logBleResult(result) }
    }
    private var stepsAtSessionStart = -1
    private var sessionStartTime: Instant? = null
    // Phone + Pi scanner rows merge here: one dedupe, one count, one CSV.
    private var bandCounter = BandCounter()
    private var deduper = RowDeduper()
    private var trackPoints = mutableListOf<TrackPoint>()
    /** The phone's own track distance; [walkDistance] is what the walk reports. */
    private var distanceM = 0.0
    // The Pi scanner's own GPS track (its `status` fixes), kept per walk: the
    // walk's track and distance when it is simulated or the phone has none.
    private var scannerTrack = mutableListOf<TrackPoint>()
    private var scannerDistanceM = 0.0
    private var scannerTrackWriter: ActiveWalkStore.Appender? = null
    /** A simulated scanner was connected at some point: test data, never uploaded or counted. */
    private var simulated = false
    private var scannerRows = 0
    private var scannerUsed = false
    private var lastBandPublish = 0L
    private var routePoints = mutableListOf<Pair<Double, Double>>()
    private var scanSettings = ScanSettings()
    private var lastNotificationUpdate = 0L
    private var lastNotifiedCount = -1
    // Map + run log (Targets, Signal coverage, Run log).
    private var runLog: RunLog? = null
    private var sightingWriter: SightingStore.Writer? = null
    @Volatile private var knownMacs: Set<String> = emptySet()
    private var lastFixWallMs = 0L
    private var fixLost = true
    private var linkJob: Job? = null

    private val wifiScanReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.getBooleanExtra(WifiManager.EXTRA_RESULTS_UPDATED, false)) {
                processWifiResults()
            }
        }
    }

    private inner class ProviderListener(private val isGps: Boolean) : LocationListener {
        override fun onLocationChanged(location: Location) = onLocation(location, isGps)
        override fun onProviderDisabled(provider: String) { runLog?.note("Location provider '$provider' turned off") }
        override fun onProviderEnabled(provider: String) { runLog?.note("Location provider '$provider' turned on") }
        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) = Unit
    }
    // Separate listeners: a coarse network fix must never overwrite a fresh GPS fix.
    private val gpsListener = ProviderListener(isGps = true)
    private val networkListener = ProviderListener(isGps = false)
    private var lastFixIsGps = false

    private fun Location.candidate(isGps: Boolean) =
        PhoneFixChooser.Candidate(time, if (hasAccuracy()) accuracy else null, isGps)

    private fun onLocation(location: Location, isGps: Boolean) {
        val current = lastLocation?.candidate(lastFixIsGps)
        if (!PhoneFixChooser.replaces(current, location.candidate(isGps))) return
        lastLocation = location
        lastFixIsGps = isGps
        lastFixWallMs = System.currentTimeMillis()
        if (fixLost) {
            fixLost = false
            runLog?.note("Phone GPS fix" + if (location.hasAccuracy()) " (± ${location.accuracy.toInt()} m)" else "")
        }
        LiveMapState.setPhoneFix(
            PhoneFix(
                location.latitude, location.longitude,
                if (location.hasAccuracy()) location.accuracy.toDouble() else null,
                if (location.hasSpeed()) location.speed.toDouble() else null,
                if (location.hasBearing()) location.bearing.toDouble() else null,
                location.time,
            )
        )
        routePoints.add(location.latitude to location.longitude)
        if (!location.hasAccuracy() || location.accuracy <= TRACK_MAX_ACCURACY_M) {
            val point = TrackPoint(
                timeMs = location.time,
                lat = location.latitude,
                lon = location.longitude,
                alt = if (location.hasAltitude()) location.altitude else null,
            )
            trackPoints.lastOrNull()?.let { distanceM += Geo.distance(it.lat, it.lon, point.lat, point.lon) }
            trackPoints.add(point)
            trackWriter?.line(ActiveWalkStore.encode(point))
            LiveMapState.addTrackPoint(LatLon(point.lat, point.lon))
            publishDistance()
        }
    }

    private fun usesScannerTrack() = TrackChooser.usesScanner(trackPoints.size, scannerTrack.size, simulated)
    private fun walkTrack(): List<TrackPoint> = if (usesScannerTrack()) scannerTrack else trackPoints
    private fun walkDistance(): Double = if (usesScannerTrack()) scannerDistanceM else distanceM
    private fun publishDistance() {
        val d = walkDistance()
        WalkSessionState.update { if (it.distanceM == d) it else it.copy(distanceM = d) }
    }

    /** Once a simulated scanner is seen, the whole walk is test data (iOS RunEngine.simulatedScanner). */
    private fun markSimulated() {
        if (simulated) return
        simulated = true
        ActiveWalkStore.setSimulated(applicationContext)
        LiveMapState.setSimulated(true)
        runLog?.note("Simulated scanner (hello \"sim\": true): this walk is test data. It won't be uploaded to WiGLE or Strava or count toward stats.")
        WalkSessionState.update { it.copy(simulated = true, distanceM = walkDistance()) }
    }

    /** The scanner's `status` GPS fixes make up its own track for this walk. */
    private fun onScannerStatus(event: ScannerEvent.Status) {
        val gps = event.gps ?: return
        if (gps.fix < 2) return
        val p = gps.position ?: return
        if (p.acc != null && p.acc > TRACK_MAX_ACCURACY_M) return
        val t = event.ts.takeIf { it > 0 } ?: System.currentTimeMillis()
        val last = scannerTrack.lastOrNull()
        if (last != null && t <= last.timeMs) return
        val point = TrackPoint(timeMs = t, lat = p.lat, lon = p.lon, alt = p.alt)
        last?.let { scannerDistanceM += Geo.distance(it.lat, it.lon, point.lat, point.lon) }
        scannerTrack.add(point)
        scannerTrackWriter?.line(ActiveWalkStore.encode(point))
        LiveMapState.addScannerTrackPoint(LatLon(point.lat, point.lon))
        publishDistance()
    }

    /** Once a minute: run log heartbeat, GPS-lost check, wake lock renewal. */
    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            if (WalkSessionState.status.value.phase == WalkPhase.WALKING) {
                wakeLock?.let { runCatching { it.acquire(WAKELOCK_SAFETY_TIMEOUT_MS) } }
                if (!fixLost && System.currentTimeMillis() - lastFixWallMs > PhoneFixChooser.GPS_HOLD_MS) {
                    fixLost = true
                    runLog?.note("Phone GPS fix lost (none for ${PhoneFixChooser.GPS_HOLD_MS / 1000} s)")
                }
                val s = WalkSessionState.status.value
                runLog?.note("Heartbeat: ${s.apCount} networks, ${s.distanceM.toInt()} m, ${s.scannerRows} scanner rows, GPS ${if (fixLost) "searching" else "ok"}")
                handler.postDelayed(this, HEARTBEAT_MS)
            }
        }
    }

    /** Flushes the sightings file about once a second. */
    private val flushRunnable = object : Runnable {
        override fun run() {
            sightingWriter?.flush()
            if (WalkSessionState.status.value.phase == WalkPhase.WALKING) handler.postDelayed(this, 1_000L)
        }
    }

    /** Sends live stats to the Pi's e-ink Trip page every 5 s. */
    private val statsRunnable = object : Runnable {
        override fun run() {
            if (ScannerLink.state.value.link == ScannerLinkState.CONNECTED) {
                val moving = Track.movingSeconds(walkTrack())
                val dist = walkDistance()
                ScannerLink.send(
                    ScannerCommand.Stats(
                        dist = dist.toInt(),
                        moving = moving.toInt(),
                        pace = Track.pace(dist, moving)?.toInt(),
                        hr = null, // no live heart rate on Android (Health Connect is read after the walk)
                        fresh = null,
                        newNets = bandCounter.total,
                    ).withPosition(
                        // The phone's fix, for a scanner with no GPS of its own (display only, never in rows).
                        lat = lastLocation?.latitude,
                        lon = lastLocation?.longitude,
                        accM = lastLocation?.takeIf { it.hasAccuracy() }?.accuracy?.toDouble(),
                        ageMs = lastLocation?.let { (SystemClock.elapsedRealtimeNanos() - it.elapsedRealtimeNanos) / 1_000_000L },
                    )
                )
            }
            handler.postDelayed(this, STATS_INTERVAL_MS)
        }
    }

    private val bleScanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            logBleResult(result)
        }
    }

    private val stepCounterSensor: Sensor?
        get() = sensorManager.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)

    private val scanRunnable = object : Runnable {
        override fun run() {
            if (scanSettings.scansWifi) {
                @Suppress("DEPRECATION")
                wifiManager.startScan() // return value ignored: false just means this cycle was throttled
            }
            val unthrottled = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !wifiManager.isScanThrottleEnabled
            handler.postDelayed(this, if (unthrottled) SCAN_INTERVAL_UNTHROTTLED_MS else SCAN_INTERVAL_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        locationManager = applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        sensorManager = applicationContext.getSystemService(Context.SENSOR_SERVICE) as SensorManager
        sessionLogManager = SessionLogManager(applicationContext)
        healthConnectManager = HealthConnectManager(applicationContext)
        createNotificationChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val phase = WalkSessionState.status.value.phase
        when (intent?.action) {
            ACTION_STOP -> when (phase) {
                WalkPhase.WALKING -> stopSessionAndSync()
                WalkPhase.SAVING -> Unit // already finishing up
                WalkPhase.IDLE -> stopSelf(startId)
            }
            ACTION_START, ACTION_RESUME -> when (phase) {
                // A walk Android interrupted is picked back up rather than replaced.
                WalkPhase.IDLE -> {
                    // Both arrive via startForegroundService: go foreground right away.
                    runCatching { startForeground(NOTIFICATION_ID, buildWalkingNotification(apCount = 0)) }
                    val fresh = intent.action == ACTION_START
                    if (!resumeIfNeeded(startId, startFreshIfSaved = fresh)) {
                        if (fresh) startSession() else { stopForeground(STOP_FOREGROUND_REMOVE); stopSelf(startId) }
                    }
                }
                // Started via startForegroundService, so the foreground
                // contract still applies - re-post the current notification,
                // but never restart or reset the walk in progress.
                WalkPhase.WALKING -> {
                    startForeground(NOTIFICATION_ID, buildWalkingNotification())
                    // Physical activity may have just been granted mid-walk.
                    ensureStepCounter()
                }
                WalkPhase.SAVING -> startForeground(NOTIFICATION_ID, buildSavingNotification())
            }
            // A null intent is a sticky restart after Android killed the
            // process mid-walk: resume that walk (never begin a new one).
            else -> if (phase == WalkPhase.IDLE && !resumeIfNeeded(startId, startFreshIfSaved = false)) stopSelf(startId)
        }
        // Sticky: if Android kills the process mid-walk it restarts the
        // service, which resumes the walk from disk (ActiveWalkStore).
        return START_STICKY
    }

    @Volatile private var resuming = false

    /**
     * Resumes the walk recorded in [ActiveWalkStore], if there is one that is
     * recent and not already saved. Returns true if a resume is under way.
     */
    private fun resumeIfNeeded(startId: Int, startFreshIfSaved: Boolean): Boolean {
        val w = ActiveWalkStore.load(applicationContext) ?: return false
        if (!ActiveWalkStore.isFresh(w)) {
            // Too old to resume. Its CSV stays in files/ (never deleted unread).
            ActiveWalkStore.clear(applicationContext); return false
        }
        if (resuming) return true
        resuming = true
        serviceScope.launch {
            // Already saved (killed during the post-save work): never resurrect it.
            val saved = runCatching { AppDatabase.get(applicationContext).walkSessionDao().countByStart(w.startMs) > 0 }.getOrDefault(false)
            handler.post {
                resuming = false
                if (saved) {
                    ActiveWalkStore.clear(applicationContext)
                    if (WalkSessionState.status.value.phase == WalkPhase.IDLE) {
                        if (startFreshIfSaved) startSession() else { stopForeground(STOP_FOREGROUND_REMOVE); stopSelf(startId) }
                    }
                } else if (WalkSessionState.status.value.phase == WalkPhase.IDLE) {
                    startSession(resume = w)
                }
            }
        }
        return true
    }

    private fun startSession(resume: ActiveWalk? = null) {
        try {
            startForeground(NOTIFICATION_ID, buildWalkingNotification(apCount = 0))
        } catch (e: Exception) {
            // Android 12+ may refuse a foreground start from the background
            // (sticky restart). The walk stays on disk; opening the app resumes it.
            stopSelf()
            return
        }

        sessionStartTime = resume?.let { Instant.ofEpochMilli(it.startMs) } ?: Instant.now()
        stepsAtSessionStart = -1
        bandCounter = BandCounter()
        deduper = RowDeduper()
        trackPoints = mutableListOf()
        distanceM = 0.0
        scannerTrack = mutableListOf()
        scannerDistanceM = 0.0
        scannerRows = 0
        scannerUsed = false
        routePoints = mutableListOf()
        lastNotifiedCount = -1
        scanSettings = ScanSettingsStore.settings(applicationContext).value
        LiveScanState.clear()
        LiveMapState.clear()
        val startMs = sessionStartTime!!.toEpochMilli()
        val sessionName = SESSION_NAME.format(sessionStartTime)
        val paired = ScannerPrefs.paired(applicationContext).value
        val resumedCsv = resume?.csvPath?.let { java.io.File(it) }?.let { sessionLogManager.resumeSessionFile(it) }
        val csv = resumedCsv ?: sessionLogManager.startNewSessionFile(paired?.name, ScannerLink.state.value.hello?.model)
        ActiveWalkStore.save(applicationContext, ActiveWalk(sessionName, startMs, csv?.absolutePath))
        if (resume == null) ActiveWalkStore.clearSimulated(applicationContext)
        simulated = resume != null && ActiveWalkStore.isSimulated(applicationContext)
        LiveMapState.setSimulated(simulated)
        runLog = RunLog(RunLog.fileFor(applicationContext, startMs)).also {
            if (resume != null) it.note("Walk resumed after Android stopped the app") else
            it.note("Walk started (Wi-Fi 2.4: ${scanSettings.scan24GHz}, 5/6: ${scanSettings.scan5GHz}, BLE: ${scanSettings.scanBluetoothLe})")
            if (!hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)) it.note("No precise location permission: rows can't be geotagged by the phone")
        }
        sightingWriter = SightingStore.Writer(SightingStore.fileFor(applicationContext, startMs), append = resume != null)
        if (resume != null) restoreFromDisk(startMs, resumedCsv)
        trackWriter = ActiveWalkStore.Appender(ActiveWalkStore.trackFile(applicationContext, startMs), append = resume != null)
        scannerTrackWriter = ActiveWalkStore.Appender(ActiveWalkStore.scannerTrackFile(applicationContext, startMs), append = resume != null)
        knownMacs = emptySet()
        serviceScope.launch {
            knownMacs = runCatching { AppDatabase.get(applicationContext).seenNetworkDao().allMacs().map { it.lowercase() }.toHashSet() }
                .getOrDefault(emptySet())
        }
        fixLost = true
        lastFixWallMs = System.currentTimeMillis()

        WalkSessionState.update {
            WalkStatus(phase = WalkPhase.WALKING, startedAtMillis = startMs, distanceM = walkDistance(),
                apCount = bandCounter.total, bandCounts = bandCounter.counts(), simulated = simulated)
        }
        if (SimulatedWalk.isSim(ScannerLink.state.value)) markSimulated()

        acquireWakeLock()
        registerWifiReceiver()
        startLocationUpdates()
        ensureStepCounter()
        if (scanSettings.scanBluetoothLe) startBleScan()
        handler.post(scanRunnable)
        handler.postDelayed(statsRunnable, STATS_INTERVAL_MS)
        handler.postDelayed(heartbeatRunnable, HEARTBEAT_MS)
        handler.postDelayed(flushRunnable, 1_000L)
        linkJob = mainScope.launch {
            var last: ScannerLinkState? = null
            ScannerLink.state.collect { st ->
                if (SimulatedWalk.isSim(st)) markSimulated()
                if (st.link != last) {
                    if (last != null || st.link == ScannerLinkState.CONNECTED) runLog?.note("Pi scanner: ${st.link.name.lowercase().replace('_', ' ')}")
                    last = st.link
                }
            }
        }

        // Pi scanner (if paired): its rows merge into this walk's CSV. Events
        // arrive on the link thread; hop to the main thread like every other radio.
        ScannerLink.eventSink = { event -> handler.post { onScannerEvent(event) } }
        if (paired != null) {
            // Every accepted seq goes to a sidecar, so a restarted walk asks the
            // scanner only for what it is missing (and never duplicates rows).
            val resumedSeqs = resume?.let { ActiveWalkStore.loadSeqs(applicationContext, sessionName) }
            seqWriter = ActiveWalkStore.Appender(ActiveWalkStore.seqFile(applicationContext, sessionName), append = resumedSeqs != null)
            ScannerLink.beginWalk(sessionName, seqWriter, resumedSeqs)
        }

        // Settings switches apply live: turning BLE off mid-walk stops BLE now.
        settingsJob = mainScope.launch {
            ScanSettingsStore.settings(applicationContext).collect { applyScanSettings(it) }
        }
    }

    /** After a restart: the track and the per-band counts come back from the walk's files. */
    private fun restoreFromDisk(startMs: Long, csv: java.io.File?) {
        val track = ActiveWalkStore.loadTrack(applicationContext, startMs)
        trackPoints = track.toMutableList()
        distanceM = track.zipWithNext { a, b -> Geo.distance(a.lat, a.lon, b.lat, b.lon) }.sum()
        routePoints = track.map { it.lat to it.lon }.toMutableList()
        track.forEach { LiveMapState.addTrackPoint(LatLon(it.lat, it.lon)) }
        val sTrack = ActiveWalkStore.loadScannerTrack(applicationContext, startMs)
        scannerTrack = sTrack.toMutableList()
        scannerDistanceM = sTrack.zipWithNext { a, b -> Geo.distance(a.lat, a.lon, b.lat, b.lon) }.sum()
        sTrack.forEach { LiveMapState.addScannerTrackPoint(LatLon(it.lat, it.lon)) }
        val rows = csv?.let { f -> runCatching { com.warwalking.app.storage.WigleCsv.parseRows(f.readText()) }.getOrNull() }.orEmpty()
        for (r in rows) {
            val ble = r.type.equals("BLE", ignoreCase = true)
            val band = if (ble) RadioBand.BLE else r.freqMhz?.let { RadioBand.forFrequency(it) }
            bandCounter.add(r.mac, band)
            r.timeMs?.let { deduper.shouldLog(r.mac, ble, it) }
        }
        SightingStore.load(applicationContext, startMs).forEach { LiveMapState.addSighting(it) }
    }

    private fun applyScanSettings(settings: ScanSettings) {
        val bleWasOn = scanSettings.scanBluetoothLe
        scanSettings = settings
        if (WalkSessionState.status.value.phase != WalkPhase.WALKING) return
        if (settings.scanBluetoothLe && !bleWasOn) startBleScan()
        if (!settings.scanBluetoothLe && bleWasOn) stopBleScan()
    }

    private fun stopSessionAndSync() {
        val startTime = sessionStartTime ?: Instant.now()
        val endTime = Instant.now()
        val statusAtStop = WalkSessionState.status.value

        settingsJob?.cancel()
        settingsJob = null
        linkJob?.cancel()
        linkJob = null
        handler.removeCallbacks(scanRunnable)
        handler.removeCallbacks(statsRunnable)
        handler.removeCallbacks(heartbeatRunnable)
        handler.removeCallbacks(flushRunnable)
        sightingWriter?.close()
        sightingWriter = null
        val log = runLog
        val useScannerTrack = usesScannerTrack()
        log?.note("Walk stopped: ${statusAtStop.apCount} networks, ${walkDistance().toInt()} m (${if (useScannerTrack) "scanner" else "phone"} track: " +
            "${trackPoints.size} phone / ${scannerTrack.size} scanner points), ${scannerRows} scanner rows" + if (simulated) ", SIMULATED" else "")
        ScannerLink.eventSink = null
        ScannerLink.endWalk()
        trackWriter?.close(); trackWriter = null
        scannerTrackWriter?.close(); scannerTrackWriter = null
        seqWriter?.close(); seqWriter = null
        removeLocationUpdates()
        unregisterStepCounter()
        stopBleScan()
        unregisterWifiReceiverIfNeeded()

        WalkSessionState.update { it.copy(phase = WalkPhase.SAVING) }
        startForeground(NOTIFICATION_ID, buildSavingNotification())

        val apCount = bandCounter.total
        val bandCounts = bandCounter.counts()
        val macs = bandCounter.macs()
        // Like iOS chooseTrack: the scanner's track on a simulated walk (the phone
        // isn't on it) or when the phone has no usable track; else the phone's.
        val track = walkTrack().toList()
        val walkedM = walkDistance()
        val isSimulated = simulated
        val usedScanner = scannerUsed
        val route = if (useScannerTrack) track.map { it.lat to it.lon } else routePoints.toList()
        val sensorSteps = statusAtStop.liveSteps.takeIf { statusAtStop.stepTracking == StepTracking.COUNTING }
        val logFile = sessionLogManager.finishSessionFile()

        serviceScope.launch {
            var message = "Couldn't save this walk."
            try {
                // Points only ever come from Health Connect-verified steps - the
                // raw step-counter sensor is easy to fake, which is what the
                // Exploration Index is designed to resist. The sensor's figure
                // is still stored, for display only, so History can say "~N
                // steps (unverified)" instead of a bare 0.
                val healthConnectGranted = healthConnectManager.hasPermissions()
                val verifiedSteps = if (healthConnectGranted) {
                    healthConnectManager.fetchStepsDelta(startTime, endTime).toInt()
                } else {
                    0
                }

                // Nothing worth keeping or uploading if no network was logged.
                // A simulated walk's file is never uploaded, so it isn't kept either.
                val keepCsv = logFile != null && apCount > 0 && !isSimulated
                if (!keepCsv) logFile?.delete()

                val db = AppDatabase.get(applicationContext)
                val dao = db.walkSessionDao()
                val heartRate = healthConnectManager.fetchHeartRate(startTime, endTime)
                // "New to me": never logged on any earlier walk on this phone.
                // Simulated (invented) networks never become "seen": they'd poison new-to-me and Targets.
                val newToMe = if (isSimulated) null else if (macs.isEmpty()) 0 else db.seenNetworkDao()
                    .insertAll(macs.map { SeenNetworkEntity(it, endTime.toEpochMilli()) })
                    .count { it != -1L }
                var sessionEntity = WalkSessionEntity(
                    startTime = startTime.toEpochMilli(),
                    endTime = endTime.toEpochMilli(),
                    stepsCounted = verifiedSteps,
                    apDiscovered = apCount,
                    routePoints = encodeRoutePoints(route),
                    csvPath = if (keepCsv) logFile?.absolutePath else null,
                    stepSource = if (healthConnectGranted) STEP_SOURCE_HEALTH_CONNECT else STEP_SOURCE_NONE,
                    sensorSteps = sensorSteps,
                    trackPoints = TrackCodec.encodeTrack(track),
                    hrSamples = TrackCodec.encodeHr(heartRate),
                    distanceM = walkedM,
                    movingSeconds = Track.movingSeconds(track),
                    wifi24Count = bandCounts[RadioBand.GHZ_24],
                    wifi5Count = bandCounts[RadioBand.GHZ_5],
                    wifi6Count = bandCounts[RadioBand.GHZ_6],
                    bleCount = bandCounts[RadioBand.BLE],
                    newToMe = newToMe,
                    usedScanner = usedScanner,
                    simulated = if (isSimulated) true else null,
                )
                sessionEntity = sessionEntity.copy(id = dao.insert(sessionEntity))
                // Saved: a restart from here on must never resurrect this walk.
                ActiveWalkStore.clear(applicationContext)
                runCatching { com.warwalking.app.share.RecapReminder.refresh(applicationContext) }
                log?.note("Walk saved (${if (isSimulated) "simulated, not added to seen networks" else "$newToMe new to this phone"}; steps ${if (healthConnectGranted) "from Health Connect" else "not verified"})")
                // Opens the end-of-walk summary right away; its WiGLE section follows the upload live.
                WalkSessionState.showSummary(sessionEntity.id)

                message = if (isSimulated) {
                    "Simulated walk saved. It's test data from a simulated scanner, so it is never uploaded to WiGLE or Strava and doesn't count toward your stats."
                } else if (!keepCsv) {
                    "Walk saved. No networks were found, so there was nothing to upload."
                } else {
                    when (val outcome = WalkUploader(applicationContext).upload(sessionEntity)) {
                        is UploadOutcome.Uploaded ->
                            "Walk saved and uploaded to WiGLE: ${pluralize(apCount, "network")}."
                        UploadOutcome.NoCredentials ->
                            "Walk saved. Its scan data is kept on this phone - add your WiGLE API keys in Settings, then upload it from History."
                        UploadOutcome.NoScanFile ->
                            "Walk saved, but its scan file is missing, so it can't be uploaded."
                        UploadOutcome.WaitingForWifi ->
                            "Walk saved. It will upload to WiGLE on Wi-Fi (or tap Upload in History)."
                        is UploadOutcome.Failed ->
                            "Walk saved, but the WiGLE upload didn't go through. ${outcome.message} The scan data is kept; retry from History."
                        UploadOutcome.Simulated ->
                            "Simulated walk saved. It is never uploaded."
                    }
                }
                // Strava (bring-your-own API app), if connected. Never blocks the save.
                if (!isSimulated && StravaStore.isConnected(applicationContext) && track.size >= 2) {
                    val latest = dao.getById(sessionEntity.id) ?: sessionEntity
                    message += " " + StravaUploader(applicationContext).upload(latest).message
                }
            } catch (e: Exception) {
                e.printStackTrace()
                log?.note("Saving failed: ${e.javaClass.simpleName}")
                message = "Couldn't save this walk. Any scan data recorded is still on this phone."
            } finally {
                if (WalkSessionState.visibleScreens == 0) postResultNotification(message)
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                // Only now does the dashboard re-enable START, so a new walk
                // can't be started into a service that is shutting down.
                WalkSessionState.update { WalkStatus() }
                WalkSessionState.publishResult(message)
            }
        }
    }

    private fun acquireWakeLock() {
        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "WarWalking::ScanWakeLock").apply {
            setReferenceCounted(false)
            acquire(WAKELOCK_SAFETY_TIMEOUT_MS)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    private fun registerWifiReceiver() {
        val filter = IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(wifiScanReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(wifiScanReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun unregisterWifiReceiverIfNeeded() {
        if (receiverRegistered) {
            runCatching { unregisterReceiver(wifiScanReceiver) }
            receiverRegistered = false
        }
    }

    // --- Notifications -----------------------------------------------------

    private fun openAppIntent(): PendingIntent = PendingIntent.getActivity(
        this,
        0,
        Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    // getService (not getForegroundService): the app already holds a
    // foreground service while this action is visible, so a plain start is
    // allowed, and ACTION_STOP never needs to call startForeground itself.
    private fun stopWalkIntent(): PendingIntent = PendingIntent.getService(
        this,
        1,
        Intent(this, WarWalkingService::class.java).setAction(ACTION_STOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    private fun buildWalkingNotification(apCount: Int = bandCounter.total) =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Walk in progress")
            .setContentText(
                if (apCount == 0) "Scanning wireless terrain..."
                else "Scanning wireless terrain · ${pluralize(apCount, "network")} found"
            )
            .setSmallIcon(R.drawable.ic_stat_walk)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAppIntent())
            .addAction(R.drawable.ic_stop, "Stop walk", stopWalkIntent())
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()

    private fun buildSavingNotification() =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Saving your walk")
            .setContentText("Saving and uploading...")
            .setSmallIcon(R.drawable.ic_stat_walk)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAppIntent())
            .build()

    /** Keeps the shade's network count current without re-posting on every BLE beacon. */
    private fun refreshWalkingNotification() {
        val count = bandCounter.total
        val now = SystemClock.elapsedRealtime()
        if (count == lastNotifiedCount || now - lastNotificationUpdate < NOTIFICATION_UPDATE_MIN_MS) return
        if (WalkSessionState.status.value.phase != WalkPhase.WALKING) return
        lastNotifiedCount = count
        lastNotificationUpdate = now
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, buildWalkingNotification(count))
    }

    /** The outcome, for when nobody had the app open to see the in-app message. */
    private fun postResultNotification(message: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !hasPermission(Manifest.permission.POST_NOTIFICATIONS)
        ) return
        val notification = NotificationCompat.Builder(this, RESULT_CHANNEL_ID)
            .setContentTitle("Walk saved")
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setSmallIcon(R.drawable.ic_stat_walk)
            .setAutoCancel(true)
            .setContentIntent(openAppIntent())
            .build()
        getSystemService(NotificationManager::class.java).notify(RESULT_NOTIFICATION_ID, notification)
    }

    private fun hasPermission(permission: String) =
        ActivityCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    // --- Sensors and radios ------------------------------------------------

    /**
     * GPS every 2 s and the network provider every 10 s, each on its own
     * listener ([PhoneFixChooser] keeps a fresh GPS fix over a coarse network
     * one). minDistance 0: standing still must still produce fixes, or rows
     * would go unplaced after the fix aged out.
     */
    @android.annotation.SuppressLint("MissingPermission")
    private fun startLocationUpdates() {
        if (!hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)) return
        for ((provider, listener, interval) in listOf(
            Triple(LocationManager.GPS_PROVIDER, gpsListener, 2_000L),
            Triple(LocationManager.NETWORK_PROVIDER, networkListener, 10_000L),
        )) {
            if (!runCatching { locationManager.isProviderEnabled(provider) }.getOrDefault(false)) continue
            // Seed from a recent prior fix so the first rows can be placed.
            if (lastLocation == null) {
                runCatching { locationManager.getLastKnownLocation(provider) }.getOrNull()
                    ?.takeIf { System.currentTimeMillis() - it.time < PhoneFixChooser.GPS_HOLD_MS }
                    ?.let { lastLocation = it; lastFixIsGps = provider == LocationManager.GPS_PROVIDER }
            }
            runCatching { locationManager.requestLocationUpdates(provider, interval, 0f, listener, Looper.getMainLooper()) }
        }
    }

    private fun removeLocationUpdates() {
        runCatching { locationManager.removeUpdates(gpsListener) }
        runCatching { locationManager.removeUpdates(networkListener) }
    }

    /**
     * Registers the hardware step counter if it can be used. On Android 10+
     * TYPE_STEP_COUNTER delivers nothing without the Physical activity
     * (ACTIVITY_RECOGNITION) runtime grant, so that case is reported to the UI
     * instead of silently showing 0 steps.
     */
    private fun ensureStepCounter() {
        if (stepListenerRegistered) return
        val sensor = stepCounterSensor
        val tracking = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                !hasPermission(Manifest.permission.ACTIVITY_RECOGNITION) -> StepTracking.NO_PERMISSION
            sensor == null -> StepTracking.NO_SENSOR
            else -> {
                stepListenerRegistered =
                    sensorManager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
                if (stepListenerRegistered) StepTracking.COUNTING else StepTracking.NO_SENSOR
            }
        }
        WalkSessionState.update { it.copy(stepTracking = tracking) }
    }

    private fun unregisterStepCounter() {
        sensorManager.unregisterListener(this)
        stepListenerRegistered = false
    }

    private fun startBleScan() {
        if (!hasPermission(Manifest.permission.BLUETOOTH_SCAN)) return
        val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as? android.bluetooth.BluetoothManager)?.adapter
        if (adapter?.isEnabled != true) return
        bluetoothLeScanner = adapter.bluetoothLeScanner
        // Unfiltered: everything, but Android 8.1+ pauses unfiltered scans while
        // the screen is off. The second scan uses manufacturer filters (allowed
        // with the screen off) for the companies behind most pocket-visible
        // beacons, so phone BLE keeps logging those in a pocket. See README.
        runCatching { bluetoothLeScanner?.startScan(bleScanCallback) }
        runCatching {
            bluetoothLeScanner?.startScan(
                BlePocketScan.filters(),
                android.bluetooth.le.ScanSettings.Builder().setScanMode(android.bluetooth.le.ScanSettings.SCAN_MODE_LOW_POWER).build(),
                blePocketCallback,
            )
        }
    }

    private fun stopBleScan() {
        if (hasPermission(Manifest.permission.BLUETOOTH_SCAN)) {
            runCatching { bluetoothLeScanner?.stopScan(bleScanCallback) }
            runCatching { bluetoothLeScanner?.stopScan(blePocketCallback) }
        }
        bluetoothLeScanner = null
    }

    private fun processWifiResults() {
        if (!hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)) return
        if (WalkSessionState.status.value.phase != WalkPhase.WALKING) return
        val settings = scanSettings
        if (!settings.scansWifi) return
        val now = System.currentTimeMillis()

        for (result in wifiManager.scanResults) {
            // Honors the 2.4 GHz / 5 GHz switches: rows from a disabled band are
            // never logged, counted or uploaded.
            if (!settings.includesWifiFrequency(result.frequency)) continue
            @Suppress("DEPRECATION")
            logRow(
                mac = result.BSSID ?: continue, name = result.SSID ?: "", auth = result.capabilities ?: "",
                freq = result.frequency, rssi = result.level, isBle = false,
                scannerFix = null, timeMs = now, source = "phone",
            )
        }
        publishApCount()
    }

    private fun logBleResult(result: ScanResult) {
        if (!scanSettings.scanBluetoothLe) return
        if (WalkSessionState.status.value.phase != WalkPhase.WALKING) return
        val mac = result.device.address ?: return
        val mfr = result.scanRecord?.manufacturerSpecificData?.takeIf { it.size() > 0 }?.keyAt(0)
        logRow(
            mac = mac, name = result.scanRecord?.deviceName ?: "", auth = "", freq = 0, rssi = result.rssi,
            isBle = true, scannerFix = null, timeMs = System.currentTimeMillis(), source = "phone", mfgrId = mfr,
        )
        publishApCount()
    }

    /** Pi scanner events (main thread). Rows merge into the same CSV as the phone's own scans. */
    private fun onScannerEvent(event: ScannerEvent) {
        if (WalkSessionState.status.value.phase != WalkPhase.WALKING) return
        val settings = scanSettings
        if (SimulatedWalk.isSim(ScannerLink.state.value.hello)) markSimulated()
        when (event) {
            is ScannerEvent.Status -> { onScannerStatus(event); return }
            is ScannerEvent.Wifi -> {
                if (!settings.includesWifiFrequency(event.freq)) return
                scannerUsed = true
                if (logRow(event.bssid, event.ssid, event.auth, event.freq, event.rssi, false, event.fix, event.ts.takeIf { it > 0 } ?: System.currentTimeMillis(), "scanner", channel = event.ch)) scannerRows++
            }
            is ScannerEvent.Ble -> {
                if (!settings.scanBluetoothLe) return
                scannerUsed = true
                if (logRow(event.mac, event.name, "", 0, event.rssi, true, event.fix, event.ts.takeIf { it > 0 } ?: System.currentTimeMillis(), "scanner", mfgrId = event.mfr)) scannerRows++
            }
            else -> return
        }
        publishApCount()
    }

    /**
     * The phone's own position at [timeMs]: the live fix (held up to 60 s, so
     * standing still with a quiet GPS still places rows), or the nearest track
     * point within 30 s.
     */
    private fun phoneFixAt(timeMs: Long): TimedFix? {
        lastLocation?.let { loc ->
            if (kotlin.math.abs(timeMs - loc.time) <= PhoneFixChooser.GPS_HOLD_MS) {
                return TimedFix(GeoFix(loc.latitude, loc.longitude, if (loc.hasAltitude()) loc.altitude else null,
                    if (loc.hasAccuracy()) loc.accuracy.toDouble() else null), loc.time)
            }
        }
        val nearest = trackPoints.minByOrNull { kotlin.math.abs(it.timeMs - timeMs) } ?: return null
        if (kotlin.math.abs(nearest.timeMs - timeMs) > FixResolver.MAX_PHONE_FIX_AGE_MS) return null
        return TimedFix(GeoFix(nearest.lat, nearest.lon, nearest.alt, null), nearest.timeMs)
    }

    /**
     * Logs one row (phone or scanner) to the walk's CSV. Position: the
     * scanner's fix, or the phone's when the scanner has none or the phone's is
     * more accurate; rows nobody can place are dropped, never uploaded.
     * Returns true if the row was written.
     */
    private fun logRow(
        mac: String, name: String, auth: String, freq: Int, rssi: Int, isBle: Boolean,
        scannerFix: GeoFix?, timeMs: Long, source: String, channel: Int = channelForFrequency(freq),
        mfgrId: Int? = null,
    ): Boolean {
        // A simulated scanner's positions are invented, so on a simulated walk the two
        // sources never place each other's rows (a mix strings targets between places).
        val phone = if (simulated && source == "scanner") null else phoneFixAt(timeMs)
        val preferPhone = MapPrefs.settings(applicationContext).value.fixPreference == FixPreference.PHONE
        // The phone's own rows (no scanner fix) may use its held fix; the scanner rule keeps 30 s.
        val maxAge = if (scannerFix == null) PhoneFixChooser.GPS_HOLD_MS else FixResolver.MAX_PHONE_FIX_AGE_MS
        val fix = FixResolver.resolve(scannerFix, phone, timeMs, maxAgeMs = maxAge, preferPhone = preferPhone) ?: return false
        if (!deduper.shouldLog(mac, isBle, timeMs)) return false
        val band = if (isBle) RadioBand.BLE else RadioBand.forFrequency(freq)
        bandCounter.add(mac, band)
        val geotag = if (scannerFix != null && fix === scannerFix) GeotagSource.SCANNER else GeotagSource.PHONE
        LiveMapState.setGeotag(geotag)
        val sighting = Sighting(
            mac = mac, ssid = name, band = band?.wire, rssi = rssi, lat = fix.lat, lon = fix.lon, timeMs = timeMs,
            open = Targets.isOpen(auth, isBle), isNew = mac.lowercase() !in knownMacs, source = source,
        )
        sightingWriter?.add(sighting)
        LiveMapState.addSighting(sighting)
        // Safety net: an invented network (locally administered MAC from a simulated scanner) never enters the upload file.
        val scannerSim = simulated || SimulatedWalk.isSim(ScannerLink.state.value.hello)
        if (SimulatedWalk.keepInUploadFile(source == "scanner", scannerSim, mac)) sessionLogManager.logNetworkRow(
            mac = mac,
            ssid = name,
            capabilities = auth,
            channel = if (isBle) null else channel,
            freqMhz = if (isBle) null else freq,
            rssi = rssi,
            lat = fix.lat,
            lon = fix.lon,
            alt = fix.alt ?: 0.0,
            accuracy = fix.acc ?: 0.0,
            isBle = isBle,
            mfgrId = mfgrId,
            timeMs = timeMs,
        )
        LiveScanState.addOrUpdate(LiveScanEntry(mac, name, rssi, if (isBle) "BLE" else "WIFI", System.currentTimeMillis(), source, band?.wire))
        return true
    }

    private fun publishApCount() {
        val count = bandCounter.total
        val now = SystemClock.elapsedRealtime()
        // Band counts change with every row; a couple of UI updates a second is plenty.
        if (now - lastBandPublish >= 500 || count != WalkSessionState.status.value.apCount) {
            lastBandPublish = now
            val bands = bandCounter.counts()
            WalkSessionState.update { it.copy(apCount = count, bandCounts = bands, scannerRows = scannerRows) }
        }
        refreshWalkingNotification()
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type != Sensor.TYPE_STEP_COUNTER) return
        val totalSinceBoot = event.values[0].toInt()
        if (stepsAtSessionStart < 0) stepsAtSessionStart = totalSinceBoot
        val steps = totalSinceBoot - stepsAtSessionStart
        WalkSessionState.update { it.copy(liveSteps = steps) }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        if (WalkSessionState.status.value.phase == WalkPhase.WALKING) runLog?.note("App closed from recents; the walk keeps running")
    }

    override fun onDestroy() {
        super.onDestroy()
        if (WalkSessionState.status.value.phase == WalkPhase.WALKING) runLog?.note("Walk service stopped by the system mid-walk (it resumes when restarted or when the app opens)")
        sightingWriter?.close()
        handler.removeCallbacks(heartbeatRunnable)
        handler.removeCallbacks(flushRunnable)
        settingsJob?.cancel()
        mainScope.cancel()
        handler.removeCallbacks(scanRunnable)
        handler.removeCallbacks(statsRunnable)
        ScannerLink.eventSink = null
        unregisterWifiReceiverIfNeeded()
        removeLocationUpdates()
        unregisterStepCounter()
        stopBleScan()
        trackWriter?.close(); trackWriter = null
        scannerTrackWriter?.close(); scannerTrackWriter = null
        seqWriter?.close(); seqWriter = null
        releaseWakeLock()
        serviceScope.cancel()
        // If the system tears the service down mid-walk, don't leave the UI
        // showing a walk that no longer exists.
        WalkSessionState.update { if (it.phase == WalkPhase.IDLE) it else WalkStatus() }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createNotificationChannels() {
        val manager = getSystemService(NotificationManager::class.java)
        // Same channel id as before, so existing user settings carry over;
        // only the visible name changes.
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Active walk", NotificationManager.IMPORTANCE_LOW)
        )
        manager.createNotificationChannel(
            NotificationChannel(RESULT_CHANNEL_ID, "Walk results", NotificationManager.IMPORTANCE_DEFAULT)
        )
    }
}
