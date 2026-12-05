// Polls a Bluetti power station over BLE at a fixed period.

import BluettiCore
import CoreBluetooth
import Foundation

/// Runs async operations one after another (polls and output switches share one link).
@MainActor
final class SerialQueue {
    private var tail: Task<Void, Never>?

    func run<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            return try await operation()
        }
        tail = Task { @MainActor in _ = await task.result }
        return try await task.value
    }
}

@MainActor
final class StationMonitor {
    struct Options {
        var deviceID: UUID?
        var model: String?
        var interval: Double
        var keepConnected: Bool
    }

    var onReading: (Reading) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    /// A station was detected automatically: (id, model, name).
    var onFound: (UUID, String, String) -> Void = { _, _, _ in }

    private var options: Options
    private let central: BLECentral
    private let queue: SerialQueue
    private var link: BLELink?
    private var profile: DeviceProfile?
    private var loopTask: Task<Void, Never>?
    private var failures = 0
    private var wake = false
    private var stopped = false
    /// The sleep between polls; cancelled to wake the loop early.
    private var sleeper: Task<Void, Never>?
    /// Optional read groups (by start register) the station did not answer.
    private var skippedReads: Set<Int> = []
    /// A failed optional read may still get a late answer: reconnect after the poll.
    private var dropAfterPoll = false

    init(options: Options) {
        self.options = options
        central = BLECentral.shared
        queue = SerialQueue()
    }

    func start() {
        loopTask = Task { @MainActor [weak self] in await self?.loop() }
    }

    func stop() {
        stopped = true
        loopTask?.cancel()
        sleeper?.cancel()
        dropLink()
    }

    func refresh() {
        wake = true
        sleeper?.cancel()
    }

    private func loop() async {
        while !stopped && !Task.isCancelled {
            let started = Date()
            _ = try? await queue.run { [weak self] in await self?.poll() }
            let interval = max(2, options.interval) * Double(min(1 + failures, 6))
            let deadline = max(started.addingTimeInterval(interval), Date().addingTimeInterval(0.5))
            // One timer until the next poll (not a wake-up every 200 ms);
            // refresh() and stop() cancel it. A little tolerance lets macOS
            // batch the wake-up with others, which saves energy.
            let delay = deadline.timeIntervalSinceNow
            if !wake && !stopped && delay > 0 {
                let sleep = Task { _ = try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(250)) }
                sleeper = sleep
                await sleep.value
                sleeper = nil
            }
            wake = false
        }
    }

    private func dropLink() {
        link?.close()
        link = nil
    }

    private func connect() async throws {
        try await central.ready()
        var peripheral: CBPeripheral?
        var encrypted: Bool?
        if let id = options.deviceID {
            peripheral = central.knownPeripheral(id)
        }
        if peripheral == nil {
            let wanted = options.deviceID
            let found = try await central.scan(seconds: 12) { s in wanted == nil || s.id == wanted }
            guard let station = found.first(where: { wanted == nil || $0.id == wanted }) else {
                throw BLEError(wanted == nil ? "No Bluetti power station found nearby" : "Power station not found nearby")
            }
            if options.deviceID == nil || options.model == nil {
                options.deviceID = station.id
                options.model = station.model
                onFound(station.id, station.model, station.name)
            }
            peripheral = station.peripheral
            encrypted = station.encrypted
        }
        guard let peripheral, let model = options.model, let profile = DeviceProfile(model: model) else {
            throw BLEError("Unsupported model: \(options.model ?? "unknown")")
        }
        if self.profile?.model != profile.model { skippedReads = [] }
        self.profile = profile
        let link = BLELink(peripheral: peripheral, central: central, encrypted: encrypted)
        do {
            try await link.open()
        } catch {
            link.close()
            throw error
        }
        self.link = link
    }

    private func ensureLink() async throws {
        if link?.connected == true { return }
        dropLink()
        try await connect()
    }

    private func readNow() async throws -> Reading {
        guard let link, let profile else { throw BLEError("Not connected") }
        var values: [String: FieldValue] = [:]
        for group in profile.reads where !skippedReads.contains(group.addr) {
            let payload: [UInt8]
            if group.isOptional {
                do {
                    payload = try await link.request(.read(group.addr, count: group.count))
                } catch {
                    NSLog("Bluetti Monitor: skipping registers %d+: %@", group.addr, error.localizedDescription)
                    skippedReads.insert(group.addr)
                    dropAfterPoll = true
                    continue
                }
            } else {
                payload = try await link.request(.read(group.addr, count: group.count))
            }
            for f in group.fields {
                if let v = parseField(f, payload: payload, groupAddr: group.addr) { values[f.name] = v }
            }
        }
        var reading = Reading(profile: profile, values: values)
        if link.isEncrypted { reading.canSwitch = [] } // read-only for now
        return reading
    }

    private func poll() async {
        guard !stopped else { return }
        do {
            try await ensureLink()
            if stopped { dropLink(); return } // stopped while connecting
            let reading = try await readNow()
            failures = 0
            if !stopped { onReading(reading) }
        } catch {
            dropLink()
            failures += 1
            if !stopped { onError(error.localizedDescription) }
            return
        }
        if stopped || !options.keepConnected || dropAfterPoll { dropAfterPoll = false; dropLink() }
    }

    /// Switches an output; returns true once the station reports the new state.
    func setOutput(_ output: Output, on: Bool) async throws -> Bool {
        try await queue.run { [self] in
            do {
                let fresh = link?.connected != true
                try await ensureLink()
                // A link opened by saved identifier learns that the station is
                // encrypted only from its challenge: read first, so no plain
                // write reaches an encrypted station.
                if fresh { _ = try await readNow() }
                if link?.isEncrypted == true {
                    throw BLEError("Output switching is not supported on encrypted stations yet")
                }
                guard let field = profile?.switches[output], let link else {
                    throw BLEError("\(output.rawValue.uppercased()) output cannot be switched on this model")
                }
                _ = try await link.request(.write(field.addr, value: on ? 1 : 0))
                try await Task.sleep(for: .seconds(1))
                let reading = try await readNow()
                onReading(reading)
                if !options.keepConnected { dropLink() }
                return reading.isOn(output) == on
            } catch {
                dropLink()
                throw error
            }
        }
    }
}
