// Expected values come from the GNOME extension's protocol.js, which was
// checked byte for byte against bluetti-bt-lib and a real AC200PL.

import XCTest
@testable import BluettiCore

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

final class ProtocolTests: XCTestCase {
    func testFrames() {
        XCTAssertEqual(hex(Command.read(36, count: 8).bytes), "0103002400080407")
        XCTAssertEqual(hex(Command.read(3007, count: 2).bytes), "01030bbf0002f7cb")
        XCTAssertEqual(hex(Command.write(3008, value: 1).bytes), "01060bc000014a12")
        XCTAssertEqual(crc16([1, 2, 3] as [UInt8]), 24929)
        XCTAssertEqual(Command.read(36, count: 8).responseSize, 21)
    }

    func testProfiles() {
        let ac200 = DeviceProfile(model: "AC200PL")!
        XCTAssertEqual(ac200.protocolVersion, 1)
        XCTAssertEqual(ac200.reads.map { [$0.addr, $0.count] }, [[36, 8], [70, 8], [3007, 2]]) // 70-77: mode and grid voltage
        XCTAssertEqual(ac200.reads[0].fields.map(\.name),
                       ["dc_input_power", "ac_input_power", "ac_output_power", "dc_output_power", "total_battery_percent"])
        XCTAssertEqual(ac200.switches[.ac]?.addr, 3007)
        XCTAssertEqual(ac200.switches[.dc]?.addr, 3008)

        let ac180 = DeviceProfile(model: "AC180")!
        XCTAssertEqual(ac180.protocolVersion, 2)
        XCTAssertEqual(ac180.reads.map { [$0.addr, $0.count] }, [[102, 1], [140, 7], [1314, 1], [2011, 2]])

        let eb3a = DeviceProfile(model: "EB3A")!
        XCTAssertEqual(eb3a.reads.map { [$0.addr, $0.count] }, [[36, 8], [77, 1], [3007, 2]])
        XCTAssertNil(DeviceProfile(model: "NOPE"))
        XCTAssertEqual(devices.count, 29)
    }

    func testParseAndResponse() throws {
        let profile = DeviceProfile(model: "AC200PL")!
        let group = profile.reads[0]
        var payload = [UInt8](repeating: 0, count: 16)
        for (reg, v) in [(36, 240), (37, 1100), (38, 501), (39, 6), (43, 87)] {
            payload[2 * (reg - 36)] = UInt8(v >> 8)
            payload[2 * (reg - 36) + 1] = UInt8(v & 0xff)
        }
        // Wrap in a response frame and check it round-trips.
        let cmd = Command.read(group.addr, count: group.count)
        var resp: [UInt8] = [0x01, 0x03, UInt8(payload.count)] + payload
        let crc = crc16(resp)
        resp += [UInt8(crc & 0xff), UInt8(crc >> 8)]
        XCTAssertEqual(cmd.expectedSize(Array(resp.prefix(3))), 21)
        let got = try cmd.payload(of: resp)
        XCTAssertEqual(got, payload)

        var values: [String: FieldValue] = [:]
        for f in group.fields { values[f.name] = parseField(f, payload: got, groupAddr: group.addr) }
        let r = Reading(profile: profile, values: values)
        XCTAssertEqual(r.dcIn, 240)
        XCTAssertEqual(r.acIn, 1100)
        XCTAssertEqual(r.acOut, 501)
        XCTAssertEqual(r.dcOut, 6)
        XCTAssertEqual(r.soc, 87)
        XCTAssertEqual(r.canSwitch, [.ac, .dc])

        var bad = resp
        bad[5] ^= 0xff
        XCTAssertThrowsError(try cmd.payload(of: bad))
        // error response: fn | 0x80
        var err: [UInt8] = [0x01, 0x83, 0x02]
        let ecrc = crc16(err)
        err += [UInt8(ecrc & 0xff), UInt8(ecrc >> 8)]
        XCTAssertEqual(cmd.expectedSize(err), 5)
        XCTAssertThrowsError(try cmd.payload(of: err)) { e in
            XCTAssertEqual((e as? ModbusError)?.message, "device refused the request (code 2)")
        }
    }

