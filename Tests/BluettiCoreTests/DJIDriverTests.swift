// Vectors come from zuyan9/ha-dji-power-ble (0BSD): tests/test_duml.py,
// tests/test_device.py, tests/test_accessory_duml.py and
// tests/test_settings_report_ack.py. Captured frames are marked as such there.
import XCTest
@testable import BluettiCore

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private func unhex(_ text: String) -> [UInt8] {
    DJIDuml.hexBytes(text.replacingOccurrences(of: " ", with: ""))
}

private func tlv(_ tag: UInt16, _ value: [UInt8]) -> [UInt8] {
    DJIDuml.le16(Int(tag)) + DJIDuml.le16(value.count) + value
}

private let pairKey = String(repeating: "ab", count: 16)
private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// A frame from the station to the app.
private func fromStation(_ command: UInt8, _ payload: [UInt8], sequence: UInt16 = 0x2000,
                         flags: UInt8 = 0x00) -> [UInt8] {
    DJIFrame(source: 0xAB, destination: 0x02, sequence: sequence, flags: flags, commandSet: 0x5A,
             commandID: command, payload: payload).encode()
}

/// Decodes the frames a driver asked to write.
private func sent(_ events: [DriverEvent]) -> [DJIFrame] {
    events.compactMap {
        if case .send(let bytes, let withResponse) = $0 {
            XCTAssertTrue(withResponse)
            return DJIFrame.decode(bytes)
        }
        return nil
    }
}

private func readings(_ events: [DriverEvent]) -> [Reading] {
    events.compactMap { if case .reading(let r) = $0 { return r } else { return nil } }
}

// Captured Power 1000 V2 keyed settings (test_duml.py CAPTURED_KEYED_CONFIG): AC off, no rules.
private let capturedKeyedConfig = unhex(
    "02000000000010005bf2f2779e0100000000000000103500434e00000f010130312e3030"
    + "2e313130300000000000000130332e30332e303030300000000000000004000000000084"
    + "03000000000210010001051018006400000046000000640000000f000000000000000000"
    + "00000610040000025000071016000002002003000000000000c800000000000000050104"
    + "09100400000200000a1000000b1000000c100d000000000000000000c0a80000000d1007"
    + "0014100300020102151002005cfe")

// Captured 0x61 report (test_duml.py CAPTURED_REPORT): 47 %, 5940 min, discharging, USB-C 1 W.
private let capturedReport = unhex(
    "0100100059f2f2779e010000000000004030090007003035303031330010302600"
    + "0000343931353037622d616435382d346164372d626539322d3264323138306430"
    + "333862640020300c005c123417025c120000ce0901303025000100000031301d00"
    + "3230190003333014003430100001040001000000003830000035300000")

/// Rules record "1e00efffff3f" (DJI Home's own declaration): rules 0-3 and 5-29, so 11 and 21 are set.
private let allRules = [UInt8]([0x0C, 0x00]) + Array("1e00efffff3f".utf8)

final class DJIDumlTests: XCTestCase {
    func testEncodeMatchesCapturedAuthRequest() {
        let frame = DJIFrame(source: 0x02, destination: 0xAB, sequence: 0x2711, flags: 0x20, commandSet: 0x5A,
                             commandID: 0x6A, payload: [0x00])
        XCTAssertEqual(hex(frame.encode()), "550e046602ab1127205a6a00ce38")
        XCTAssertEqual(DJIFrame.decode(frame.encode()), frame)
    }

    func testBadChecksumsAreRejected() {
        var frame = unhex("550e046602ab1127205a6a00ce38")
        frame[12] ^= 1
        XCTAssertNil(DJIFrame.decode(frame))
        frame = unhex("550e046602ab1127205a6a00ce38")
        frame[3] ^= 1
        XCTAssertNil(DJIFrame.decode(frame))
    }

