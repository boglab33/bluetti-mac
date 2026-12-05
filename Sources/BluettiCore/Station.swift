// Power station state, built from parsed register values.

import Foundation

/// Usable battery capacity in Wh, for the rough time-to-full/empty estimate.
public let capacityWh: [String: Double] = [
    "AC2A": 204, "AC60": 403, "AC60P": 504, "AC70": 768, "AC70P": 864, "AC180": 1152, "AC180P": 1440,
    "AC200L": 2048, "AC200M": 2048, "AC200PL": 2048, "AC300": 3072, "AC500": 5120, "EB3A": 268,
    "EP500": 5100, "EP500P": 5100, "PR200V2": 2073.6, "E200V2": 2073.6, "Elite 200 V2": 2073.6,
]

public enum Eta: Equatable, Sendable {
    case toFull(minutes: Int)
    case toEmpty(minutes: Int)
    case charged
}

public struct Reading: Equatable, Sendable {
    public var brand: Brand = .bluetti
    public var model: String
    public var updated: Date
    public var soc: Double?
    public var acIn: Double?
    /// Grid (AC input) voltage; 0 while the grid is off, nil if the model does not report it.
    public var gridVoltage: Double?
    public var dcIn: Double?
    public var acOut: Double?
    public var dcOut: Double?
    public var acOn: Bool?
    public var dcOn: Bool?
    public var acMode: String?
    public var canSwitch: Set<Output>
    /// Time to full or empty as the station itself reports it (EcoFlow, Anker...), used before the estimate.
    public var reportedEta: Eta?

    public var totalIn: Double { (acIn ?? 0) + (dcIn ?? 0) }
    public var totalOut: Double { (acOut ?? 0) + (dcOut ?? 0) }

    public init(model: String, updated: Date = Date(), soc: Double? = nil, acIn: Double? = nil, dcIn: Double? = nil,
                acOut: Double? = nil, dcOut: Double? = nil, acOn: Bool? = nil, dcOn: Bool? = nil,
                acMode: String? = nil, gridVoltage: Double? = nil, canSwitch: Set<Output> = []) {
        self.model = model
        self.updated = updated
        self.soc = soc
        self.acIn = acIn
        self.dcIn = dcIn
        self.acOut = acOut
        self.dcOut = dcOut
        self.acOn = acOn
        self.dcOn = dcOn
        self.acMode = acMode
        self.gridVoltage = gridVoltage
        self.canSwitch = canSwitch
    }

    /// Builds a reading from parsed register values (field name -> value).
    public init(profile: DeviceProfile, values: [String: FieldValue], updated: Date = Date()) {
        self.init(
            model: profile.model,
            updated: updated,
            soc: values["total_battery_percent"]?.number,
            acIn: values["ac_input_power"]?.number,
            dcIn: values["dc_input_power"]?.number,
            acOut: values["ac_output_power"]?.number,
            dcOut: values["dc_output_power"]?.number,
            acOn: values["ctrl_ac"]?.flag ?? values["ac_output_on"]?.flag,
            dcOn: values["ctrl_dc"]?.flag ?? values["dc_output_on"]?.flag,
            acMode: values["ac_output_mode"]?.text,
            gridVoltage: plausibleVoltage(values["ac_input_voltage"]?.number ?? values["grid_p1_voltage"]?.number),
            canSwitch: Set(profile.switches.keys))
    }

    public func isOn(_ output: Output) -> Bool? { output == .ac ? acOn : dcOn }

    /// Rough time to full or empty. Ignores inverter losses and charge tapering.
    public var eta: Eta? {
        if let reportedEta { return reportedEta }
        guard let soc, let cap = batteryCapacity(model), acIn != nil, acOut != nil else { return nil }
        let net = totalIn - totalOut
        if soc >= 100 && totalIn > 0 { return .charged }
        // Small differences are measurement noise or grid passthrough, where the
        // grid feeds the load and the battery is idle.
        var minutes: Double
        if net > 30 && soc < 100 {
            minutes = (100 - soc) / 100 * cap / net * 60
            return minutes > 99 * 60 ? nil : .toFull(minutes: Int(minutes.rounded()))
        }
        if net < -30 && soc > 0 {
            minutes = soc / 100 * cap / -net * 60
            return minutes > 99 * 60 ? nil : .toEmpty(minutes: Int(minutes.rounded()))
        }
        return nil
    }
}

/// Drops values that cannot be a mains voltage (a misread register or a wrong scale).
func plausibleVoltage(_ v: Double?) -> Double? {
    guard let v, v >= 0, v <= 300 else { return nil }
    return v
}

public func formatVoltage(_ v: Double) -> String { loc("%.0f V", v) }

public let acModeNames: [String: String] = [
    "STOP": loc("Off"),
    "INVERTER_OUTPUT": loc("Inverter (from battery)"),
    "BYPASS_OUTPUT_C": loc("Grid passthrough"),
    "BYPASS_OUTPUT_D": loc("Grid passthrough"),
    "LOAD_MATCHING": loc("Load matching"),
]

public func formatPower(_ w: Double?) -> String {
    guard let w else { return "—" }
    if abs(w) >= 1000 {
        return loc(w >= 10000 ? "%.0f kW" : "%.1f kW", w / 1000)
    }
    return loc("%lld W", Int(w.rounded()))
}

public func formatMinutes(_ minutes: Int) -> String {
    if minutes < 60 { return loc("%lld min", minutes) }
    let h = minutes / 60, m = minutes % 60
    return m > 0 ? loc("%lld h %lld min", h, m) : loc("%lld h", h)
}