    func testSwitchAndEnum() {
        let toggle = Field(name: "ctrl_ac", type: .toggle, addr: 3007, size: 1)
        XCTAssertEqual(parseField(toggle, payload: [0, 1], groupAddr: 3007), .flag(true))
        XCTAssertNil(parseField(toggle, payload: [0, 2], groupAddr: 3007))
        let mode = Field(name: "ac_output_mode", type: .enumeration, addr: 70, size: 1, enumName: "OutputMode")
        XCTAssertEqual(parseField(mode, payload: [0, 2], groupAddr: 70), .text("BYPASS_OUTPUT_C"))
        let type = Field(name: "device_type", type: .swappedString, addr: 10, size: 3)
        XCTAssertEqual(parseField(type, payload: Array("CA02P0".utf8), groupAddr: 10), .text("AC200P"))
    }

    func testNamesAndEncryption() {
        XCTAssertEqual(modelFromName("AC200PL2425000061395"), "AC200PL")
        XCTAssertEqual(modelFromName("Handsfree 12345"), "Handsfree 1")
        XCTAssertNil(modelFromName("XYZ1"))
        XCTAssertNil(modelFromName("AC200PL"))
        XCTAssertEqual(modelFromName("PR200V22513003331388"), "PR200V2")
        XCTAssertEqual(modelFromName("E200V22512004479393"), "E200V2")
        XCTAssertEqual(modelFromName("Elite 200 V22512004479393"), "Elite 200 V2")
        XCTAssertNil(modelFromName("PR200V2"))
        XCTAssertNil(modelFromName("E200V2"))
        XCTAssertEqual(isEncrypted(manufacturerData: [0x42, 0x4c] + Array("BLUETTI123".utf8)), false)
        XCTAssertEqual(isEncrypted(manufacturerData: Array("BLUETTF12".utf8)), true)
        XCTAssertNil(isEncrypted(manufacturerData: [1, 2, 3]))
        XCTAssertEqual(formFactor("AC200PL"), .portable)
        XCTAssertEqual(formFactor("EP800"), .home)
        XCTAssertEqual(formFactor("AC180"), .compact)
    }

    func testExtraDevices() {
        XCTAssertTrue(Set(devices.keys).isDisjoint(with: extraDevices.keys))
        XCTAssertEqual(devices.count, 29)
        for model in ["PR200V2", "E200V2", "Elite 200 V2"] {
            guard let profile = DeviceProfile(model: model) else { return XCTFail("no profile for \(model)") }
            XCTAssertEqual(profile.protocolVersion, 2)
            XCTAssertEqual(profile.reads.map { [$0.addr, $0.count] }, [[102, 1], [140, 7]])
            XCTAssertTrue(profile.switches.isEmpty)
            var power = [UInt8](repeating: 0, count: 14)
            for (reg, v) in [(140, 35), (142, 410), (144, 220), (146, 0)] {
                power[2 * (reg - 140)] = UInt8(v >> 8)
                power[2 * (reg - 140) + 1] = UInt8(v & 0xff)
            }
            let payloads: [Int: [UInt8]] = [102: [0, 87], 140: power]
            var values: [String: FieldValue] = [:]
            for group in profile.reads {
                for f in group.fields {
                    values[f.name] = parseField(f, payload: payloads[group.addr]!, groupAddr: group.addr)
                }
            }
            let r = Reading(profile: profile, values: values)
            XCTAssertEqual(r.dcOut, 35)
            XCTAssertEqual(r.acOut, 410)
            XCTAssertEqual(r.dcIn, 220)
            XCTAssertEqual(r.acIn, 0)
            XCTAssertEqual(r.soc, 87)
            XCTAssertEqual(r.canSwitch, [])
        }
        let r = Reading(model: "PR200V2", soc: 50, acIn: 1100, dcIn: 0, acOut: 100, dcOut: 0)
        XCTAssertEqual(r.eta, .toFull(minutes: 62)) // 0.5 * 2073.6 Wh / 1000 W
    }