    func testStreamReassemblesFragmentsAndRecoversAfterNoise() {
        let first = DJIFrame(source: 2, destination: 0xAB, sequence: 1, flags: 0x20, commandSet: 0x5A,
                             commandID: 0x6A, payload: [0]).encode()
        let second = DJIFrame(source: 0xAB, destination: 2, sequence: 2, flags: 0, commandSet: 0x5A,
                              commandID: 0x61, payload: Array("payload".utf8)).encode()
        var stream = DJIFrameStream()
        XCTAssertEqual(stream.feed(Array("noise".utf8) + first.prefix(5)), [])
        let frames = stream.feed(Array(first.dropFirst(5)) + Array("bad".utf8) + second)
        XCTAssertEqual(frames.map(\.sequence), [1, 2])
    }

    func testPower1000CipherKnownAnswers() throws {
        let vectors: [([UInt8], String)] = [
            (unhex("0011223344"), "5748f5445a84623c2347b1f9fcbde0f5"),
            (unhex("0100000000"), "dce7729163478147e55088f405885904"),
            (Array(0..<16), "1d8457d6affce4d410217549ad683a7fa9d9eda83a8a41cec0450d2cfd1d2b3d"),
            (Array(0..<38), "1d8457d6affce4d410217549ad683a7f4f0dab801eba83c08939050c1de81f68"
                + "8f3d0366a135382f3666b65324c1e0c0"),
        ]
        for (plain, cipher) in vectors {
            XCTAssertEqual(hex(try DJIDuml.encryptPower1000(plain)), cipher)
            XCTAssertEqual(try DJIDuml.decryptPower1000(unhex(cipher)), plain)
        }
    }

    func testCorruptPaddingBeforeTheLastByteIsRejected() {
        var cipher = unhex("1d8457d6affce4d410217549ad683a7fa9d9eda83a8a41cec0450d2cfd1d2b3d")
        cipher[14] ^= 1
        XCTAssertThrowsError(try DJIDuml.decryptPower1000(cipher))
        XCTAssertThrowsError(try DJIDuml.decryptPower1000(Array(repeating: 0, count: 15)))
    }

    func testPower1000AuthFrameKeepsCiphertextAndWireMetadata() throws {
        let wire = unhex("551d04dfab020110865a6a5748f5445a84623c2347b1f9fcbde0f5bb2e")
        let frame = try XCTUnwrap(DJIFrame.decode(wire))
        XCTAssertEqual(frame.flags, 0x86)
        XCTAssertEqual(frame.encryptionType, 0x06)
        XCTAssertTrue(frame.isResponse)
        XCTAssertEqual(frame.sequence, 4097)
        XCTAssertEqual(try DJIDuml.decryptPower1000(frame.payload), unhex("0011223344"))
        XCTAssertEqual(frame.encode(), wire)
    }

    func testKeyedHeaderAndGetPayload() {
        XCTAssertEqual(hex(DJIDuml.keyedHeader(timestampMs: 1000)), "00001000e80300000000000000000000")
        XCTAssertEqual(DJIDuml.getPayload(DJIDuml.initialConfigKeys),
                       unhex("00 00 10 02 10 05 10 06 10 0c 10 0d 10 0e 10 15 10"))
    }

    func testTimestampMarkerDoesNotConfuseTheKeyedHeader() throws {
        // The timestamp holds 0x0010 at the offset a GET response's header marker uses.
        let payload = unhex("00001000000010009e01000000000000151002003c00")
        let prefixes: [[UInt8]] = [[], [0, 0, 0, 0], [1, 0, 0, 0], [2, 0, 0, 0], [3, 0, 0, 0]]
        for status in prefixes {
            XCTAssertEqual(try DJIDuml.keyedValues(status + payload)[0x15], [0x3C, 0x00])
        }
    }

