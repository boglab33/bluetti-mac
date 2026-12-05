// Power stations of other brands, spoken to directly over Bluetooth LE.
//
// Bluetti keeps its own path (Protocol.swift, Encryption.swift and the app's
// BLELink). Every other brand is a `StationDriver`: a state machine with no
// I/O of its own. The app connects, subscribes to the notify characteristic,
// writes what the driver returns and feeds it every notification.

import Foundation

public enum Brand: String, CaseIterable, Codable, Sendable {
    case bluetti, ecoflow, anker, fossibot, allpowers, dji, jackery

    public var displayName: String {
        switch self {
        case .bluetti: "Bluetti"
        case .ecoflow: "EcoFlow"
        case .anker: "Anker SOLIX"
        case .fossibot: "FOSSiBOT"
        case .allpowers: "ALLPOWERS"
        case .dji: "DJI Power"
        case .jackery: "Jackery"
        }
    }
}

/// What a scan saw. Manufacturer data includes the 2-byte company ID first
/// (little-endian), as CoreBluetooth reports it.
public struct Advertisement: Sendable, Equatable {
    public var name: String?
    public var manufacturerData: [UInt8]?
    /// Advertised service UUIDs, upper-case, as CBUUID.uuidString prints them ("FF09", "0000BDEE-…").
    public var serviceUUIDs: [String]
    /// Service data by service UUID (same spelling as `serviceUUIDs`).
    public var serviceData: [String: [UInt8]]

    public init(name: String? = nil, manufacturerData: [UInt8]? = nil, serviceUUIDs: [String] = [],
                serviceData: [String: [UInt8]] = [:]) {
        self.name = name
        self.manufacturerData = manufacturerData
        self.serviceUUIDs = serviceUUIDs
        self.serviceData = serviceData
    }
}

/// A secret some brands need for every connection, entered once in settings.
public enum SecretKind: String, Codable, Sendable {
    /// EcoFlow account user ID (a number), or found by signing in once.
    case ecoflowUserID
    /// DJI 32-character pair key from the DJI Home account.
    case djiPairKey
    /// Jackery per-device Bluetooth key, when it cannot be derived from the advertisement.
    case jackeryKey

    /// Jackery usually works with a key derived from the advertisement.
    public var isRequired: Bool { self != .jackeryKey }

    public var label: String {
        switch self {
        case .ecoflowUserID: loc("EcoFlow user ID")
        case .djiPairKey: loc("DJI pair key")
        case .jackeryKey: loc("Jackery Bluetooth key")
        }
    }
}

/// A station recognised in a scan, enough to make its driver later.
public struct DetectedStation: Sendable, Equatable, Codable {
    public var brand: Brand
    /// Model shown to the user and used for the capacity table, e.g. "River 3", "C1000".
    public var model: String
    public var serial: String?
    /// Driver-specific facts from the advertisement (e.g. EcoFlow "encryptType": "7").
    public var info: [String: String]
    /// The secret this station needs, if any.
    public var secret: SecretKind?

    public init(brand: Brand, model: String, serial: String? = nil, info: [String: String] = [:], secret: SecretKind? = nil) {
        self.brand = brand
        self.model = model
        self.serial = serial
        self.info = info
        self.secret = secret
    }
}

/// GATT characteristics to use. The first layout whose service exists wins.
public struct GattLayout: Sendable, Equatable {
    public var service: String
    public var notify: String
    public var write: String

    public init(service: String, notify: String, write: String) {
        self.service = service
        self.notify = notify
        self.write = write
    }
}

public enum DriverEvent: Equatable, Sendable {
    /// Write these bytes (one GATT write; the app splits nothing).
    case send([UInt8], withResponse: Bool)
    /// The handshake is done; readings and commands can follow.
    case ready
    /// New values. Drivers that get partial updates keep their state and emit the whole reading.
    case reading(Reading)
    /// The station refused us (wrong key, needs pairing...). The app shows the text and disconnects.
    case failed(String)
}

public struct DriverError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One connection's worth of protocol state for one brand.
public protocol StationDriver: AnyObject {
    static var brand: Brand { get }
    /// Recognises this brand's stations in a scan.
    static func detect(_ ad: Advertisement) -> DetectedStation?
    /// Usable battery capacity in Wh by `DetectedStation.model`, for the time estimate.
    static var capacities: [String: Double] { get }
    /// GATT layouts to try, in order.
    static var gatt: [GattLayout] { get }

    /// `secret` is the user's entry for `station.secret`, nil if none is needed or given.
    init(station: DetectedStation, secret: String?) throws

    /// After subscribing to notifications: the first writes (handshake or first request).
    func start(now: Date) throws -> [DriverEvent]
    /// Every notification, as received (frames may be split or joined).
    func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent]
    /// Called on the app's poll timer. Brands that push data return [].
    func poll(now: Date) -> [DriverEvent]
    /// Switches an output. Throws if the model cannot.
    func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent]
}

/// All brands but Bluetti, in the order scans try them.
public let stationDrivers: [any StationDriver.Type] = [
    EcoFlowDriver.self, AnkerDriver.self, FossibotDriver.self, AllpowersDriver.self, DJIDriver.self, JackeryDriver.self,
]

public func driverType(for brand: Brand) -> (any StationDriver.Type)? {
    stationDrivers.first { $0.brand == brand }
}

/// The first brand that recognises the advertisement.
public func detectStation(_ ad: Advertisement) -> DetectedStation? {
    for d in stationDrivers {
        if let s = d.detect(ad) { return s }
    }
    return nil
}

/// Capacity of any supported model (Bluetti or another brand) in Wh.
public func batteryCapacity(_ model: String) -> Double? {
    if let c = capacityWh[model] { return c }
    for d in stationDrivers {
        if let c = d.capacities[model] { return c }
    }
    return nil
}
