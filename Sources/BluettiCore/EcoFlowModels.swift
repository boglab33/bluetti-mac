// EcoFlow models (by serial-number prefix) and the decoders that turn their
// telemetry into a Reading: gen3 protobuf DisplayPropertyUpload, and the gen2
// packed little-endian heartbeat structs (PD / EMS / INV / MPPT / BMS).
//
// Ported from rabits/ha-ef-ble (https://github.com/rabits/ha-ef-ble),
// custom_components/ef_ble/eflib/devices/*.py, eflib/model/*.py and
// proto/{pr705,pd335_sys,mr521}.proto, Apache License 2.0,
// Copyright (c) rabits and the ha-ef-ble contributors. Modified: rewritten in
// Swift, reduced to the values the menu shows; struct offsets computed from the
// Python struct formats.

import Foundation

/// Protocol families: which telemetry format and which commands a model uses.
enum EcoFlowFamily: Equatable {
    /// River 2 / 2 Max / 2 Pro: gen2 structs, AC state in the MPPT heartbeat.
    case river2
    /// Delta 2, Delta 2 Black, Delta 3 1500.
    case delta2
    /// Delta 2 Max: different PD/MPPT layouts, AC commands to the inverter (0x04).
    case delta2Max
    /// Delta Pro (first generation): must be woken up and polled.
    case deltaPro
    /// River 3 family: protobuf.
    case river3
    /// Delta 3 family: protobuf.
    case delta3
    /// Delta Pro 3: protobuf with separate high- and low-voltage AC outputs.
    case deltaPro3

    var isGen3: Bool { self == .river3 || self == .delta3 || self == .deltaPro3 }
    /// Version of the auth and command packets.
    var packetVersion: UInt8 { isGen3 ? 3 : 2 }
    /// Where auth packets go (the Delta Pro answers on 0x32).
    var authAddress: UInt8 { self == .deltaPro ? 0x32 : 0x35 }
}

struct EcoFlowModel: Equatable {
    var name: String
    var family: EcoFlowFamily
    var prefixes: [String]
    /// Usable capacity in Wh (for the app's own estimate when the station sends no time).
    var capacity: Double
    /// Whether the station XORs telemetry payloads with seq[0].
    var xorPayload: Bool
    var has12VSwitch: Bool
    var hasUSBSwitch: Bool
    /// A second AC outlet group with its own switch (Delta 3 Max Plus / Ultra Plus).
    var hasSecondAC: Bool = false

    var canSwitchDC: Bool { has12VSwitch || hasUSBSwitch }

