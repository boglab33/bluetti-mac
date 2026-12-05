// Frames and register dumps from aogden24-byte/brightems_ble tests/test_protocol.py
// (MIT License, Copyright (c) 2026 aogden24-byte). The two ESPFBOT dumps were first
// published by Ylianst/ESP-FBot (internals/README.md, Apache-2.0); they are used here
// re-wrapped as Swift literals, values unchanged. The AFERIY P310 and FOSSiBOT F3600 Pro
// dumps were captured from real units by the brightems_ble author.

import XCTest
@testable import BluettiCore

private func bytes(_ text: String) -> [UInt8] {
    text.split(whereSeparator: \.isWhitespace).map { UInt8($0, radix: 16)! }
}

private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

/// "r2=1 r4=160 ..." -> 80 registers.
private func regs(_ dump: String) -> [UInt16] {
    var out = [UInt16](repeating: 0, count: 80)
    for item in dump.split(separator: " ") {
        let parts = item.dropFirst().split(separator: "=")
        out[Int(parts[0])!] = UInt16(parts[1])!
    }
    return out
}

/// An answer frame for registers 0-79, as the station sends it.
private func frame(_ function: UInt8, _ regs: [UInt16]) -> [UInt8] {
    var body: [UInt8] = [0x11, function, 0, 0, 0, UInt8(regs.count)]
    for r in regs { body += [UInt8(r >> 8), UInt8(r & 0xFF)] }
    return FossibotDriver.withCRC(body)
}

// An AFERIY unit's settings and status answers, published by ESP-FBot.
private let espfbotHolding = bytes("""
11 03 00 00 00 50 00 00 00 00 00 FF FF FF 00 00 00 01 00 00 00 00 00 00 00 00 00 00 06 00 00 09
00 02 05 DC 00 00 07 D0 00 14 00 73 06 40 00 14 03 00 00 E9 00 00 00 00 00 00 00 00 00 00 00 00
00 00 01 19 01 0A 02 03 00 00 00 00 00 00 00 00 00 03 00 00 00 00 02 50 0F 04 00 00 00 00 00 00
00 00 00 00 00 26 00 18 00 1B 00 24 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03 01 E0
01 E0 01 2C 00 00 00 00 00 00 00 00 03 E8 00 05 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 00 00 00 00 CD 09
""")
private let espfbotInput = bytes("""
11 04 00 00 00 50 00 00 00 00 00 02 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 00 00 00 00 00 00 00 00 00 00 02 58 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 00 00 30 00 40 00 00 00 00 00 00 00 00 00 00 00 03 14 00 00 03 A5 00 00 00 00 AB F1 00 00
00 00 00 FF FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 00 00 00 00 98 33
""")

// AFERIY P310 on grid bypass with one expansion pack, charging from PV.
private let aferiyInput = regs(
    "r2=1 r4=160 r6=1216 r18=1192 r19=600 r20=1053 r21=1193 r22=6000 r39=1168 r41=2158 "
        + "r47=12288 r48=32768 r53=676 r54=786 r56=710 r57=481 r58=1199 r62=255 r63=65535")
