package com.warwalking.app.scanner

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.Executors

enum class ScannerLinkState { NOT_PAIRED, DISCONNECTED, CONNECTING, CONNECTED }

data class ScannerUiState(
    val link: ScannerLinkState = ScannerLinkState.NOT_PAIRED,
    val name: String? = null,
    val hello: ScannerEvent.Hello? = null,
    val status: ScannerEvent.Status? = null,
    val statusAtMillis: Long = 0L,
    val message: String? = null,
)

data class FoundScanner(val address: String, val name: String, val rssi: Int)

/**
 * The phone side (BLE central) of protocol v1. One per process: the walk
 * service feeds its events into the walk's CSV, the dashboard shows its
 * status, Settings pairs/forgets it.
 *
 * - Pairing = remembering the address (the Pi needs no bonding).
 * - Auto-reconnect: after a drop, reconnects with autoConnect=true so Android
 *   reattaches as soon as the scanner is back in range.
 * - Requests a 517-byte MTU; framing never depends on it (LineFramer).
 * - All GATT callbacks are handled on one thread, in order.
 * - After a reconnect mid-walk, replays from the first missing seq
 *   ([ScannerSession] / [SeqTracker], docs/protocol/NOTES.md).
 */
@SuppressLint("MissingPermission") // every entry point checks hasConnectPermission()/hasScanPermission()
object ScannerLink {
    private const val REQUESTED_MTU = 517
    private const val RECONNECT_DELAY_MS = 3_000L
    private const val WRITE_TIMEOUT_MS = 3_000L
    /** Longest line any peer accepts (docs/protocol/NOTES.md). */
    const val MAX_LINE_BYTES = 65_536

