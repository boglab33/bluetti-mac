// CoreBluetooth access: scanning, connecting, and one Modbus-over-GATT link.
// Everything runs on the main actor; CoreBluetooth delivers its callbacks on
// the main queue.

import BluettiCore
import CoreBluetooth
import Foundation

struct BLEError: LocalizedError {
    let message: String
    /// A message written here, shown in the user's language.
    init(_ message: String.LocalizationValue) { self.message = String(localized: message) }
    /// A message from elsewhere (the system, a driver), shown as it is.
    init(text: String) { self.message = text }
    var errorDescription: String? { message }
}

/// Waits for one callback, with a timeout.
@MainActor
final class Waiter<T> {
    private var continuation: CheckedContinuation<T, Error>?
    private var timeout: Task<Void, Never>?

    func wait(timeout seconds: Double, message: String.LocalizationValue) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self?.fail(BLEError(message))
            }
        }
    }

    // The timeout is cancelled as soon as the answer is in, instead of
    // sleeping on for seconds after every request.
    func succeed(_ value: T) {
        timeout?.cancel()
        timeout = nil
        continuation?.resume(returning: value)
        continuation = nil
    }

    func fail(_ error: Error) {
        timeout?.cancel()
        timeout = nil
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

/// A power station seen in a scan.
struct FoundStation: Identifiable, Hashable {
    let id: UUID
    let name: String
    let model: String
    let encrypted: Bool?
    var rssi: Int
    let peripheral: CBPeripheral
    /// Another brand's station; nil for Bluetti.
    var detected: DetectedStation? = nil

    var brand: Brand { detected?.brand ?? .bluetti }

    static func == (a: FoundStation, b: FoundStation) -> Bool {
        a.id == b.id && a.name == b.name && a.rssi == b.rssi && a.detected == b.detected
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor
final class BLECentral: NSObject, CBCentralManagerDelegate {
    static let shared = BLECentral()

    private var manager: CBCentralManager!
    private var stateWaiters: [Waiter<Void>] = []
    private var scanHandlers: [UUID: (FoundStation) -> Void] = [:]
    private var connectWaiters: [UUID: Waiter<Void>] = [:]
    private var disconnectHandlers: [UUID: (Error?) -> Void] = [:]

    override init() {
        super.init()
        manager = CBCentralManager(delegate: self, queue: .main)
    }

    /// Waits until Bluetooth is on, or throws why it is not.
    func ready() async throws {
        for _ in 0..<2 {
            switch manager.state {
            case .poweredOn: return
            case .poweredOff: throw BLEError("Bluetooth is off")
            case .unauthorized:
                throw BLEError("No Bluetooth permission. Allow Bluetti Monitor in System Settings → Privacy & Security → Bluetooth.")
            case .unsupported: throw BLEError("This Mac has no Bluetooth LE")
            default:
                let waiter = Waiter<Void>()
                stateWaiters.append(waiter)
                try? await waiter.wait(timeout: 5, message: "Bluetooth not ready")
            }
        }
        if manager.state != .poweredOn { throw BLEError("Bluetooth not ready") }
    }

    /// Scans for `seconds`, or until `stop` returns true for a station.
    func scan(seconds: Double, stop: @escaping (FoundStation) -> Bool = { _ in false }) async throws -> [FoundStation] {
        try await ready()
        var found: [UUID: FoundStation] = [:]
        let token = UUID()
        var done = false
        scanHandlers[token] = { station in
            found[station.id] = station
            if stop(station) { done = true }
        }
        updateScanning()
        let deadline = Date().addingTimeInterval(seconds)
        while !done && Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        scanHandlers[token] = nil
        updateScanning()
        return found.values.sorted { $0.rssi > $1.rssi }
    }

    private func updateScanning() {
        if scanHandlers.isEmpty {
            if manager.isScanning { manager.stopScan() }
        } else if !manager.isScanning {
            manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    /// A station seen before, without scanning.
    func knownPeripheral(_ id: UUID) -> CBPeripheral? {
        manager.retrievePeripherals(withIdentifiers: [id]).first
    }

    func connect(_ peripheral: CBPeripheral, onDisconnect: @escaping (Error?) -> Void) async throws {
        let id = peripheral.identifier
        let waiter = Waiter<Void>()
        connectWaiters[id] = waiter
        manager.connect(peripheral)
        do {
            try await waiter.wait(timeout: 20, message: "Cannot connect: the power station did not answer")
        } catch {
            connectWaiters[id] = nil
            manager.cancelPeripheralConnection(peripheral)
            throw error
        }
        connectWaiters[id] = nil
        disconnectHandlers[id] = onDisconnect
    }

    func disconnect(_ peripheral: CBPeripheral) {
        disconnectHandlers[peripheral.identifier] = nil
        manager.cancelPeripheralConnection(peripheral)
    }

    // MARK: CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            let waiters = stateWaiters
            stateWaiters = []
            waiters.forEach { $0.succeed(()) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data).map { [UInt8]($0) }
        let station: FoundStation
        if let name, let model = modelFromName(name) {
            station = FoundStation(id: peripheral.identifier, name: name, model: model,
                                   encrypted: isEncrypted(manufacturerData: manufacturer),
                                   rssi: RSSI.intValue, peripheral: peripheral)
        } else {
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
            let serviceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:])
            let ad = Advertisement(name: name, manufacturerData: manufacturer, serviceUUIDs: services,
                                   serviceData: Dictionary(uniqueKeysWithValues: serviceData.map { ($0.key.uuidString, [UInt8]($0.value)) }))
            guard let detected = detectStation(ad) else { return }
            station = FoundStation(id: peripheral.identifier, name: name ?? "\(detected.brand.displayName) \(detected.model)",
                                   model: detected.model, encrypted: nil, rssi: RSSI.intValue, peripheral: peripheral,
                                   detected: detected)
        }
        MainActor.assumeIsolated {
            scanHandlers.values.forEach { $0(station) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connectWaiters[peripheral.identifier]?.succeed(())
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            connectWaiters[peripheral.identifier]?.fail(BLEError("Cannot connect: \(error?.localizedDescription ?? "unknown error")"))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let handler = disconnectHandlers.removeValue(forKey: peripheral.identifier)
            handler?(error)
        }
    }
}

/// The station started the key exchange while a plain request was in flight.
private struct KeyExchangeStarted: Error {}

/// One GATT connection to a Bluetti power station.
@MainActor
final class BLELink: NSObject, CBPeripheralDelegate {
    let peripheral: CBPeripheral
    private let central: BLECentral
    private let encrypted: Bool?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private let setup = Waiter<Void>()
    private var response: Waiter<[UInt8]>?
    private var command: Command?
    private var buffer: [UInt8] = []
    private(set) var connected = false
    /// Set when the station uses BLE encryption (from the scan marker or its key-exchange challenge).
    private var session: EncryptedSession?
    private var handshakeWaiters: [Waiter<Void>] = []
    /// Why the key exchange failed, so a later wait fails at once instead of timing out.
    private var handshakeFailure: Error?

    var isEncrypted: Bool { session != nil }

    /// `encrypted`: the scan's manufacturer-data marker, nil if unknown.
    init(peripheral: CBPeripheral, central: BLECentral, encrypted: Bool? = nil) {
        self.peripheral = peripheral
        self.central = central
        self.encrypted = encrypted
    }

    func open() async throws {
        peripheral.delegate = self
        try await central.connect(peripheral) { [weak self] _ in
            self?.lost(BLEError("Connection lost"))
        }
        if encrypted == true { session = EncryptedSession() }
        peripheral.discoverServices([CBUUID(string: BluettiUUID.service)])
        try await setup.wait(timeout: 15, message: "Not a Bluetti device (GATT service missing)")
        if session != nil { try await waitForHandshake() }
        connected = true
    }

    /// Sends a Modbus command and returns the response payload.
    func request(_ cmd: Command, timeout: Double = 5) async throws -> [UInt8] {
        guard connected, writeChar != nil else { throw BLEError("Not connected") }
        guard response == nil else { throw BLEError("Request already in flight") }
        if session != nil {
            try refuseWrite(cmd)
            try await waitForHandshake()
        }
        do {
            return try await exchange(cmd, timeout: timeout)
        } catch is KeyExchangeStarted {
            // The plain request went out just before the station started the
            // key exchange: send it again, encrypted.
            try refuseWrite(cmd)
            try await waitForHandshake()
            return try await exchange(cmd, timeout: timeout)
        }
    }

    private func refuseWrite(_ cmd: Command) throws {
        if cmd.function == Command.write { throw BLEError("Encrypted stations are read-only in this version") }
    }

    private func exchange(_ cmd: Command, timeout: Double) async throws -> [UInt8] {
        guard connected else { throw BLEError("Not connected") }
        guard response == nil else { throw BLEError("Request already in flight") }
        let bytes = try session.map { try $0.encrypt(cmd.bytes) } ?? cmd.bytes
        let waiter = Waiter<[UInt8]>()
        response = waiter
        command = cmd
        buffer = []
        defer {
            response = nil
            command = nil
        }
        try send(bytes)
        return try await waiter.wait(timeout: timeout, message: "No response from the power station")
    }

    private func send(_ bytes: [UInt8]) throws {
        guard let writeChar else { throw BLEError("Not connected") }
        let type: CBCharacteristicWriteType = writeChar.properties.contains(.write) ? .withResponse : .withoutResponse
        if type == .withoutResponse && bytes.count > peripheral.maximumWriteValueLength(for: .withoutResponse) {
            throw BLEError("Message too long for this Bluetooth link")
        }
        peripheral.writeValue(Data(bytes), for: writeChar, type: type)
    }

    private func waitForHandshake() async throws {
        if session?.isReady == true { return }
        if let handshakeFailure { throw handshakeFailure }
        let waiter = Waiter<Void>()
        handshakeWaiters.append(waiter)
        defer { handshakeWaiters.removeAll { $0 === waiter } }
        // Fails if the station needs BLUETTI's authorisation or another app holds the station.
        try await waiter.wait(timeout: 15, message: "Encryption handshake did not finish")
    }

    private func failHandshake(_ error: Error) {
        handshakeFailure = error
        let waiters = handshakeWaiters
        handshakeWaiters = []
        waiters.forEach { $0.fail(error) }
    }

    func close() {
        let wasConnected = connected
        lost(BLEError("Closed"))
        if wasConnected, let notifyChar, peripheral.state == .connected {
            peripheral.setNotifyValue(false, for: notifyChar)
        }
        central.disconnect(peripheral)
    }

    private func lost(_ error: Error) {
        connected = false
        setup.fail(error)
        response?.fail(error)
        failHandshake(error)
    }

    private func received(_ data: [UInt8]) {
        let partialReply = command != nil && !buffer.isEmpty
        if session == nil && encrypted != false
            && EncryptedSession.isChallenge(data, afterPartialReply: partialReply) {
            session = EncryptedSession()
            NSLog("Bluetti Monitor: station uses BLE encryption, starting key exchange")
            response?.fail(KeyExchangeStarted())
        }
        guard session != nil else {
            deliver(data)
            return
        }
        do {
            for event in try session!.receive(data) {
                switch event {
                case .send(let bytes):
                    try send(bytes)
                case .ready:
                    let waiters = handshakeWaiters
                    handshakeWaiters = []
                    waiters.forEach { $0.succeed(()) }
                case .message(let payload):
                    deliver(payload)
                }
            }
        } catch {
            NSLog("Bluetti Monitor: encryption error: %@", String(describing: error))
            let failure = BLEError("Encryption handshake failed: \(error.localizedDescription)")
            failHandshake(failure)
            response?.fail(failure)
            connected = false
        }
    }

    /// Collects a Modbus response from (decrypted) notifications.
    private func deliver(_ data: [UInt8]) {
        guard let command, let response else { return }
        buffer += data
        let size = command.expectedSize(buffer)
        guard buffer.count >= size else { return }
        do {
            response.succeed(try command.payload(of: Array(buffer.prefix(size))))
        } catch {
            response.fail(error)
        }
    }

    // MARK: CBPeripheralDelegate

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: BluettiUUID.service) }) else {
                setup.fail(BLEError("Not a Bluetti device (GATT service missing)"))
                return
            }
            peripheral.discoverCharacteristics([CBUUID(string: BluettiUUID.notify), CBUUID(string: BluettiUUID.write)], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] {
                if c.uuid == CBUUID(string: BluettiUUID.notify) { notifyChar = c }
                if c.uuid == CBUUID(string: BluettiUUID.write) { writeChar = c }
            }
            guard let notifyChar, writeChar != nil else {
                setup.fail(BLEError("Not a Bluetti device (characteristics missing)"))
                return
            }
            peripheral.setNotifyValue(true, for: notifyChar)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                setup.fail(BLEError("Cannot subscribe: \(error.localizedDescription)"))
            } else if characteristic.isNotifying {
                setup.succeed(())
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        let bytes = [UInt8](value)
        MainActor.assumeIsolated { received(bytes) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            response?.fail(BLEError("Write failed: \(message)"))
            failHandshake(BLEError("Write failed: \(message)"))
        }
    }
}
