// One GATT connection to another brand's power station, driven by its
// `StationDriver` (BluettiCore/Brands.swift): the link connects, subscribes
// and moves bytes; the driver does the protocol.

import BluettiCore
import CoreBluetooth
import Foundation

@MainActor
final class DriverLink: NSObject, CBPeripheralDelegate {
    let peripheral: CBPeripheral
    private let central: BLECentral
    private let driver: any StationDriver
    private let layouts: [GattLayout]
    private var layout: GattLayout?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    /// Services still being searched when the layout's own service is missing.
    private var searching = 0
    private let setup = Waiter<Void>()
    private var started: Waiter<Void>?
    private var firstReading: [Waiter<Void>] = []
    private(set) var connected = false
    /// The newest full state the driver reported.
    private(set) var latest: Reading?
    /// When the station last sent anything: some brands only send on change.
    private(set) var lastHeard: Date?
    /// The station's refusal (wrong key...), shown instead of a generic error.
    private(set) var failure: String?

    init(peripheral: CBPeripheral, central: BLECentral, driver: any StationDriver) {
        self.peripheral = peripheral
        self.central = central
        self.driver = driver
        layouts = type(of: driver).gatt
    }

    func open() async throws {
        peripheral.delegate = self
        try await central.connect(peripheral) { [weak self] _ in
            self?.lost(BLEError("Connection lost"))
        }
        // All services: some brands' characteristics are known but their service is not.
        peripheral.discoverServices(nil)
        try await setup.wait(timeout: 15, message: "The station's Bluetooth service is missing")
        // The handshake: done when the driver says so or sends the first values.
        let waiter = Waiter<Void>()
        started = waiter
        connected = true
        handle { try driver.start(now: Date()) }
        do {
            try await waiter.wait(timeout: 30, message: "The power station did not answer the handshake")
        } catch {
            connected = false
            throw failure.map { BLEError(text: $0) } ?? error
        }
        started = nil
    }

    func poll() {
        handle { driver.poll(now: Date()) }
    }

    /// Waits up to `seconds` for the first values after connecting.
    func waitForReading(seconds: Double) async throws {
        if latest != nil { return }
        let waiter = Waiter<Void>()
        firstReading.append(waiter)
        defer { firstReading.removeAll { $0 === waiter } }
        try await waiter.wait(timeout: seconds, message: "No data from the power station")
    }

    func setOutput(_ output: Output, on: Bool) throws {
        guard connected else { throw BLEError("Not connected") }
        let events = try driver.setOutput(output, on: on, now: Date())
        handle { events }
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
        started?.fail(error)
        let waiters = firstReading
        firstReading = []
        waiters.forEach { $0.fail(error) }
    }

    private func handle(_ produce: () throws -> [DriverEvent]) {
        let events: [DriverEvent]
        do {
            events = try produce()
        } catch {
            fail(error.localizedDescription)
            return
        }
        for event in events {
            switch event {
            case .send(let bytes, let withResponse):
                write(bytes, withResponse: withResponse)
            case .ready:
                started?.succeed(())
            case .reading(let reading):
                latest = reading
                started?.succeed(())
                let waiters = firstReading
                firstReading = []
                waiters.forEach { $0.succeed(()) }
            case .failed(let text):
                fail(text)
            }
        }
    }

    private func fail(_ text: String) {
        NSLog("Bluetti Monitor: %@: %@", type(of: driver).brand.displayName, text)
        failure = text
        lost(BLEError(text: text))
    }

    private func write(_ bytes: [UInt8], withResponse: Bool) {
        guard let writeChar, peripheral.state == .connected else { return }
        var type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
        // Use what the characteristic offers when it offers only one kind.
        if type == .withResponse && !writeChar.properties.contains(.write) { type = .withoutResponse }
        if type == .withoutResponse && !writeChar.properties.contains(.writeWithoutResponse) { type = .withResponse }
        let limit = max(20, peripheral.maximumWriteValueLength(for: type))
        var start = 0
        while start < bytes.count {
            let end = min(bytes.count, start + limit)
            peripheral.writeValue(Data(bytes[start..<end]), for: writeChar, type: type)
            start = end
        }
    }

    // MARK: CBPeripheralDelegate

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            let services = peripheral.services ?? []
            if let (layout, service) = layouts.lazy.compactMap({ l in
                services.first { $0.uuid == CBUUID(string: l.service) }.map { (l, $0) }
            }).first {
                self.layout = layout
                peripheral.discoverCharacteristics([CBUUID(string: layout.notify), CBUUID(string: layout.write)], for: service)
                return
            }
            // Look for the characteristics in every service.
            guard !services.isEmpty else {
                setup.fail(BLEError("The station's Bluetooth service is missing"))
                return
            }
            searching = services.count
            for service in services { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if let layout {
                for c in service.characteristics ?? [] {
                    if c.uuid == CBUUID(string: layout.notify) { notifyChar = c }
                    if c.uuid == CBUUID(string: layout.write) { writeChar = c }
                }
            } else {
                // Searching every service: the first layout whose two characteristics turn up.
                searching -= 1
                let all = (peripheral.services ?? []).flatMap { $0.characteristics ?? [] }
                for l in layouts {
                    if let n = all.first(where: { $0.uuid == CBUUID(string: l.notify) }),
                       let w = all.first(where: { $0.uuid == CBUUID(string: l.write) }) {
                        layout = l
                        notifyChar = n
                        writeChar = w
                        break
                    }
                }
                if layout == nil && searching > 0 { return }
            }
            guard let notifyChar, writeChar != nil else {
                setup.fail(BLEError("The station's Bluetooth characteristics are missing"))
                return
            }
            guard !notifyChar.isNotifying else { return }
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
        MainActor.assumeIsolated {
            guard connected else { return }
            lastHeard = Date()
            handle { try driver.receive(bytes, now: Date()) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        let message = error.localizedDescription
        MainActor.assumeIsolated { fail(String(localized: "Write failed: \(message)")) }
    }
}