    private val dispatcher = Executors.newSingleThreadExecutor { r -> Thread(r, "scanner-link") }.asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)

    private lateinit var appContext: Context
    private val _state = MutableStateFlow(ScannerUiState())
    val state: StateFlow<ScannerUiState> = _state.asStateFlow()

    private val _found = MutableStateFlow<List<FoundScanner>>(emptyList())
    val found: StateFlow<List<FoundScanner>> = _found.asStateFlow()
    private val _discovering = MutableStateFlow(false)
    val discovering: StateFlow<Boolean> = _discovering.asStateFlow()

    private var gatt: BluetoothGatt? = null
    private var wantConnected = false
    private var payload = 20
    private val framer = LineFramer()
    private val session = ScannerSession()
    private var minuteJob: Job? = null
    private var pendingWrite: CompletableDeferred<Boolean>? = null
    private val writes = Channel<ByteArray>(Channel.UNLIMITED)
    private var writerJob: Job? = null
    private var lastRoute: ScannerCommand.Route? = null
    private var lastStreets: ScannerCommand.Streets? = null
    /** When start/replay was last sent, so a hello echoed right after it isn't acted on twice. */
    private var lastHandshakeAt = 0L

    /** Receives every new (non-duplicate) event while a walk is running. Set by the walk service. */
    @Volatile var eventSink: ((ScannerEvent) -> Unit)? = null

    fun init(context: Context) {
        if (::appContext.isInitialized) return
        appContext = context.applicationContext
        val paired = ScannerPrefs.paired(appContext).value
        _state.value = ScannerUiState(
            link = if (paired == null) ScannerLinkState.NOT_PAIRED else ScannerLinkState.DISCONNECTED,
            name = paired?.name,
        )
    }

    private fun granted(p: String) = ContextCompat.checkSelfPermission(appContext, p) == PackageManager.PERMISSION_GRANTED

    fun hasConnectPermission() = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || granted(Manifest.permission.BLUETOOTH_CONNECT)
    fun hasScanPermission() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        granted(Manifest.permission.BLUETOOTH_SCAN)
    } else {
        granted(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private val adapter get() = (appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    // --- Discovery / pairing --------------------------------------------------

    private val discoveryCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val address = result.device.address ?: return
            val name = result.scanRecord?.deviceName ?: runCatching { result.device.name }.getOrNull() ?: "WarWalker"
            _found.update { list -> (list.filterNot { it.address == address } + FoundScanner(address, name, result.rssi)).sortedByDescending { it.rssi } }
        }
    }

    /** Scans ~15 s for scanners advertising the WarWalker service. */
    fun startDiscovery() {
        if (!hasScanPermission()) { note("Allow Nearby devices to find the scanner."); return }
        val scanner = adapter?.takeIf { it.isEnabled }?.bluetoothLeScanner
            ?: run { note("Turn on Bluetooth to find the scanner."); return }
        _found.value = emptyList()
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(ScannerUuids.SERVICE)).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        runCatching { scanner.startScan(listOf(filter), settings, discoveryCallback) }
            .onFailure { note("Couldn't scan for the scanner."); return }
        _discovering.value = true
        scope.launch {
            delay(15_000)
            stopDiscovery()
        }
    }

    fun stopDiscovery() {
        if (!_discovering.value) return
        if (hasScanPermission()) runCatching { adapter?.bluetoothLeScanner?.stopScan(discoveryCallback) }
        _discovering.value = false
    }

    fun pair(found: FoundScanner) {
        stopDiscovery()
        ScannerPrefs.remember(appContext, PairedScanner(found.address, found.name))
        scope.launch {
            closeGatt()
            _state.value = ScannerUiState(ScannerLinkState.DISCONNECTED, found.name)
            connectInternal(autoConnect = false)
        }
    }

    fun forget() {
        scope.launch {
            wantConnected = false
            closeGatt()
            ScannerPrefs.forget(appContext)
            _state.value = ScannerUiState(ScannerLinkState.NOT_PAIRED)
        }
    }

    // --- Connection ----------------------------------------------------------

    /** Connects to the remembered scanner if there is one (no-op if already connected). */
    fun connect() = scope.launch {
        if (gatt != null) return@launch
        connectInternal(autoConnect = false)
    }

    fun disconnect() = scope.launch {
        wantConnected = false
        closeGatt()
        val paired = ScannerPrefs.paired(appContext).value
        _state.update { it.copy(link = if (paired == null) ScannerLinkState.NOT_PAIRED else ScannerLinkState.DISCONNECTED) }
    }

    private fun connectInternal(autoConnect: Boolean) {
        val paired = ScannerPrefs.paired(appContext).value ?: return
        if (!hasConnectPermission()) { note("Allow Nearby devices to connect to the scanner."); return }
        val bt = adapter?.takeIf { it.isEnabled } ?: run { note("Bluetooth is off."); return }
        val device = runCatching { bt.getRemoteDevice(paired.address) }.getOrNull() ?: return
        wantConnected = true
        framer.reset()
        _state.update { it.copy(link = ScannerLinkState.CONNECTING, name = paired.name, message = null) }
        gatt = device.connectGatt(appContext, autoConnect, callback, BluetoothDevice.TRANSPORT_LE)
    }

    private fun closeGatt() {
        writerJob?.cancel()
        writerJob = null
        pendingWrite?.complete(false)
        // Chunks queued for the old link must never reach the next one: a
        // half-sent line would corrupt the first command after reconnecting.
        while (writes.tryReceive().isSuccess) Unit
        runCatching { gatt?.disconnect() }
        runCatching { gatt?.close() }
        gatt = null
    }

    private fun note(message: String) = _state.update { it.copy(message = message) }

    // --- Walk session ---------------------------------------------------------

    /**
     * Called by the walk service at start: rolls the scanner over to [name].
     * [sidecar] keeps every accepted seq for this walk; [resumed] is what it
     * held when the service was restarted mid-walk (then the scanner is asked
     * only for the seqs we don't have, never `start`).
     */
    fun beginWalk(name: String, sidecar: SeqSidecar? = null, resumed: Pair<SeqTracker, String?>? = null) = scope.launch {
        val linked = _state.value.link == ScannerLinkState.CONNECTED
        val cmds = session.beginWalk(name, resumed, linked)
        session.sidecar = sidecar
        if (linked) {
            sendAll(cmds)
            lastHandshakeAt = System.currentTimeMillis()
        } else if (gatt == null) {
            connectInternal(autoConnect = false)
        }
        minuteJob?.cancel()
        minuteJob = scope.launch {
            while (true) {
                delay(60_000L)
                if (_state.value.link == ScannerLinkState.CONNECTED) sendAll(session.onMinute())
            }
        }
    }

    fun endWalk() = scope.launch {
        if (session.walk != null) sendNow(ScannerCommand.Stop)
        session.endWalk()
        minuteJob?.cancel()
        minuteJob = null
    }

    /** `start` always goes with `time` and `settings` first (NOTES.md: settings carries units). */
    private fun sendAll(commands: List<ScannerCommand>) {
        for (c in commands) {
            if (c is ScannerCommand.Start) {
                sendNow(ScannerCommand.Time(System.currentTimeMillis()))
                sendNow(ScannerPrefs.eink(appContext).value.toCommand(UnitsPref.useMiles(appContext).value))
            }
            sendNow(c)
        }
    }

    /** Queues a command; dropped silently while disconnected (route/streets are re-sent on reconnect). */
    fun send(command: ScannerCommand) = scope.launch {
        when (command) {
            is ScannerCommand.Route -> lastRoute = command
            is ScannerCommand.Streets -> lastStreets = command
            else -> Unit
        }
        sendNow(command)
    }

    private fun sendNow(command: ScannerCommand) {
        if (_state.value.link != ScannerLinkState.CONNECTED) return
        val json = command.toJson()
        // Receivers drop lines over 64 KB; never send one (NOTES.md "Line size").
        if (json.toByteArray(Charsets.UTF_8).size > MAX_LINE_BYTES) return
        chunkMessage(json, payload).forEach { writes.trySend(it) }
    }

    private fun startWriter(g: BluetoothGatt) {
        writerJob?.cancel()
        writerJob = scope.launch {
            for (chunk in writes) {
                val ch = g.getService(ScannerUuids.SERVICE)?.getCharacteristic(ScannerUuids.COMMANDS) ?: continue
                val done = CompletableDeferred<Boolean>()
                pendingWrite = done
                val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeCharacteristic(ch, chunk, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothGatt.GATT_SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    run {
                        ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                        ch.value = chunk
                        g.writeCharacteristic(ch)
                    }
                }
                if (started) withTimeoutOrNull(WRITE_TIMEOUT_MS) { done.await() }
                pendingWrite = null
            }
        }
    }

    // --- GATT callbacks (posted onto the link thread, in order) ---------------

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            scope.launch {
                if (g != gatt) return@launch
                if (newState == BluetoothProfile.STATE_CONNECTED) {
                    if (!g.requestMtu(REQUESTED_MTU)) g.discoverServices()
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    closeGatt()
                    _state.update { it.copy(link = ScannerLinkState.DISCONNECTED) }
                    if (wantConnected && ScannerPrefs.paired(appContext).value != null) {
                        delay(RECONNECT_DELAY_MS)
                        if (gatt == null && wantConnected) connectInternal(autoConnect = true)
                    }
                }
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            scope.launch {
                if (status == BluetoothGatt.GATT_SUCCESS) payload = payloadForMtu(mtu)
                g.discoverServices()
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            scope.launch {
                val events = g.getService(ScannerUuids.SERVICE)?.getCharacteristic(ScannerUuids.EVENTS)
                if (events == null) {
                    note("That device isn't a WarWalker scanner (protocol v1).")
                    wantConnected = false
                    closeGatt()
                    _state.update { it.copy(link = ScannerLinkState.DISCONNECTED) }
                    return@launch
                }
                g.setCharacteristicNotification(events, true)
                val cccd = events.getDescriptor(ScannerUuids.CCCD) ?: run { readInfo(g); return@launch }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                } else {
                    @Suppress("DEPRECATION")
                    run {
                        cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                        g.writeDescriptor(cccd)
                    }
                }
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            // onConnected writes `time` first thing: the Pi sends 20-byte chunks
            // until the phone's first write reveals the negotiated MTU.
            scope.launch { readInfo(g) }
        }

        override fun onCharacteristicRead(g: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
            scope.launch { onInfo(g, value.takeIf { status == BluetoothGatt.GATT_SUCCESS }) }
        }

        @Deprecated("API < 33")
        @Suppress("DEPRECATION")
        override fun onCharacteristicRead(g: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            val value = ch.value?.copyOf()
            scope.launch { onInfo(g, value.takeIf { status == BluetoothGatt.GATT_SUCCESS }) }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray) {
            val copy = value.copyOf()
            scope.launch { onNotify(copy) }
        }

        @Deprecated("API < 33")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(g: BluetoothGatt, ch: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            val copy = ch.value?.copyOf() ?: return
            scope.launch { onNotify(copy) }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
            pendingWrite?.complete(status == BluetoothGatt.GATT_SUCCESS)
        }
    }

    private fun readInfo(g: BluetoothGatt) {
        val info = g.getService(ScannerUuids.SERVICE)?.getCharacteristic(ScannerUuids.INFO)
        if (info == null || !g.readCharacteristic(info)) onConnected(g, null)
    }

    private fun onInfo(g: BluetoothGatt, value: ByteArray?) {
        val hello = value?.toString(Charsets.UTF_8)?.trim()?.let(ScannerEventDecoder::decode) as? ScannerEvent.Hello
        onConnected(g, hello)
    }

    private fun onConnected(g: BluetoothGatt, hello: ScannerEvent.Hello?) {
        _state.update { it.copy(link = ScannerLinkState.CONNECTED, hello = hello ?: it.hello, message = null) }
        startWriter(g)
        sendNow(ScannerCommand.Time(System.currentTimeMillis()))
        sendNow(ScannerPrefs.eink(appContext).value.toCommand(UnitsPref.useMiles(appContext).value))
        sendAll(session.onConnected(hello?.session))
        lastHandshakeAt = System.currentTimeMillis()
        lastRoute?.let { sendNow(it) }
        lastStreets?.let { sendNow(it) }
    }

    private fun onNotify(bytes: ByteArray) {
        for (line in framer.feed(bytes)) {
            val event = ScannerEventDecoder.decode(line) ?: continue
            when (event) {
                is ScannerEvent.Hello -> _state.update { it.copy(hello = event) }
                is ScannerEvent.Status -> _state.update { it.copy(status = event, statusAtMillis = System.currentTimeMillis()) }
                else -> Unit
            }
            val outcome = session.onEvent(event)
            outcome.deliver?.let { e -> eventSink?.invoke(e) }
            sendAll(outcome.send)
            if (event is ScannerEvent.Hello && System.currentTimeMillis() - lastHandshakeAt > 5_000L) {
                // Arrives on (re)subscribe or after a scanner reboot.
                sendAll(session.onConnected(event.session))
                lastHandshakeAt = System.currentTimeMillis()
            }
        }
    }
}
