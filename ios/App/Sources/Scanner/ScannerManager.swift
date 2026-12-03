import Foundation
import CoreBluetooth
import Observation

/// The phone's side of protocol v1: finds the WarWalker scanner, pairs once,
/// reconnects on its own (pending connects + CoreBluetooth state restoration,
/// `bluetooth-central` background mode), reassembles event notifications and
/// writes framed commands.
@Observable
final class ScannerManager: NSObject {
    static let shared = ScannerManager()
    static let restoreIdentifier = "com.warwalking.app.central"

    enum LinkState: Equatable {
        case unsupported, unauthorized, bluetoothOff
        /// Bluetooth on, no scanner paired.
        case idle
        /// Looking for scanners to pair.
        case searching
        /// Waiting for the paired scanner (connects as soon as it is in range).
        case connecting
        /// Link up, setting up characteristics.
        case connected
        /// Subscribed to events; commands can be sent.
        case ready

        var label: String {
            switch self {
            case .unsupported: return "Bluetooth not available"
            case .unauthorized: return "Bluetooth permission needed"
            case .bluetoothOff: return "Bluetooth is off"
            case .idle: return "No scanner paired"
            case .searching: return "Looking for scanners"
            case .connecting: return "Waiting for scanner"
            case .connected: return "Connecting"
            case .ready: return "Connected"
            }
        }
    }

    struct Discovered: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private(set) var state: LinkState = .unsupported
    private(set) var discovered: [Discovered] = []
    private(set) var hello: HelloEvent?
    private(set) var lastStatus: StatusEvent?
    private(set) var lastStatusAt: Date?
    private(set) var connectedName: String?
    private(set) var decodeErrors = 0

    /// Every decoded event, on the main queue.
    @ObservationIgnored var onEvent: ((ScannerEvent) -> Void)?
    /// Fired once per connection when events are subscribed and `hello` is known (nil if the read failed).
    @ObservationIgnored var onReady: ((HelloEvent?) -> Void)?
    @ObservationIgnored var onDisconnect: (() -> Void)?

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var eventsChar: CBCharacteristic?
    @ObservationIgnored private var commandsChar: CBCharacteristic?
    @ObservationIgnored private var infoChar: CBCharacteristic?
    @ObservationIgnored private var assembler = LineAssembler()
    @ObservationIgnored private var pendingWrites: [Data] = []
    @ObservationIgnored private var helloRead = false
    @ObservationIgnored private var notifying = false
    @ObservationIgnored private var readyFired = false
    @ObservationIgnored private let settings: AppSettings

    private let serviceUUID = CBUUID(string: ScannerUUID.service)
    private let eventsUUID = CBUUID(string: ScannerUUID.events)
    private let commandsUUID = CBUUID(string: ScannerUUID.commands)
    private let infoUUID = CBUUID(string: ScannerUUID.info)

    init(settings: AppSettings = .shared) {
        self.settings = settings
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    var isReady: Bool { state == .ready }
    var isPaired: Bool { settings.pairedScannerID != nil }

    /// True while status events keep arriving (sent every 2 s).
    var isStatusFresh: Bool {
        guard let t = lastStatusAt else { return false }
        return Date().timeIntervalSince(t) < 6
    }

    // MARK: Pairing

    func startSearching() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        state = .searching
        central.scanForPeripherals(withServices: [serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopSearching() {
        central.stopScan()
        if state == .searching { state = isPaired ? .connecting : .idle }
    }

    func pair(_ id: UUID) {
        central.stopScan()
        guard let p = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        if let old = peripheral, old.identifier != id { central.cancelPeripheralConnection(old) }
        settings.pairedScannerID = id
        settings.pairedScannerName = discovered.first(where: { $0.id == id })?.name ?? p.name
        connect(p)
    }

    func forget() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        settings.pairedScannerID = nil
        settings.pairedScannerName = nil
        resetLink()
        state = central.state == .poweredOn ? .idle : state
    }

    private func reconnectPaired() {
        guard let id = settings.pairedScannerID else { state = .idle; return }
        if let p = peripheral, p.identifier == id, p.state == .connected {
            didConnect(p)
            return
        }
        let connected = central.retrieveConnectedPeripherals(withServices: [serviceUUID])
        if let p = connected.first(where: { $0.identifier == id }) ?? central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(p)
        } else {
            state = .idle
        }
    }

    /// A pending connect never times out: iOS completes it whenever the scanner
    /// comes back in range, even with the app in the background.
    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        state = .connecting
        central.connect(p, options: nil)
    }