    func testEta() {
        var r = Reading(model: "AC200PL", soc: 50, acIn: 1100, dcIn: 0, acOut: 100, dcOut: 0)
        XCTAssertEqual(r.eta, .toFull(minutes: 61)) // 0.5 * 2048 Wh / 1000 W
        r.acIn = 0
        XCTAssertEqual(r.eta, .toEmpty(minutes: 614))
        r.soc = 100
        r.acIn = 500
        XCTAssertEqual(r.eta, .charged)
        r.soc = 80
        r.acOut = 495 // passthrough: grid feeds the load
        XCTAssertNil(r.eta)
        // The decimal separator follows the Mac's region ("1,1 kW" in Ukraine).
        XCTAssertEqual(formatPower(1100), String(format: "%.1f kW", locale: .current, 1.1))
        XCTAssertEqual(formatPower(501), "501 W")
        XCTAssertEqual(formatMinutes(135), "2 h 15 min")
    }

    func testHistory() {
        var h = History()
        let now = 1_800_000_000.0
        for i in 0..<1300 { h.add(t: now - 3900 + Double(i) * 3, input: 100, output: 50, soc: 80) }
        XCTAssertFalse(h.add(t: now - 5000, input: 0, output: 0, soc: 0))
        let hour = h.points(range: 3600, now: now)
        XCTAssertTrue(hour.allSatisfy { $0.t >= now - 3600 })
        XCTAssertFalse(h.points(range: 86400, now: now).isEmpty)
        XCTAssertEqual(historyRuns(hour).count, 1)
        let gappy = [0.0, 3, 6, 9, 600].map { HistoryPoint(t: $0, input: 0, output: 0, soc: 0) }
        XCTAssertEqual(historyRuns(gappy).count, 2)
        XCTAssertEqual(niceMax(1250), 2000)
        let many = (0..<1000).map { HistoryPoint(t: Double($0), input: Double($0 % 2) * 100, output: 0, soc: 50) }
        let small = downsample(many, maxPoints: 250) // chunks of 4
        XCTAssertEqual(small.count, 250)
        XCTAssertEqual(small[0].input, 50, accuracy: 0.001)
        h.setDevice("A")
        h.setDevice("B")
        XCTAssertTrue(h.raw.isEmpty)

        let data = try! JSONEncoder().encode(h)
        XCTAssertNoThrow(try JSONDecoder().decode(History.self, from: data))
    }

    func testGridVoltage() throws {
        // AC200PL: register 77 comes from ExtraDevices and is read with the
        // 70+ group, so it adds no extra request.
        let p = try XCTUnwrap(DeviceProfile(model: "AC200PL"))
        let group = try XCTUnwrap(p.reads.first { g in g.fields.contains { $0.name == "ac_input_voltage" } })
        XCTAssertEqual(group.addr, 70)
        XCTAssertFalse(group.isOptional)
        // Registers 70-79 from a real AC200PL during a grid outage: inverter on
        // (228 V at 71 is its output), grid voltage 0.
        let regs = [1, 228, 192, 390, 499, 175, 390, 0, 0, 0]
        var payload = regs.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        var values: [String: FieldValue] = [:]
        for f in group.fields { values[f.name] = parseField(f, payload: payload, groupAddr: 70) }
        XCTAssertEqual(Reading(profile: p, values: values).gridVoltage, 0)
        payload[14] = 0x08; payload[15] = 0xF2 // 2290 -> 229.0 V
        for f in group.fields { values[f.name] = parseField(f, payload: payload, groupAddr: 70) }
        XCTAssertEqual(Reading(profile: p, values: values).gridVoltage, 229)

        // V2 models read 1314 on its own, so a station that does not answer it
        // keeps its core reading.
        let ac180 = try XCTUnwrap(DeviceProfile(model: "AC180"))
        XCTAssertTrue(ac180.reads.contains { $0.addr == 1314 && $0.isOptional })
        // Models without a grid voltage register report nil, not 0.
        XCTAssertNil(Reading(profile: try XCTUnwrap(DeviceProfile(model: "PR200V2")), values: [:]).gridVoltage)
    }
}
