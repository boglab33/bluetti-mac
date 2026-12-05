// Hand-written register maps for models that bluetti-bt-lib 0.1.8 does not
// ship yet. This file is the one documented exception to the "never hand-edit
// device maps" rule in docs/DEVELOPMENT.md §11: Devices.swift stays generated
// and untouched, and Protocol.swift merges these entries into `allDevices`
// (generated entries win on a name clash). Delete an entry once
// tools/gen_devices.py generates it from a bluetti-bt-lib release.
//
// Source: unmerged bluetti-bt-lib pull requests #116 (ouaibe) and #49
// (brunosccosta), Elite 200 V2 (E200V2). bluetti-bt-lib is MIT licensed; the
// full notice is in Devices.swift. PR200V2 (the name the user's unit
// advertises) reuses the E200V2 layout; this is not verified on hardware.

import Foundation

/// BLE names of the extra models: model prefix followed by the serial number.
public let extraDeviceNamePattern = "^(PR200V2|E200V2|Elite\\s200\\sV2)(\\d+)$"

private let e200v2Fields: [Field] = [
    Field(name: "total_battery_percent", type: .uint, addr: 102, size: 1, min: 0.0, max: 100.0),
    Field(name: "device_type", type: .swappedString, addr: 110, size: 6),
    Field(name: "dc_output_power", type: .uint, addr: 140, size: 1),
    Field(name: "ac_output_power", type: .uint, addr: 142, size: 1),
    Field(name: "dc_input_power", type: .uint, addr: 144, size: 1),
    Field(name: "ac_input_power", type: .uint, addr: 146, size: 1),
]

public let extraDevices: [String: DeviceSpec] = [
    "PR200V2": DeviceSpec(protocolVersion: 2, fields: e200v2Fields),
    "E200V2": DeviceSpec(protocolVersion: 2, fields: e200v2Fields),
    "Elite 200 V2": DeviceSpec(protocolVersion: 2, fields: e200v2Fields),
]

/// Extra fields for models that bluetti-bt-lib already ships, added to their
/// generated maps (a generated field with the same name wins).
///
/// AC input (grid) voltage at register 77, in 0.1 V: the V1 layout that
/// bluetti-bt-lib maps for the AC300, AC500, EP500 and EB3A, but not for the
/// AC200 family. On an AC200PL it reads 0 during a grid outage, the grid
/// voltage otherwise (the 0 during an outage is confirmed; the live grid value
/// is not checked yet). Register 71 (internal AC voltage) is the inverter output,
/// not the grid.
private let v1GridVoltage = Field(name: "ac_input_voltage", type: .decimal, addr: 77, size: 1, scale: 1)

public let extraFields: [String: [Field]] = [
    "AC200PL": [v1GridVoltage],
    "AC200M": [v1GridVoltage],
    "AC200L": [v1GridVoltage],
]