    static let all: [EcoFlowModel] = [
        .init(name: "River 2", family: .river2, prefixes: ["R601", "R603"], capacity: 256, xorPayload: false, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "River 2 Max", family: .river2, prefixes: ["R611", "R613"], capacity: 512, xorPayload: false, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "River 2 Pro", family: .river2, prefixes: ["R621", "R623"], capacity: 768, xorPayload: false, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "Delta 2", family: .delta2, prefixes: ["R331", "R335"], capacity: 1024, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 2 Black", family: .delta2, prefixes: ["R701"], capacity: 1024, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 3 1500", family: .delta2, prefixes: ["D361", "D365"], capacity: 1536, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 2 Max", family: .delta2Max, prefixes: ["R351", "R354"], capacity: 2048, xorPayload: false, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta Pro", family: .deltaPro, prefixes: ["DCA", "DCK", "DCE", "DCC", "DCU", "DCT", "DCG", "DCS", "DCF", "DCJ", "Z1", "R511"],
              capacity: 3600, xorPayload: true, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "River 3", family: .river3, prefixes: ["R651", "R653"], capacity: 245, xorPayload: true, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "River 3 UPS", family: .river3, prefixes: ["R654", "R655"], capacity: 245, xorPayload: true, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "River 3 Plus", family: .river3, prefixes: ["R631", "R634", "R635"], capacity: 286, xorPayload: true, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "Delta 3", family: .delta3, prefixes: ["P231"], capacity: 1024, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 3 Classic", family: .delta3, prefixes: ["P321", "P322"], capacity: 1024, xorPayload: true, has12VSwitch: true, hasUSBSwitch: false),
        .init(name: "Delta 3 Plus", family: .delta3, prefixes: ["P351"], capacity: 1024, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 3 Max", family: .delta3, prefixes: ["D3N1"], capacity: 2048, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 3 Max Plus", family: .delta3, prefixes: ["D3M1"], capacity: 2048, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true, hasSecondAC: true),
        .init(name: "Delta 3 Ultra", family: .delta3, prefixes: ["D751"], capacity: 3072, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
        .init(name: "Delta 3 Ultra Plus", family: .delta3, prefixes: ["D511"], capacity: 3072, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true, hasSecondAC: true),
        .init(name: "Delta 3 1000 Air", family: .delta3, prefixes: ["PR11", "PR12"], capacity: 960, xorPayload: true, has12VSwitch: false, hasUSBSwitch: false),
        .init(name: "Delta 3 2000 Air", family: .delta3, prefixes: ["PR21"], capacity: 1920, xorPayload: true, has12VSwitch: false, hasUSBSwitch: false),
        .init(name: "Delta Pro 3", family: .deltaPro3, prefixes: ["MR51", "MR54"], capacity: 4096, xorPayload: true, has12VSwitch: true, hasUSBSwitch: true),
    ]

    /// The model whose prefix matches the serial (4-, then 3-, then 2-character prefixes, as the Delta Pro needs).
    static func forSerial(_ serial: String) -> EcoFlowModel? {
        for n in [4, 3, 2] {
            let p = String(serial.prefix(n))
            if let m = all.first(where: { $0.prefixes.contains(p) }) { return m }
        }
        return nil
    }

    static func named(_ name: String) -> EcoFlowModel? { all.first { $0.name == name } }
}

// MARK: - Gen3 protobuf fields (identical numbers in pr705, pd335_sys and mr521)

enum EcoFlowField {
    static let powInSum = 3, powOutSum = 4
    static let qcUSB1 = 9, qcUSB2 = 10, typeC1 = 11, typeC2 = 12, typeC3 = 100
    static let flowUSB = 13, flow12V = 33
    static let pvHigh = 35, pvLow = 36, out12V = 37
    static let flowACHigh = 48, flowACLow = 49
    static let acIn = 54, acOutHigh = 55, acOutLow = 56, acOutTT30 = 57
    static let pv2 = 70, battery = 158
    static let pv = 361, flowAC = 367, acOut = 368, flowAC2 = 971
    static let soc = 262, dischargeMinutes = 268, chargeMinutes = 269

    // ConfigWrite
    static let cfgHighACOut = 15, cfgLowACOut = 16, cfg12VOut = 18, cfgUSB = 19
    static let cfgACOut = 76, cfgAC2Out = 377
}

/// Decoded state of a station. Partial updates are merged in, so it always holds
/// the latest of every value seen.
struct EcoFlowState {
    let model: EcoFlowModel
    /// Gen3: latest value of every top-level protobuf scalar.
    var fields: [Int: Double] = [:]
    /// Gen2: latest heartbeat payload of each kind.
    var pd: [UInt8] = [], ems: [UInt8] = [], inv: [UInt8] = [], mppt: [UInt8] = [], bms: [UInt8] = []

    init(model: EcoFlowModel) { self.model = model }

    mutating func merge(protobuf payload: [UInt8]) {
        fields.merge(EcoFlowProtobuf.scalars(payload)) { _, new in new }
    }

    /// Overlays a heartbeat on the stored one: a shorter (older firmware) payload
    /// updates its own fields and leaves the rest as they were.
    static func overlay(_ old: [UInt8], _ new: [UInt8]) -> [UInt8] {
        new.count >= old.count ? new : new + old.dropFirst(new.count)
    }

    // MARK: Reading

    func reading(updated: Date) -> Reading {
        var r = model.family.isGen3 ? gen3Reading() : gen2Reading()
        r.brand = .ecoflow
        r.model = model.name
        r.updated = updated
        var switches: Set<Output> = [.ac]
        if model.canSwitchDC { switches.insert(.dc) }
        r.canSwitch = switches
        if let soc = r.soc { r.soc = (soc * 100).rounded() / 100 }
        return r
    }

    private func f(_ n: Int) -> Double? { fields[n] }

    /// Output powers are reported negative (ha-ef-ble's `out_power` negates them).
    private func out(_ n: Int) -> Double? { f(n).map { max(0, -$0) } }

    /// `flow_info_*`: on when the low two bits are 2 or 3 (as the EcoFlow app checks).
    private func flowOn(_ n: Int) -> Bool? { f(n).map { [2, 3].contains(Int($0) & 3) } }

    private func gen3Reading() -> Reading {
        let F = EcoFlowField.self
        var r = Reading(model: model.name)
        r.soc = f(F.soc)
        r.acIn = f(F.acIn).map { max(0, $0) }
        switch model.family {
        case .deltaPro3:
            r.acOut = sum(out(F.acOutHigh), out(F.acOutLow), out(F.acOutTT30))
            r.dcIn = sum(f(F.pvHigh), f(F.pvLow)).map { max(0, $0) }
            r.acOn = any(flowOn(F.flowACHigh), flowOn(F.flowACLow))
        default:
            r.acOut = out(F.acOut)
            r.dcIn = sum(f(F.pv), model.family == .delta3 ? f(F.pv2) : nil).map { max(0, $0) }
            r.acOn = any(flowOn(F.flowAC), model.hasSecondAC ? flowOn(F.flowAC2) : nil)
        }
        r.dcOut = sum(out(F.out12V), out(F.qcUSB1), out(F.qcUSB2), out(F.typeC1), out(F.typeC2), out(F.typeC3))
        r.dcOn = any(flowOn(F.flow12V), model.hasUSBSwitch ? flowOn(F.flowUSB) : nil)
        // The battery's own power says which way it goes; totals are the fallback.
        let net = f(F.battery) ?? f(F.powInSum).flatMap { i in f(F.powOutSum).map { i - $0 } }
        r.reportedEta = Self.eta(soc: r.soc, net: net, toFull: f(F.chargeMinutes), toEmpty: f(F.dischargeMinutes))
        return r
    }

    private func gen2Reading() -> Reading {
        var r = Reading(model: model.name)
        let usb = sum(u8(pd, 25), u8(pd, 26), u8(pd, 27), u8(pd, 28), u8(pd, 29), u8(pd, 30))
        r.acOut = u16(inv, 11)
        r.gridVoltage = plausibleVoltage(u32(inv, 23).map { $0 / 1000 }) // millivolts
        switch model.family {
        case .river2:
            r.soc = f32(bms, 53)
            r.acIn = u16(inv, 9)
            r.dcIn = u16(mppt, 16)
            r.dcOut = sum(u8(pd, 34), usb)
            r.acOn = u8(mppt, 66).map { $0 == 1 }
            r.dcOn = u8(mppt, 56).map { $0 == 1 }
        case .delta2Max:
            r.soc = f32(ems, 26)
            r.acIn = u16(inv, 9)
            r.dcIn = sum(u16(pd, 120), u16(pd, 123))
            r.dcOut = sum(u8(pd, 34), usb)
            r.acOn = u8(inv, 45).map { $0 == 1 }
            r.dcOn = any(u8(pd, 33).map { $0 == 1 }, u8(pd, 24).map { $0 == 1 })
        case .deltaPro:
            r.soc = f32(ems, 26)
            r.acIn = u16(inv, 9)
            // The Delta Pro MPPT reports tenths of a watt.
            r.dcIn = u16(mppt, 16).map { $0 / 10 }
            r.dcOut = sum(u16(mppt, 52).map { $0 / 10 }, u16(mppt, 42), usb)
            r.acOn = u8(inv, 45).map { $0 == 1 }
            r.dcOn = u8(mppt, 56).map { $0 == 1 }
        default: // .delta2
            r.soc = f32(ems, 26)
            r.acIn = u16(pd, 112)
            r.dcIn = u16(pd, 116)
            r.dcOut = sum(u16(pd, 118), usb)
            r.acOn = u8(inv, 45).map { $0 == 1 }
            r.dcOn = any(u8(pd, 33).map { $0 == 1 }, u8(pd, 24).map { $0 == 1 })
        }
        let net = u16(pd, 17).flatMap { i in u16(pd, 15).map { i - $0 } }
        r.reportedEta = Self.eta(soc: r.soc, net: net, toFull: u32(ems, 17), toEmpty: u32(ems, 21))
        return r
    }

    /// Picks the station's own time to full or empty by the direction of the
    /// battery power. 5939 minutes (just under 99 h) is the "unknown" value seen
    /// in captures; very small flows are treated as idle.
    static func eta(soc: Double?, net: Double?, toFull: Double?, toEmpty: Double?) -> Eta? {
        guard let net else { return nil }
        func valid(_ m: Double?) -> Int? {
            guard let m, m > 0, m < 5939 else { return nil }
            return Int(m)
        }
        if let soc, soc >= 100, net >= 0 { return .charged }
        if net > 5 { return valid(toFull).map { .toFull(minutes: $0) } }
        if net < -5 { return valid(toEmpty).map { .toEmpty(minutes: $0) } }
        return nil
    }

    // MARK: Helpers

    private func sum(_ values: Double?...) -> Double? {
        let present = values.compactMap { $0 }
        return present.isEmpty ? nil : present.reduce(0, +)
    }

    private func any(_ values: Bool?...) -> Bool? {
        let present = values.compactMap { $0 }
        return present.isEmpty ? nil : present.contains(true)
    }

    // A field exists only if the payload reaches its end, like the reference's
    // decoding of truncated structs.
    private func u8(_ d: [UInt8], _ at: Int) -> Double? { at < d.count ? Double(d[at]) : nil }
    private func u16(_ d: [UInt8], _ at: Int) -> Double? {
        at + 2 <= d.count ? Double(UInt16(d[at]) | UInt16(d[at + 1]) << 8) : nil
    }
    private func rawU32(_ d: [UInt8], _ at: Int) -> UInt32? {
        guard at + 4 <= d.count else { return nil }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[at + $1]) << (8 * $1) }
    }
    private func u32(_ d: [UInt8], _ at: Int) -> Double? { rawU32(d, at).map(Double.init) }
    private func f32(_ d: [UInt8], _ at: Int) -> Double? { rawU32(d, at).map { Double(Float(bitPattern: $0)) } }
}
