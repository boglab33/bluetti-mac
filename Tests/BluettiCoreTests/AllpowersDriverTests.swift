// Vectors from dedalodaelus/home-assistant-allpowers-ble tests (conftest.py,
// test_protocol_codec.py, test_stream_decoder.py, model_support.py), MIT License,
// Copyright (c) 2026 dedalodaelus; the output-command template "a56500b10101000071"
// is from madninjaskillz/allpowers-ble, MIT License, Copyright (c) 2023 James Johnston.

import XCTest
@testable import BluettiCore

private func bytes(_ text: String) -> [UInt8] {
    text.split(whereSeparator: \.isWhitespace).map { UInt8($0, radix: 16)! }
}

/// The reference's test builder: envelope 00 00 00, then length, command, payload, XOR.
private func notification(_ command: UInt8, _ payload: [UInt8]) -> [UInt8] {
    AllpowersDriver.withXOR([0xA5, 0x65, 0, 0, 0, UInt8(payload.count), command] + payload)
}

/// The reference's representative status: DC, AC and light on, 73 %, 300 W in, 150 W out, 120 min.
private let statusFrame = notification(0x01, [0x13, 73, 0x01, 0x2C, 0x00, 0x96, 0x00, 0x78])
/// Settings with unknown bits: hardware 0x03 (the verified revision), firmware 0xAF.
private let settingsFrame = notification(0x03, [0xB5, 4, 0xAA, 0x55, 0x03, 0xAF])
/// A status frame with the station's own envelope bytes (B1 00 01), from test_stream_decoder.py.
private let stationStatus = bytes("A5 65 B1 00 01 08 01 00 32 00 64 00 32 00 78 65")

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class AllpowersDriverTests: XCTestCase {
    // MARK: Frames

    func testDecodeStatus() {
        guard case .status(let s) = AllpowersPacket.decode(statusFrame) else { return XCTFail() }
        XCTAssertTrue(s.dcOn && s.acOn && s.lightOn)
        XCTAssertEqual(s.battery, 73)
        XCTAssertEqual(s.inputWatts, 300)
        XCTAssertEqual(s.outputWatts, 150)
        XCTAssertEqual(s.remainingMinutes, 120)
        XCTAssertEqual(s.flags, 0x13)
    }

    func testDecodeStationEnvelope() {
        XCTAssertEqual(stationStatus.reduce(0, ^), 0)
        guard case .status(let s) = AllpowersPacket.decode(stationStatus) else { return XCTFail() }
        XCTAssertEqual([s.battery, s.inputWatts, s.outputWatts, s.remainingMinutes], [50, 100, 50, 120])
        XCTAssertFalse(s.acOn || s.dcOn)
    }

    func testDecodeSettings() {
        guard case .settings(let s) = AllpowersPacket.decode(settingsFrame) else { return XCTFail() }
        XCTAssertEqual(s.flags, 0xB5)
        XCTAssertEqual(s.ecoHours, 4)
        XCTAssertEqual(s.hardwareRevision, 0x03)
        XCTAssertEqual(s.firmware, 0xAF)
    }

    func testRejectsBadFrames() {
        var badXOR = statusFrame
        badXOR[9] ^= 1
        XCTAssertNil(AllpowersPacket.decode(badXOR))
        var badHeader = statusFrame
        badHeader[0] = 0
        XCTAssertNil(AllpowersPacket.decode(badHeader))
        var badLength = statusFrame
        badLength[5] += 1
        XCTAssertNil(AllpowersPacket.decode(badLength))
        XCTAssertNil(AllpowersPacket.decode(notification(0x01, [0, 101, 0, 0, 0, 0, 0, 0]))) // battery > 100
        XCTAssertNil(AllpowersPacket.decode([0xA5, 0x65]))
        XCTAssertEqual(AllpowersPacket.decode(notification(0x7E, [1, 2])), .other(command: 0x7E))
    }

    func testCommandBytes() {
        XCTAssertEqual(AllpowersDriver.statusRequest, bytes("A5 65 B1 00 01 06 01 00 00 00 00 00"))
        // madninjaskillz's template with every output off.
        XCTAssertEqual(AllpowersDriver.outputCommand(dc: false, ac: false, light: false), bytes("A5 65 00 B1 01 01 00 00 71"))
        XCTAssertEqual(AllpowersDriver.outputCommand(dc: true, ac: false, light: false), bytes("A5 65 00 B1 01 01 00 01 70"))
        XCTAssertEqual(AllpowersDriver.outputCommand(dc: false, ac: true, light: false), bytes("A5 65 00 B1 01 01 00 02 73"))
        XCTAssertEqual(AllpowersDriver.outputCommand(dc: true, ac: true, light: true), bytes("A5 65 00 B1 01 01 00 23 52"))
        // The reference's checksum vector.
        XCTAssertEqual(AllpowersDriver.withXOR(bytes("A5 65 00 B1 01 01 00 03")).reduce(0, ^), 0)
    }

    func testStreamSplitJoinedAndNoisy() {
        var asm = AllpowersFrameAssembler()
        let data = [0x00, 0xA5, 0x11] + statusFrame + settingsFrame + stationStatus
        var packets: [AllpowersPacket] = []
        for i in stride(from: 0, to: data.count, by: 5) {
            packets += asm.feed(Array(data[i..<min(i + 5, data.count)]), now: t0)
        }
        XCTAssertEqual(packets.count, 3)
        XCTAssertTrue(asm.buffer.isEmpty)
    }

    func testStreamSkipsInvalidCandidate() {
        var asm = AllpowersFrameAssembler()
        var bad = statusFrame
        bad[8] = 200 // battery out of range, so the checksum fails too
        let packets = asm.feed(bad + statusFrame, now: t0)
        XCTAssertEqual(packets.count, 1)
        // An over-long length byte is not waited for.
        XCTAssertEqual(asm.feed(bytes("A5 65 00 00 00 C8 01") + stationStatus, now: t0).count, 1)
    }

    func testStreamDropsStalePartial() {
        var asm = AllpowersFrameAssembler()
        XCTAssertEqual(asm.feed(bytes("A5 65 00 00 00 80 01"), now: t0), [])
        XCTAssertEqual(asm.feed(stationStatus, now: t0.addingTimeInterval(3)).count, 1)
    }

    // MARK: Detection

    func testDetect() {
        func model(_ name: String) -> String? { AllpowersDriver.detect(Advertisement(name: name))?.model }
        XCTAssertEqual(model("R600"), "R600")
        XCTAssertEqual(model("ALLPOWERS R600 V2 1A2B"), "R600")
        XCTAssertEqual(model("AP R600"), "R600")
        XCTAssertEqual(model("VOLIX P1800 0F3C"), "VOLIX P1800")
        XCTAssertEqual(model("AP R1500 LITE"), "R1500 Lite")
        XCTAssertEqual(model("AP S300"), "S300")
        XCTAssertNil(model("AP S500"))       // other protocol
        XCTAssertNil(model("AP S700 V2"))    // other protocol
        XCTAssertEqual(model("ALLPOWERS"), "Power station")
        XCTAssertNil(model("POWER-7E83"))
        XCTAssertNil(AllpowersDriver.detect(Advertisement(name: "Smart Bulb", serviceUUIDs: ["FFF0"])))
        XCTAssertEqual(AllpowersDriver.detect(Advertisement(name: "R600", serviceUUIDs: ["FFF0"]))?.brand, .allpowers)
        XCTAssertEqual(batteryCapacity("R600"), 299)
    }

    // MARK: Driver

    func testReadingAndVerifiedSwitching() throws {
        let d = try AllpowersDriver(station: AllpowersDriver.detect(Advertisement(name: "R600"))!, secret: nil)
        XCTAssertEqual(try d.start(now: t0), [.ready, .send(AllpowersDriver.statusRequest, withResponse: true)])
        XCTAssertEqual(d.poll(now: t0.addingTimeInterval(5)), [])

        // Status only: readable, not yet switchable (the revision is unknown).
        var events = try d.receive(Array(stationStatus[0..<6]), now: t0)
        events += try d.receive(Array(stationStatus[6...]), now: t0)
        guard case .reading(let r) = events.first, events.count == 1 else { return XCTFail() }
        XCTAssertEqual(r.brand, .allpowers)
        XCTAssertEqual(r.model, "R600")
        XCTAssertEqual(r.soc, 50)
        XCTAssertEqual(r.acIn, 100)
        XCTAssertEqual(r.dcOut, 50) // all outputs off: the small draw is not AC
        XCTAssertEqual(r.acOut, 0)
        XCTAssertEqual(r.acOn, false)
        XCTAssertNil(r.reportedEta) // charging: remaining time is not used
        XCTAssertEqual(r.canSwitch, [])
        XCTAssertThrowsError(try d.setOutput(.ac, on: true, now: t0))

        // Settings report hardware 0.3: switching unlocks.
        guard case .reading(let r2) = try d.receive(settingsFrame, now: t0).first else { return XCTFail() }
        XCTAssertEqual(r2.canSwitch, [.ac, .dc])
        XCTAssertEqual(try d.setOutput(.ac, on: true, now: t0),
                       [.send(bytes("A5 65 00 B1 01 01 00 02 73"), withResponse: true),
                        .send(AllpowersDriver.statusRequest, withResponse: true)])

        // Discharging with AC and DC on: time to empty, output counted as AC.
        let discharging = notification(0x01, [0x03, 80, 0, 0, 0x00, 0xC8, 0x00, 0x5A])
        guard case .reading(let r3) = try d.receive(discharging, now: t0).first else { return XCTFail() }
        XCTAssertEqual(r3.acOut, 200)
        XCTAssertNil(r3.dcOut)
        XCTAssertEqual(r3.dcOn, true)
        XCTAssertEqual(r3.reportedEta, .toEmpty(minutes: 90))
        // DC off keeps AC on; turning on what is on sends nothing.
        XCTAssertEqual(try d.setOutput(.dc, on: false, now: t0).first,
                       .send(bytes("A5 65 00 B1 01 01 00 02 73"), withResponse: true))
        XCTAssertEqual(try d.setOutput(.ac, on: true, now: t0), [])

        XCTAssertEqual(d.poll(now: t0.addingTimeInterval(25)), [.send(AllpowersDriver.statusRequest, withResponse: true)])
    }

    func testLightIsPreservedAndUnknownFlagsBlockWrites() throws {
        let d = try AllpowersDriver(station: AllpowersDriver.detect(Advertisement(name: "VOLIX P1800"))!, secret: nil)
        _ = try d.start(now: t0)
        _ = try d.receive(settingsFrame, now: t0)
        _ = try d.receive(notification(0x01, [0x10, 60, 0, 0, 0, 5, 0, 30]), now: t0) // light on
        // Light status 0x10 becomes command bit 0x20.
        XCTAssertEqual(try d.setOutput(.dc, on: true, now: t0).first,
                       .send(AllpowersDriver.outputCommand(dc: true, ac: false, light: true), withResponse: true))
        guard case .reading(let r) = try d.receive(notification(0x01, [0x40, 60, 0, 0, 0, 5, 0, 30]), now: t0).first
        else { return XCTFail() }
        XCTAssertEqual(r.canSwitch, [])
        XCTAssertThrowsError(try d.setOutput(.dc, on: true, now: t0))
    }

    func testUnverifiedModelIsReadOnly() throws {
        let d = try AllpowersDriver(station: AllpowersDriver.detect(Advertisement(name: "AP S300"))!, secret: nil)
        _ = try d.start(now: t0)
        _ = try d.receive(settingsFrame, now: t0)
        guard case .reading(let r) = try d.receive(statusFrame, now: t0).first else { return XCTFail() }
        XCTAssertEqual(r.canSwitch, [])
        XCTAssertEqual(r.soc, 73)
        XCTAssertThrowsError(try d.setOutput(.ac, on: false, now: t0))
    }

    func testOldRevisionIsReadOnly() throws {
        let d = try AllpowersDriver(station: AllpowersDriver.detect(Advertisement(name: "R600"))!, secret: nil)
        _ = try d.start(now: t0)
        _ = try d.receive(notification(0x03, [0x02, 2, 0, 0, 0x02, 0x10]), now: t0)
        guard case .reading(let r) = try d.receive(statusFrame, now: t0).first else { return XCTFail() }
        XCTAssertEqual(r.canSwitch, [])
    }
}