// FOSSiBOT F3600 Pro on inverter (no grid), PV in, no expansion pack.
private let fossiInput = regs(
    "r2=2 r4=1740 r6=1740 r18=1197 r19=600 r20=1174 r21=6 r31=6 r39=1174 r41=2788 r42=984 "
        + "r47=12288 r48=32768 r52=180 r54=755 r56=779 r58=174 r62=255 r63=65535")

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class FossibotDriverTests: XCTestCase {
    // MARK: Framing

    func testCRCMatchesPublishedFrames() {
        XCTAssertEqual(crc16(espfbotHolding.dropLast(2)), 0xCD09)
        XCTAssertEqual(crc16(espfbotInput.dropLast(2)), 0x9833)
    }

    func testRequestsMatchTheApp() {
        XCTAssertEqual(hex(FossibotDriver.readRequest(0x03)), "11 03 00 00 00 50 66 47")
        XCTAssertEqual(hex(FossibotDriver.readRequest(0x04)), "11 04 00 00 00 50 A6 F2")
        XCTAssertEqual(hex(FossibotDriver.writeRequest(57, value: 1)), "11 06 00 39 00 01 97 9A")
    }

    func testWholeFrame() {
        var asm = FossibotFrameAssembler()
        let frames = asm.feed(espfbotHolding, now: t0)
        XCTAssertEqual(frames.count, 1)
        guard case .registers(let f, let values) = frames[0].kind else { return XCTFail() }
        XCTAssertEqual(f, 3)
        XCTAssertEqual(values.count, 80)
        XCTAssertEqual(values[14], 1500)
        XCTAssertEqual(values[68], 5)
    }

    func testSmallMTUChunksAndBackToBackFrames() {
        var asm = FossibotFrameAssembler()
        let data = espfbotInput + espfbotHolding
        var functions: [UInt8] = []
        for i in stride(from: 0, to: data.count, by: 20) {
            let chunk = Array(data[i..<min(i + 20, data.count)])
            functions += asm.feed(chunk, now: t0.addingTimeInterval(Double(i) / 1000)).map(\.function)
        }
        XCTAssertEqual(functions, [4, 3])
        XCTAssertEqual(asm.crcErrors, 0)
        XCTAssertTrue(asm.buffer.isEmpty)
    }

    func testResyncsAfterGarbageAndCorruption() {
        var asm = FossibotFrameAssembler()
        var bad = espfbotInput
        bad[50] ^= 0xFF
        let frames = asm.feed([0x00, 0x41, 0x54, 0x2B] + bad + espfbotHolding, now: t0)
        XCTAssertEqual(frames.map(\.function), [3])
        XCTAssertGreaterThanOrEqual(asm.crcErrors, 1)
    }

    func testDropsStalePartial() {
        var asm = FossibotFrameAssembler()
        XCTAssertEqual(asm.feed(Array(espfbotInput[0..<60]), now: t0), [])
        XCTAssertEqual(asm.feed(espfbotHolding, now: t0.addingTimeInterval(5)).map(\.function), [3])
    }

    func testExceptionAndWriteEcho() {
        var asm = FossibotFrameAssembler()
        let exc = FossibotDriver.withCRC([0x11, 0x86, 0x02])
        let frames = asm.feed(exc + bytes("11 06 00 39 00 01 97 9A"), now: t0)
        XCTAssertEqual(frames.map(\.kind), [.exception(function: 6, code: 2), .write(register: 57, value: 1)])
    }

    func testFalseHeaderInsideDataDoesNotStall() {
        var asm = FossibotFrameAssembler()
        XCTAssertEqual(asm.feed(bytes("11 04 00 00 00 7D 00") + espfbotInput, now: t0).map(\.function), [4])
        var asm2 = FossibotFrameAssembler()
        XCTAssertEqual(asm2.feed([UInt8](repeating: 0x11, count: 5000), now: t0), [])
        XCTAssertEqual(asm2.feed(espfbotHolding, now: t0.addingTimeInterval(0.1)).map(\.function), [3])
    }

    // MARK: Decoding

    func testDecodeESPFBotInput() {
        var asm = FossibotFrameAssembler()
        guard case .registers(_, let values) = asm.feed(espfbotInput, now: t0)[0].kind else { return XCTFail() }
        let d = FossibotLiveData(values)
        XCTAssertEqual(d.soc, 93.3, accuracy: 0.001)
        XCTAssertFalse(d.acOn || d.dc12On || d.usbOn)
        // Input 59 reads 0xABF1 while idle: not a time to empty.
        XCTAssertEqual(d.timeToEmpty, 0xABF1)
        XCTAssertNil(d.eta)
    }

    func testDecodeAferiyBypassWithExpansion() {
        let d = FossibotLiveData(aferiyInput)
        XCTAssertEqual(d.soc, 71.0)
        XCTAssertTrue(d.gridPresent)
        XCTAssertTrue(d.acOn)
        XCTAssertFalse(d.usbOn)
        XCTAssertEqual(d.gridVoltage, 119.3)
        XCTAssertEqual(d.bypassPower, 1053)
        XCTAssertEqual(d.portOutputPower, 0)
        XCTAssertEqual(d.eta, .toFull(minutes: 1199))
    }

    func testDecodeFossiInverterNoGrid() {
        let d = FossibotLiveData(fossiInput)
        XCTAssertFalse(d.gridPresent)
        XCTAssertEqual(d.bypassPower, 0) // no grid, no bypass
        XCTAssertNil(d.gridVoltage)      // input 21 = 6 is a state code
        XCTAssertEqual(d.portOutputPower, 0.6)
        XCTAssertTrue(d.usbOn && d.acOn)
        XCTAssertFalse(d.dc12On)
        XCTAssertEqual(d.eta, .toFull(minutes: 174))
    }

    // MARK: Detection

    func testDetect() {
        let generic = FossibotDriver.detect(Advertisement(name: "POWER-7E83", manufacturerData: bytes("99 A8 46 74 41 4C 42 00"),
                                                          serviceUUIDs: ["7E83"]))
        XCTAssertEqual(generic?.brand, .fossibot)
        XCTAssertEqual(generic?.model, "POWER-7E83")
        XCTAssertNil(generic?.secret)
        XCTAssertNil(FossibotDriver.detect(Advertisement(name: "POWER-BANK")))
        XCTAssertNil(FossibotDriver.detect(Advertisement(name: "POWER-12345")))
        XCTAssertNil(FossibotDriver.detect(Advertisement(name: "R600")))
        XCTAssertNil(FossibotDriver.detect(Advertisement(name: nil)))

        XCTAssertEqual(FossibotDriver.detect(Advertisement(name: "FOSSIBOT F2400"))?.model, "F2400")
        XCTAssertEqual(FossibotDriver.detect(Advertisement(name: "FOSSiBOT-F3600 Pro"))?.model, "F3600 Pro")
        XCTAssertEqual(FossibotDriver.detect(Advertisement(name: "FOSSIBOT_F3600PRO"))?.model, "F3600 Pro")
        let aferiy = FossibotDriver.detect(Advertisement(name: "AFERIY P310"))
        XCTAssertEqual(aferiy?.model, "P310")
        XCTAssertEqual(aferiy?.info["maker"], "AFERIY")
        XCTAssertEqual(FossibotDriver.detect(Advertisement(name: "ABOK Ark3600"))?.model, "Ark3600")
        XCTAssertEqual(FossibotDriver.detect(Advertisement(name: "FOSSIBOT"))?.model, "FOSSIBOT")
        XCTAssertEqual(batteryCapacity("F3600 Pro"), 3840)
        XCTAssertEqual(batteryCapacity("N052"), 2048)
    }

    // MARK: Driver

    func testStartReadsLiveDataAndEmitsReading() throws {
        let station = FossibotDriver.detect(Advertisement(name: "FOSSIBOT F3600 Pro"))!
        let d = try FossibotDriver(station: station, secret: nil)
        XCTAssertEqual(try d.start(now: t0), [.ready, .send(bytes("11 04 00 00 00 50 A6 F2"), withResponse: false)])
        // Still waiting for the answer: no second request.
        XCTAssertEqual(d.poll(now: t0.addingTimeInterval(2)), [])

        let answer = frame(4, fossiInput)
        XCTAssertEqual(try d.receive(Array(answer[0..<20]), now: t0.addingTimeInterval(0.1)), [])
        let events = try d.receive(Array(answer[20...]), now: t0.addingTimeInterval(0.2))
        guard case .reading(let r) = events.first else { return XCTFail("no reading") }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(r.brand, .fossibot)
        XCTAssertEqual(r.model, "F3600 Pro")
        XCTAssertEqual(r.soc, 77.9)
        XCTAssertEqual(r.acIn, 0)
        XCTAssertEqual(r.dcIn, 1740)
        XCTAssertEqual(r.acOut, 1174)
        XCTAssertEqual(r.dcOut, 0.6)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, true) // USB on, 12 V off
        XCTAssertEqual(r.gridVoltage, 0)
        XCTAssertEqual(r.acMode, "Inverter (from battery)")
        XCTAssertEqual(r.reportedEta, .toFull(minutes: 174))
        XCTAssertEqual(r.canSwitch, [.ac, .dc])

        // Answered, so the next poll asks again.
        XCTAssertEqual(d.poll(now: t0.addingTimeInterval(5)), [.send(bytes("11 04 00 00 00 50 A6 F2"), withResponse: false)])
    }

    func testGridBypassReading() throws {
        let d = try FossibotDriver(station: FossibotDriver.detect(Advertisement(name: "POWER-1A2B"))!, secret: nil)
        _ = try d.start(now: t0)
        guard case .reading(let r) = try d.receive(frame(4, aferiyInput), now: t0)[0] else { return XCTFail() }
        XCTAssertEqual(r.acIn, 1053) // grid passthrough counts as AC input
        XCTAssertEqual(r.dcIn, 160)
        XCTAssertEqual(r.acOut, 1053)
        XCTAssertEqual(r.gridVoltage, 119.3)
        XCTAssertEqual(r.acMode, "Grid passthrough")
        XCTAssertEqual(r.dcOn, false)
    }

    func testDCSwitchWritesTwelveVoltAndUSBAndSkipsWhatIsAlreadyOn() throws {
        let d = try FossibotDriver(station: FossibotDriver.detect(Advertisement(name: "POWER-1A2B"))!, secret: nil)
        _ = try d.start(now: t0)
        _ = try d.receive(frame(4, fossiInput), now: t0) // AC on, USB on, 12 V off

        // AC is already on: some firmware toggles on any write, so nothing is sent.
        XCTAssertEqual(try d.setOutput(.ac, on: true, now: t0), [])

        // DC on: only the 12 V register, USB is already on.
        let dcOn = FossibotDriver.writeRequest(25, value: 1)
        XCTAssertEqual(hex(dcOn), "11 06 00 19 00 01 " + hex(Array(dcOn.suffix(2))))
        XCTAssertEqual(try d.setOutput(.dc, on: true, now: t0), [.send(dcOn, withResponse: false)])
        // The echo updates the switch at once, then the queued read goes out.
        let events = try d.receive(dcOn, now: t0.addingTimeInterval(0.1))
        guard case .reading(let r) = events.first else { return XCTFail() }
        XCTAssertEqual(r.dcOn, true)
        XCTAssertEqual(events.last, .send(FossibotDriver.readRequest(4), withResponse: false))
    }

    func testDCOffWritesBothOneAtATime() throws {
        let d = try FossibotDriver(station: FossibotDriver.detect(Advertisement(name: "POWER-1A2B"))!, secret: nil)
        _ = try d.start(now: t0)
        var allOn = fossiInput
        allOn[41] |= 1 << 10 // 12 V on as well
        _ = try d.receive(frame(4, allOn), now: t0)

        let off12 = FossibotDriver.writeRequest(25, value: 0)
        let offUSB = FossibotDriver.writeRequest(24, value: 0)
        XCTAssertEqual(hex(offUSB), "11 06 00 18 00 00 " + hex(Array(offUSB.suffix(2))))
        XCTAssertEqual(try d.setOutput(.dc, on: false, now: t0), [.send(off12, withResponse: false)])
        XCTAssertEqual(try d.receive(off12, now: t0).last, .send(offUSB, withResponse: false))
        let events = try d.receive(offUSB, now: t0)
        guard case .reading(let r) = events.first else { return XCTFail() }
        XCTAssertEqual(r.dcOn, false)
        XCTAssertEqual(events.last, .send(FossibotDriver.readRequest(4), withResponse: false))
    }

    func testACOffCommandBytes() throws {
        let d = try FossibotDriver(station: FossibotDriver.detect(Advertisement(name: "POWER-1A2B"))!, secret: nil)
        _ = try d.start(now: t0)
        _ = try d.receive(frame(4, fossiInput), now: t0)
        let off = FossibotDriver.writeRequest(26, value: 0)
        XCTAssertEqual(Array(off.prefix(6)), [0x11, 0x06, 0x00, 0x1A, 0x00, 0x00])
        XCTAssertEqual(crc16(off.prefix(6)), UInt16(off[6]) << 8 | UInt16(off[7]))
        XCTAssertEqual(try d.setOutput(.ac, on: false, now: t0), [.send(off, withResponse: false)])
    }

    func testSilentStationFailsWithAdvice() throws {
        let d = try FossibotDriver(station: FossibotDriver.detect(Advertisement(name: "POWER-1A2B"))!, secret: nil)
        _ = try d.start(now: t0)
        var failed = false
        for i in 1...4 {
            let events = d.poll(now: t0.addingTimeInterval(Double(i) * 6))
            if case .failed = events.first { failed = true; break }
            XCTAssertEqual(events, [.send(FossibotDriver.readRequest(4), withResponse: false)])
        }
        XCTAssertTrue(failed)
    }
}