    func testCapturedKeyedConfigSwitchRows() throws {
        let values = try DJIDuml.keyedValues(capturedKeyedConfig)
        XCTAssertEqual(try DJIDuml.parsePowerSwitches(values[0x0D]!), [.init(type: 2, seq: 1, sw: 2)])
        XCTAssertNil(values[0x0E])
        XCTAssertEqual(values[0x15], [0x5C, 0xFE]) // -420 min
    }

    func testRulesDecoding() throws {
        let cases: [(String, [Int])] = [
            ("11000f7001\0", [0, 1, 2, 3, 12, 13, 14, 16]),
            ("1e00efffff3f", [0, 1, 2, 3] + Array(5..<30)),
            ("0200ff", [0, 1]), ("0200fe", [1]), ("0000ff", []), ("0100", []), ("", []),
            ("0c000008", [11]), ("0b000008", []),
        ]
        for (text, expected) in cases {
            let value = DJIDuml.le16(text.utf8.count) + Array(text.utf8)
            XCTAssertEqual(try DJIDuml.parseRules(value), expected, text)
        }
        XCTAssertThrowsError(try DJIDuml.parseRules([0x05, 0x00] + Array("1e00".utf8)))
        XCTAssertThrowsError(try DJIDuml.parseRules([0x04, 0x00] + Array("zz00".utf8)))
    }

    func testCapturedReport() {
        let report = DJIDuml.parseReport(capturedReport)
        XCTAssertEqual(report.batteryPercent, 47)
        XCTAssertEqual(report.durationMin, 5940)
        XCTAssertEqual(report.timeType, 2)
        XCTAssertEqual(report.outputW, 1)
        XCTAssertEqual(report.inputW, 0)
        XCTAssertEqual(report.ports, [.init(group: 3, seq: 1, type: 4, switchState: 0, outputW: 1, inputW: 0)])
    }

    func testAcEditPreservesOtherRowsAndTails() throws {
        // test_accessory_duml.py test_ac_edit_preserves_shared_sdc_switch_rows
        let rows: [[UInt8]] = [[5, 2, 2] + Array("tail".utf8), [2, 1, 2] + Array("ac-tail".utf8), [6, 1, 1]]
        let current = rows.flatMap { tlv(0x1014, $0) }
        let payload = try DJIDuml.switchSetPayload(current: current, targets: [.init(type: 2, seq: 1, sw: 2)],
                                                   on: true, fullList: true, timestampMs: 0)
        let values = try DJIDuml.keyedValues(payload)
        XCTAssertEqual(values[0x0E], allRules)
        let written = try DJIDuml.parseTLVs(values[0x0D]!, strict: true)
        XCTAssertEqual(written.map(\.tag), [0x0D, 0x0D, 0x0D])
        XCTAssertEqual(written.map(\.value), [rows[0], [2, 1, 1] + Array("ac-tail".utf8), rows[2]])

        let single = try DJIDuml.switchSetPayload(current: current, targets: [.init(type: 2, seq: 1, sw: 2)],
                                                  on: false, fullList: false, timestampMs: 0)
        let singleRows = try DJIDuml.parseTLVs(try DJIDuml.keyedValues(single)[0x0D]!, strict: true)
        XCTAssertEqual(singleRows.map(\.value), [[2, 1, 2] + Array("ac-tail".utf8)])
    }

    func testDuplicateOrShortRowsAreInvalid() {
        XCTAssertThrowsError(try DJIDuml.parsePowerSwitches(tlv(0x1014, [2, 1, 1]) + tlv(0x1014, [2, 1, 2])))
        XCTAssertThrowsError(try DJIDuml.parsePowerSwitches(tlv(0x1014, [2, 1])))
        XCTAssertThrowsError(try DJIDuml.parsePowerSwitches(Array("bad".utf8)))
    }
}

