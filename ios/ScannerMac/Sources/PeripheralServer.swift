import Foundation
import CoreBluetooth

/// The Mac as a protocol v1 GATT peripheral: advertises the WarWalker service,
/// notifies events (newline JSON, chunked to each central's MTU), accepts
/// framed commands on the write characteristic, and serves `hello` on info.
final class PeripheralServer: NSObject, CBPeripheralManagerDelegate {
    private(set) var manager: CBPeripheralManager!
    private var events: CBMutableCharacteristic!
    private var commands: CBMutableCharacteristic!
    private var info: CBMutableCharacteristic!
    private var subscribers: [CBCentral] = []
    private var assemblers: [UUID: LineAssembler] = [:]
    private var queue: [Data] = []
    private let maxQueuedChunks = 20_000

    let localName: String
    var helloProvider: () -> HelloEvent = { HelloEvent(fw: "?", model: "mac-standin", bands: [], gps: false, compass: false, session: nil) }
    var onCommand: ((ScannerCommand) -> Void)?
    /// A phone subscribed to events (send it `hello`).
    var onSubscribe: (() -> Void)?
    var onStateChange: (() -> Void)?

    private(set) var stateText = "Starting Bluetooth"
    private(set) var advertising = false
    var subscriberCount: Int { subscribers.count }

    init(localName: String) {
        self.localName = localName
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    /// Notifies one event to every subscribed phone.
    func send(_ event: ScannerEvent) {
        guard !subscribers.isEmpty, let json = try? ProtocolJSON.encode(event) else { return }
        // Payload per notification = that central's ATT MTU - 3; use the smallest.
        let size = max(20, subscribers.map(\.maximumUpdateValueLength).min() ?? 20)
        queue.append(contentsOf: LineFraming.frame([json], maxChunk: size))
        if queue.count > maxQueuedChunks { queue.removeFirst(queue.count - maxQueuedChunks) }
        flush()
    }

    private func flush() {
        while let next = queue.first {
            guard manager.updateValue(next, for: events, onSubscribedCentrals: nil) else { return } // wait for isReady
            queue.removeFirst()
        }
    }

    private func setUpService() {
        let svc = CBMutableService(type: CBUUID(string: ScannerUUID.service), primary: true)
        events = CBMutableCharacteristic(type: CBUUID(string: ScannerUUID.events), properties: [.notify],
                                         value: nil, permissions: [.readable])
        commands = CBMutableCharacteristic(type: CBUUID(string: ScannerUUID.commands),
                                           properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
        info = CBMutableCharacteristic(type: CBUUID(string: ScannerUUID.info), properties: [.read],
                                       value: nil, permissions: [.readable])
        svc.characteristics = [events, commands, info]
        manager.removeAllServices()
        manager.add(svc)
    }

    // MARK: CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn: stateText = "Bluetooth on"; setUpService()
        case .poweredOff: stateText = "Bluetooth is off"; advertising = false
        case .unauthorized: stateText = "Bluetooth permission needed (System Settings > Privacy > Bluetooth)"
        case .unsupported: stateText = "This Mac can't act as a Bluetooth peripheral"
        default: stateText = "Bluetooth not ready"
        }
        onStateChange?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { stateText = "Couldn't add service: \(error.localizedDescription)"; onStateChange?(); return }
        peripheral.startAdvertising([
            CBAdvertisementDataLocalNameKey: localName,
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: ScannerUUID.service)],
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        advertising = error == nil
        stateText = error.map { "Advertising failed: \($0.localizedDescription)" } ?? "Advertising as \(localName)"
        onStateChange?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        guard c.uuid == events.uuid else { return }
        if !subscribers.contains(where: { $0.identifier == central.identifier }) { subscribers.append(central) }
        assemblers[central.identifier] = LineAssembler()
        onStateChange?()
        onSubscribe?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        subscribers.removeAll { $0.identifier == central.identifier }
        assemblers[central.identifier] = nil
        if subscribers.isEmpty { queue.removeAll() } // the phone asks for `replay` when it is back
        onStateChange?()
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flush()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == info.uuid, let data = try? ProtocolJSON.encode(helloProvider()) else {
            peripheral.respond(to: request, withResult: .requestNotSupported)
            return
        }
        guard request.offset <= data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = data.subdata(in: request.offset..<data.count)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests where r.characteristic.uuid == commands.uuid {
            guard let value = r.value else { continue }
            var a = assemblers[r.central.identifier] ?? LineAssembler()
            let lines = a.append(value)
            assemblers[r.central.identifier] = a
            for line in lines {
                if let cmd = try? ProtocolJSON.decodeCommand(line) { onCommand?(cmd) }
            }
        }
        if let first = requests.first { peripheral.respond(to: first, withResult: .success) }
    }
}