    private func resetLink() {
        eventsChar = nil; commandsChar = nil; infoChar = nil
        assembler.reset()
        pendingWrites.removeAll()
        helloRead = false; notifying = false; readyFired = false
        connectedName = nil
    }

    private func didConnect(_ p: CBPeripheral) {
        state = .connected
        connectedName = p.name ?? settings.pairedScannerName
        p.delegate = self
        p.discoverServices([serviceUUID])
    }

    private func fireReadyIfComplete() {
        guard notifying, helloRead, !readyFired else { return }
        readyFired = true
        state = .ready
        onReady?(hello)
    }

    // MARK: Commands

    /// Payload size for one write (ATT MTU - 3), never below the BLE minimum of 20.
    private var writeChunkSize: Int {
        max(20, peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20)
    }

    @discardableResult
    func send(_ command: ScannerCommand) -> Bool {
        send([command])
    }

    /// Sends several commands; short ones share a write.
    @discardableResult
    func send(_ commands: [ScannerCommand]) -> Bool {
        guard state == .ready, let p = peripheral, let c = commandsChar else { return false }
        let payloads = commands.compactMap { try? ProtocolJSON.encode($0) }
        let chunks = LineFraming.frame(payloads, maxChunk: writeChunkSize)
        if c.properties.contains(.writeWithoutResponse) {
            pendingWrites.append(contentsOf: chunks)
            flushWrites()
        } else {
            chunks.forEach { p.writeValue($0, for: c, type: .withResponse) }
        }
        return true
    }

    private func flushWrites() {
        guard let p = peripheral, let c = commandsChar else { return }
        while !pendingWrites.isEmpty && p.canSendWriteWithoutResponse {
            p.writeValue(pendingWrites.removeFirst(), for: c, type: .withoutResponse)
        }
    }

    // MARK: Events

    private func handleEventBytes(_ data: Data) {
        for line in assembler.append(data) {
            do {
                let event = try ProtocolJSON.decodeEvent(line)
                switch event {
                case .hello(let h): hello = h
                case .status(let s): lastStatus = s; lastStatusAt = Date()
                default: break
                }
                onEvent?(event)
            } catch {
                decodeErrors += 1
            }
        }
    }
}

extension ScannerManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: reconnectPaired()
        case .poweredOff: state = .bluetoothOff; resetLink()
        case .unauthorized: state = .unauthorized
        case .unsupported: state = .unsupported
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
        for p in restored where p.identifier == settings.pairedScannerID {
            peripheral = p
            p.delegate = self
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[p.identifier] = p
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? "WarWalker scanner"
        if let i = discovered.firstIndex(where: { $0.id == p.identifier }) {
            discovered[i].rssi = RSSI.intValue
            discovered[i].name = name
        } else {
            discovered.append(Discovered(id: p.identifier, name: name, rssi: RSSI.intValue))
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        resetLink()
        didConnect(p)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p.identifier == settings.pairedScannerID else { return }
        connect(p)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        let wasReady = readyFired
        resetLink()
        if wasReady { onDisconnect?() }
        if p.identifier == settings.pairedScannerID, central.state == .poweredOn {
            connect(p) // auto-reconnect
        } else if central.state == .poweredOn {
            state = .idle
        }
    }
}

extension ScannerManager: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == serviceUUID }) else { return }
        p.discoverCharacteristics([eventsUUID, commandsUUID, infoUUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case eventsUUID: eventsChar = c
            case commandsUUID: commandsChar = c
            case infoUUID: infoChar = c
            default: break
            }
        }
        if let info = infoChar { p.readValue(for: info) } else { helloRead = true }
        if let ev = eventsChar { p.setNotifyValue(true, for: ev) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == eventsUUID else { return }
        notifying = c.isNotifying && error == nil
        fireReadyIfComplete()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if c.uuid == infoUUID {
            // A failed read must not leave the previous connection's hello (its
            // session decides replay vs rollover): nil means "unknown, roll over".
            var fresh: HelloEvent?
            if error == nil, let data = c.value, !data.isEmpty {
                let trimmed = data.last == LineFraming.newline ? data.dropLast() : data[...]
                fresh = try? JSONDecoder().decode(HelloEvent.self, from: Data(trimmed))
            }
            hello = fresh
            helloRead = true
            fireReadyIfComplete()
        } else if c.uuid == eventsUUID, error == nil, let data = c.value {
            handleEventBytes(data)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        flushWrites()
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        resetLink()
        p.discoverServices([serviceUUID])
    }
}