final class DJIDriverTests: XCTestCase {
    func testDetectsKnownModelsAndIgnoresOtherDJIProducts() {
        let ad = Advertisement(name: "DJI Power", manufacturerData: unhex("aa08971110aabbccddeeff"))
        let station = DJIDriver.detect(ad)
        XCTAssertEqual(station?.brand, .dji)
        XCTAssertEqual(station?.model, "1000 V2")
        XCTAssertEqual(station?.secret, .djiPairKey)
        XCTAssertEqual(station?.info["bound"], "1")
        XCTAssertEqual(station?.info["mac"], "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(detectStation(ad)?.brand, .dji)

        let names: [UInt8: String] = [0x91: "1000", 0x97: "1000 V2", 0x98: "1000 Mini", 0x94: "2000",
                                      0x9E: "Auro 2000 Elite"]
        for (code, model) in names {
            XCTAssertEqual(DJIDriver.detect(Advertisement(manufacturerData: [0xAA, 0x08, code, 0x01]))?.model, model)
        }
        XCTAssertNil(DJIDriver.detect(Advertisement(manufacturerData: [0xAA, 0x08, 0xA0, 0x10]))) // e.g. a Romo
        XCTAssertNil(DJIDriver.detect(Advertisement(manufacturerData: [0xAB, 0x08, 0x97, 0x10])))
        XCTAssertEqual(DJIDriver.detect(Advertisement(name: "Power1000Mini-1234"))?.model, "1000 Mini")
        XCTAssertEqual(batteryCapacity("2000"), 2048)
    }

    func testPairKeyIsRequiredAndValidated() {
        let station = DetectedStation(brand: .dji, model: "2000", info: ["modelCode": "94"], secret: .djiPairKey)
        XCTAssertThrowsError(try DJIDriver(station: station, secret: nil)) {
            XCTAssertEqual($0 as? DriverError, DriverError("DJI pair key needed"))
        }
        XCTAssertThrowsError(try DJIDriver(station: station, secret: "z" + String(repeating: "a", count: 31)))
        XCTAssertNoThrow(try DJIDriver(station: station, secret: " " + pairKey.uppercased() + "\n"))
    }

    private func plainDriver() throws -> DJIDriver {
        let station = DetectedStation(brand: .dji, model: "2000", info: ["modelCode": "94"], secret: .djiPairKey)
        return try DJIDriver(station: station, secret: pairKey.uppercased())
    }

    /// Runs the plaintext handshake and returns the driver in the ready state.
    private func readyDriver() throws -> DJIDriver {
        let driver = try plainDriver()
        let bind = sent(try driver.start(now: now))
        _ = try driver.receive(fromStation(0x6A, unhex("0011223344"), sequence: bind[0].sequence, flags: 0x80),
                               now: now)
        _ = try driver.receive(fromStation(0x6A, [0], sequence: bind[0].sequence + 1, flags: 0x80), now: now)
        return driver
    }

    func testPlaintextHandshake() throws {
        let driver = try plainDriver()
        let bind = sent(try driver.start(now: now))
        XCTAssertEqual(bind.count, 1)
        XCTAssertEqual(bind[0].flags, 0x20)
        XCTAssertEqual(bind[0].commandID, 0x6A)
        XCTAssertEqual(bind[0].sequence, 0x1001)
        XCTAssertEqual(bind[0].payload, [0x00])
        XCTAssertEqual([bind[0].source, bind[0].destination], [0x02, 0xAB])

        // Challenge 11223344 is echoed with the lower-case pair key and a NUL.
        let check = sent(try driver.receive(fromStation(0x6A, unhex("0011223344"), sequence: 0x1001, flags: 0x80),
                                            now: now))
        XCTAssertEqual(check.count, 1)
        XCTAssertEqual(check[0].payload, [0x01, 0x11, 0x22, 0x33, 0x44] + Array(pairKey.utf8) + [0x00])
        XCTAssertEqual(check[0].payload.count, 38)

        let done = try driver.receive(fromStation(0x6A, [0], sequence: 0x1002, flags: 0x80), now: now)
        XCTAssertEqual(done.first, .ready)
        XCTAssertEqual(sent(done).first?.commandID, 0x60)
        XCTAssertEqual(sent(done).first?.payload, unhex("00 00 10 02 10 05 10 06 10 0c 10 0d 10 0e 10 15 10"))
    }

    func testStatus03RetriesOnceThenFails() throws {
        let driver = try plainDriver()
        _ = try driver.start(now: now)
        _ = try driver.receive(fromStation(0x6A, unhex("0011223344"), sequence: 0x1001, flags: 0x80), now: now)
        let retry = sent(try driver.receive(fromStation(0x6A, [3, 0, 0, 0, 0] + Array("extension".utf8),
                                                        sequence: 0x1002, flags: 0x80), now: now))
        XCTAssertEqual(retry.map(\.payload), [[0x00]])
        let second = sent(try driver.receive(fromStation(0x6A, unhex("0055667788"), sequence: 0x1003, flags: 0x80),
                                             now: now))
        XCTAssertEqual(second[0].payload, [0x01, 0x55, 0x66, 0x77, 0x88] + Array(pairKey.utf8) + [0x00])
        let failed = try driver.receive(fromStation(0x6A, [3, 0, 0, 0, 0], sequence: 0x1004, flags: 0x80), now: now)
        guard case .failed(let text) = failed.first else { return XCTFail("expected failure, got \(failed)") }
        XCTAssertTrue(text.contains("status 03"))
    }

    func testInvalidChallengeFailsWithoutSendingTheKey() throws {
        let driver = try plainDriver()
        _ = try driver.start(now: now)
        let events = try driver.receive(fromStation(0x6A, [1, 0, 0, 0, 0], sequence: 0x1001, flags: 0x80), now: now)
        XCTAssertEqual(sent(events), [])
        guard case .failed = events.first else { return XCTFail("expected failure") }
    }

    func testPower1000EncryptsTheHandshake() throws {
        let station = try XCTUnwrap(DJIDriver.detect(Advertisement(manufacturerData: [0xAA, 0x08, 0x91, 0x10])))
        let driver = try DJIDriver(station: station, secret: pairKey)
        let bind = sent(try driver.start(now: now))
        XCTAssertEqual(bind[0].flags, 0x26)
        XCTAssertEqual(bind[0].payload.count, 16)
        XCTAssertEqual(try DJIDuml.decryptPower1000(bind[0].payload), [0x00])

        // Known-answer encrypted challenge response (test_duml.py POWER_1000_AUTH_FRAME), sequence 0x1001.
        let challenge = unhex("551d04dfab020110865a6a5748f5445a84623c2347b1f9fcbde0f5bb2e")
        let check = sent(try driver.receive(challenge, now: now))
        XCTAssertEqual(check[0].flags, 0x26)
        XCTAssertEqual(check[0].payload.count, 48)
        XCTAssertEqual(try DJIDuml.decryptPower1000(check[0].payload),
                       [0x01, 0x11, 0x22, 0x33, 0x44] + Array(pairKey.utf8) + [0x00])

        let done = try driver.receive(fromStation(0x6A, try DJIDuml.encryptPower1000([0, 0, 0, 0, 0]),
                                                  sequence: 0x1002, flags: 0x86), now: now)
        XCTAssertEqual(done.first, .ready)
    }

    func testCapturedReportBecomesAReading() throws {
        let driver = try readyDriver()
        let wire = fromStation(0x61, capturedReport)
        // Split across notifications at an odd boundary.
        XCTAssertEqual(try driver.receive(Array(wire.prefix(30)), now: now), [])
        let reading = try XCTUnwrap(readings(try driver.receive(Array(wire.dropFirst(30)), now: now)).first)
        XCTAssertEqual(reading.brand, .dji)
        XCTAssertEqual(reading.model, "2000")
        XCTAssertEqual(reading.soc, 47)
        XCTAssertEqual(reading.reportedEta, .toEmpty(minutes: 5940))
        XCTAssertEqual(reading.acIn, 0)
        XCTAssertEqual(reading.dcIn, 0)
        XCTAssertEqual(reading.acOut, 0)
        XCTAssertEqual(reading.dcOut, 1)
        XCTAssertNil(reading.acOn)
        XCTAssertEqual(reading.canSwitch, [])
        // The same values again emit nothing.
        XCTAssertEqual(readings(try driver.receive(wire, now: now.addingTimeInterval(5))), [])
    }

    func testPowerGroupsMapToInputsAndOutputs() throws {
        let driver = try readyDriver()
        func port(_ seq: UInt8, _ type: UInt8, out: Int, in input: Int) -> [UInt8] {
            tlv(0x3034, [seq, type, 1] + DJIDuml.le16(out) + DJIDuml.le16(input) + [0])
        }
        func group(_ type: UInt8, _ ports: [UInt8]) -> [UInt8] { tlv(0x3032, [type] + tlv(0x3033, ports)) }
        let groups = group(1, port(1, 1, out: 0, in: 500)) + group(2, port(1, 2, out: 300, in: 0))
            + group(3, port(1, 4, out: 20, in: 60) + port(1, 3, out: 5, in: 0))
            + group(5, port(1, 7, out: 40, in: 0)) + group(4, port(1, 5, out: 0, in: 200))
        // Battery record: 80 %, 45 min, time type 1 (recharging).
        let battery = tlv(0x3020, DJIDuml.le16(8000) + DJIDuml.le16(45) + [1] + DJIDuml.le16(8000) + [0, 0])
        let power = tlv(0x3030, DJIDuml.le16(365) + DJIDuml.le16(760) + tlv(0x3031, groups))
        let reading = try XCTUnwrap(readings(try driver.receive(
            fromStation(0x61, DJIDuml.keyedHeader(timestampMs: 1) + battery + power), now: now)).first)
        XCTAssertEqual(reading.soc, 80)
        XCTAssertEqual(reading.reportedEta, .toFull(minutes: 45))
        XCTAssertEqual(reading.acIn, 500)
        XCTAssertEqual(reading.dcIn, 260)
        XCTAssertEqual(reading.acOut, 300)
        XCTAssertEqual(reading.dcOut, 65)
    }

    func testSettingsReportIsAcknowledgedAndGivesSwitches() throws {
        let driver = try readyDriver()
        let events = try driver.receive(fromStation(0x62, capturedKeyedConfig, sequence: 0x1234, flags: 0x40),
                                        now: now)
        let ack = try XCTUnwrap(sent(events).first)
        XCTAssertEqual([ack.source, ack.destination], [0x02, 0xAB])
        XCTAssertEqual(ack.sequence, 0x1234)
        XCTAssertEqual(ack.flags, 0x80)
        XCTAssertEqual([ack.commandSet, ack.commandID], [0x5A, 0x62])
        XCTAssertEqual(ack.payload, [0x01])
        let reading = try XCTUnwrap(readings(events).first)
        XCTAssertEqual(reading.acOn, false)
        XCTAssertEqual(reading.canSwitch, []) // rules not reported yet
        XCTAssertThrowsError(try driver.setOutput(.ac, on: true, now: now))

        // Rules arrive in a later settings report (as on the Power 1000 V2).
        let rules = DJIDuml.keyedPayload([(0x0E, allRules)], timestampMs: 1)
        let later = try driver.receive(fromStation(0x62, rules, sequence: 0x1235, flags: 0x40), now: now)
        XCTAssertEqual(readings(later).first?.canSwitch, [.ac])
    }

    func testAcSwitchReadsFreshThenWritesThenReadsBack() throws {
        let driver = try readyDriver()
        let config = DJIDuml.keyedPayload([(0x0D, tlv(0x1014, [2, 1, 2])), (0x0E, allRules)], timestampMs: 1)
        _ = try driver.receive(fromStation(0x62, config, flags: 0x40), now: now)

        let read = sent(try driver.setOutput(.ac, on: true, now: now))
        XCTAssertEqual(read.map(\.commandID), [0x60])
        XCTAssertEqual(read[0].payload, unhex("00 0d 10 0e 10"))

        // GET response: u32 status 0, header, then the requested records.
        let response = [0, 0, 0, 0] + config
        let set = sent(try driver.receive(fromStation(0x60, response, sequence: read[0].sequence, flags: 0x80),
                                          now: now))
        XCTAssertEqual(set.map(\.commandID), [0x63])
        let expected = DJIDuml.keyedHeader(timestampMs: 1_800_000_000_000)
            + unhex("0d 10 0700 0d00 0300 020101") + [0x0E, 0x10, 0x0E, 0x00] + allRules
        XCTAssertEqual(hex(set[0].payload), hex(expected))

        let ackPayload = DJIDuml.keyedPayload([(0x0D, [0, 0, 0, 0]), (0x0E, [0, 0, 0, 0])], timestampMs: 2)
        let readback = sent(try driver.receive(fromStation(0x63, ackPayload, sequence: set[0].sequence, flags: 0x80),
                                               now: now))
        XCTAssertEqual(readback.map(\.payload), [unhex("00 0d 10")])

        let on = DJIDuml.keyedPayload([(0x0D, tlv(0x1014, [2, 1, 1]))], timestampMs: 3)
        let events = try driver.receive(fromStation(0x60, [0, 0, 0, 0] + on, sequence: readback[0].sequence,
                                                    flags: 0x80), now: now)
        XCTAssertEqual(readings(events).first?.acOn, true)
    }

    func testDcSwitchWritesOneRowAtATimeWithoutTheFullListRule() throws {
        let driver = try readyDriver()
        let rows = tlv(0x1014, [2, 1, 1]) + tlv(0x1014, [7, 1, 1]) + tlv(0x1014, [4, 1, 1])
            + tlv(0x1014, [5, 1, 1])
        // Rule 11 offers USB switches; rule 21 is clear, so each SET carries one row.
        let rules = DJIDuml.le16(8) + Array("0c000008".utf8)
        let config = DJIDuml.keyedPayload([(0x0D, rows), (0x0E, rules)], timestampMs: 1)
        let first = try driver.receive(fromStation(0x62, config, flags: 0x40), now: now)
        XCTAssertEqual(readings(first).first?.canSwitch, [.ac, .dc])
        XCTAssertEqual(readings(first).first?.dcOn, true)

        let read = sent(try driver.setOutput(.dc, on: false, now: now))
        let set1 = sent(try driver.receive(fromStation(0x60, [0, 0, 0, 0] + config, sequence: read[0].sequence,
                                                       flags: 0x80), now: now))
        let ack = DJIDuml.keyedPayload([(0x0D, [0, 0, 0, 0]), (0x0E, [0, 0, 0, 0])], timestampMs: 2)
        let set2 = sent(try driver.receive(fromStation(0x63, ack, sequence: set1[0].sequence, flags: 0x80), now: now))
        let written = try [set1[0], set2[0]].map {
            try DJIDuml.parseTLVs(try DJIDuml.keyedValues($0.payload)[0x0D]!, strict: true).map(\.value)
        }
        // Car outlet, then USB-C; the SDC port is left alone.
        XCTAssertEqual(written, [[[7, 1, 2]], [[4, 1, 2]]])
        let readback = sent(try driver.receive(fromStation(0x63, ack, sequence: set2[0].sequence, flags: 0x80),
                                               now: now))
        XCTAssertEqual(readback.map(\.payload), [unhex("00 0d 10")])
    }

    func testPollSendsNothing() throws {
        XCTAssertEqual(try readyDriver().poll(now: now), [])
    }
}
