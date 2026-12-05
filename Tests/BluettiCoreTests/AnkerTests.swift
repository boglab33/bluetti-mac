// Anker SOLIX driver tests.
//
// Frames, keys and expected values come from flip-dots/SolixBLE's tests
// (tests/const.py, test_constructs.py, test_advertisement.py, test_factory.py,
// test_devices.py, test_routing.py, tests/devices/*.py; MIT License,
// Copyright (c) 2026 Harvey Lelliott) — captured from a C1000(X) and a Prime
// charger, with their pinned P-256 keys and clocks — and from
// northmendo/anker-solix-ble (tests/fixtures/sample_telemetry.txt,
// tests/test_protocol.py; MIT License, Copyright (c) 2026 northmendo).
import XCTest
@testable import BluettiCore

private func bytes(_ hex: String) -> [UInt8] { ankerHex(hex) }
private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

/// The frames a driver asked to write, as hex.
private func sent(_ events: [DriverEvent]) -> [String] {
    events.compactMap { if case let .send(b, _) = $0 { return hex(b) } else { return nil } }
}

private func readings(_ events: [DriverEvent]) -> [Reading] {
    events.compactMap { if case let .reading(r) = $0 { return r } else { return nil } }
}

// MARK: Recorded Solix (C1000X) negotiation, plain outer — tests/const.py

private let solixKey = bytes("7dfbea61cd95cee49c458ad7419e817f1ade9a66136de3c7d5787af1458e39f4")
/// Timestamp 42ad8c69 (LE) the tests pin.
private let solixNow = Date(timeIntervalSince1970: 0x698C_AD42)
private let fallbackTZ = "GMT0BST,M3.5.0/1,M10.5.0"
/// Shared secret of the recorded exchange (computed with Python `cryptography`).
private let solixSecret = bytes("0c4d9db9ef376fcfe627b9b73089eda514315d4bf67fb7eb299f2894ef7a059c")

private let solixExchange: [(request: String, reply: String?)] = [
    ("ff0936000300010001a10442ad8c69a22462326463306231372d623735642d346162662d626136652d656337633939376332336537b9",
     "ff090e00030001080100a1010152"),
    ("ff093d000300010003a10442ad8c69a22462326463306231372d623735642d346162662d626136652d656337633939376332336537a30120a40200f064",
     "ff091b00030001080300a10102a202fd00a30144a40101a50102ff"),
    ("ff0936000300010029a10442ad8c69a22462326463306231372d623735642d346162662d626136652d65633763393937633233653791",
     "ff093800030001082900a10103a2054553503332a307302e302e302e33a41041504339464530453237333030323735a506f49d8a104e0c9a"),
    ("ff0940000300010005a10442ad8c69a22462326463306231372d623735642d346162662d626136652d656337633939376332336537a30120a40200f0a50140fb",
     "ff090b00030001080500f2"),
    ("ff094c000300010021a140060ea168f232aedb37fb2d120c49180329ac72ab5ec3eb8fd30a2f252dc5e151dabccd9b1dc1e288704ca760a0d8c918e5c94823a1f609a4bf07fb4c33ee219085",
     "ff094d00030001082100a140b2ade5cac4f4a0c1307e44a0e9c5363cb21e4c8485ee324c23be949fa5d5929a75e57da3207c948a0c366ca9ea1ab2cb8e57d2d046a6ebefe5d96adb5d4cb35039"),
    ("ff095a00030001402222c97d5c5bf02e0b43c62c864817cd38b9fd152113728513cc88bc4a1b4de3060868d9deacb562ca59a369397627effb179b08be8ba760943b24407712c55e6bb59f3ae7c142a726d0f46a149eeaded44b",
     nil),
]

// MARK: Recorded Prime negotiation, encrypted outer — tests/const.py

private let primeKey = bytes("754744d72984c378bc4fa77d7fcdf6bbb6d9df119fa9be4948eb8a3b4cd6071f")
private let primeNow = Date(timeIntervalSince1970: 0x69B5_79EF)
private let primeToken = "79ebed35-dc9c-4904-b40c-72c4e863aa10"
private let primeSecret = bytes("09486817d949a232b58b47a43cc72d045a617a26f3999d30e1d27e38eae52265")

private let primeExchange: [(request: String, reply: String)] = [
    ("ff09200003000140010a82d0ab535303e3aa9f0c2f9c868465bc8476f556fb7d",
     "ff091e000300014801ab273ed3e27270c3f4d676ac7d69a00572793732a6"),
    ("ff09270003000140030a82d0ab53538ab3de100ac9bb87a0b8e36c1dd8167a9c25a9839d9a14d5",
     "ff092b000300014803ab273ed0443800b35db54c6d4a6ec3d48171a04ea7ebce8bf749e5e48c5d991a5e67"),
    ("ff09200003000140290a82d0ab535303e3aa9f0c2f9c868465bc8476f556fb55",
     "ff0958000300014829ab273ed144326ada9fc66fa02508c5ddf549ade014d1eeb252fea1057c15b00985ab8a724fa3830e8e5b27acbaa1224fd2172c0439d27aaf9e62a66bda5c41c424f23c5c8d7df8d3b89422ddff2266"),
    ("ff092d0003000140050a82d0ab53538ab3de100ae04aca6791257881a90164eac7460450e0c82f2c03de4f9604",
     "ff091b000300014805abab709a595a803dd04246b78a927453cf65"),
    ("ff095c0003000140210ac6ea31e4300bb2877d6ddeb628b0d7be8d768333f00ceab5454d20fbd97e091457b1f3b6efb6511eb9e98ac2b2c46eee211ae359ad246e1ae9886b4a29e41eddd5a5064d8b9ffdbfb43eb6b8e307fcde9de7",
     "ff095d000300014821ab277fc01de436d341de628c79c1384d0aea25ce030622fa3ca0808ce5d1b7365ec1b1753a11ab78fba3ca07dda95cd57c93d1267b1222bef9908f7633a758ab924eba63ee01e715be5b9c3b082e6d81c2204241"),
    ("ff094000030001402257ec76586f3500c8f858e0ba047f237f4e2ed8c50d2f39ba3587e4010275bea22242936f08784271e19d67a6275ff6bb50577acec0a068",
     "ff091b000300014822f60b45600839b2c171b33dc5790ed64ae32d"),
    ("ff094600030001402757ec76586f3501e8cf6185d8c4035707377af9af3a2e40b02b86e7531974f1c22440de6e43705566b77cf940280d70e86b1fa915ab5a360040237091b9",
     "ff091b000300014827f60b45600839b2c171b33dc5790ed64ae328"),
]

// MARK: Decrypted telemetry payloads — test_devices.py

private let c1000ACLoad = "a10131a2050300000000a3050300000000a403020800a503020000a60302d203a703020000a803020000a903020000aa03020000ab03020000ac03020000ad03020000ae03020000af03020000b00302d303b103020000b203020000b30302a600b403020000b50302ff01b60302ff01b703020000b803029a00b903020000ba0302a600bb03020100bc020100bd02011abe020100bf020101c0020100c102014fc2020100c3020164c4020100c5020100c6020100c7020100c8020100c9020100ca020100cb020100cc020100cd020100ce020100cf020100d0110041504339464530453237333030323735e5020100"
private let c1000Idle = "a10131a2050300000000a3050300000000a403026b06a503020000a603020000a703020000a803020000a903020000aa03020000ab03020000ac03020000ad03020000ae03020000af03020000b003020100b103020000b203020000b30302a600b403020000b503020000b60302ff01b703020000b803029a00b903020000ba0302a600bb03020000bc020100bd020117be020100bf020101c0020100c1020157c2020100c3020164c4020100c5020100c6020100c7020100c8020100c9020100ca020100cb020100cc020100cd020100ce020100cf020100d0110041504339464530453237333030323735e5020100"
private let c300USBLoad = "a10131a2050300000000a3050300000000a403021200a503020000a603025300a703020900a803022000a903021000aa03020000ab03020000ac03020000ad03020000ae03028c00af03020000b003020000b103021b04b20302fc01b30302fc01b403021c00b503027b00b603021b04b7020101b8020100b9020124ba020101bb020164bc020164bd020101be020101bf020101c0020101c1020100c2020100c3020100c4020100c51100415a5653424a30453339323030303438c603024a01c70302a005c803022c01c903023c00ca03020000cb020101cc020100cd020102ce020132cf020100d0020100d1020101"
private let c300Passthrough = "a10131a2050300000000a3050300000000a40302ffffa503020000a603025400a703020000a803020000a903020000aa03020100ab03020000ac03020000ad03020000ae03025500af03020000b003020100b103021b04b20302fc01b30302fc01b403021c00b503027b00b603021b04b7020101b8020100b9020124ba020100bb020164bc020164bd020100be020100bf020100c0020101c1020100c2020100c3020100c4020100c51100415a5653424a30453339323030303438c603024a01c70302a005c803022c01c903023c00ca03020000cb020101cc020100cd020102ce020132cf020100d0020100d1020101"
private let c1000Gen2DCOn = "a10134a221062011415043444b39363146333734303032393000054131373633060201010100a30b0400000000b0040058dc00a41b0400000000b0043201000000000000001e00010000000000640103a506041700646400a60a04000000000000ab2a64a70704000000010000a80404000000aa0404000000ab0404000000ac0404000000ae0404000000b20404010600d91a0400001964010000000100000000000000000000000000000000da18040000000000000000000001e00164057f00000000000000dc06040000000000f91d0406020101050005000000000005000500050300010000000000020200fa150401010101001f0300000000000000000000000000fd0e0031373634363538323735393838fe0503638c2e69f0"
private let c1000Gen2ACOn = "a10131a221062011415043444b39363047313631303033393000054131373633030401010100a30e0400000000b0040064cc00580200a41b0400000000580232010000000000f0003c00010000000100500a00a506042400396400a60a04000000000000ab2a39a70704010000000000a80404000000aa0404000000ab0404000000ac0404000000ae0404000000b20404000000d91a04000019500a0000000000000000000000000000000000000000da18040000000000000000000001e00164057f00000000000000dc06040000000000f91d0403040101060005000000000000000000090300010000000006090200fa15040101010100170300000000000000000000000000fd0e0031373832303439353930383637fe050369f4376a"
private let f2600ACCharging = "a10131a2050300000000a3050300000000a403020900a50302a405a603021801a703020000a803020000a903020000aa03020000ab03020000ac03020000ad03020000ae03020000af0302a405b003021801b103020000b203020000b303025a01b403022e01b503027400b603026c00b703020000b803027500b903020000ba03025a01bb03020100bc020102bd020122be020100bf020102c0020100c1020140c2020100c3020164c4020100c5020100c6020100c7020100c8020100c9020100ca020100cb020100cc020100cd020100ce020100cf020100d01100415a56334e4d30463038373030343131d10302a005d203020000d303021400d403023c00d503020000d603020000d7020101d8020100d9020103da02013cdb020100dc020100dd020101de020100f815040000000001000000000000000000000000000000fd0a0041313738315f354168fe0503372b136a"
private let f2600Solar = "a2050300000000a3050300000000a403028400a503020000a603020000a703022d00a803020000a903020000aa03020000ab03020500ac03020000ad03020000ae03029600af03029600b003023200b303026a00b903020000ba03026e00bb020100bc020101bd02011cbe020100bf020101c1020159c2020100c3020164c4020100c5020100c6020101c7020100c8020100c9020100ca020101cb020101cf020103d0110041313738314142434445464748323334"

/// A Solarbank 2's clear telemetry in three fragments (SolixBLE issue #1).
private let solarbankFragments = [
    "ff09fd0003010f840513a10131a2110041504347513830463038363030333530a302015ca4020102a503020000a6050301000524a705030000061fa8050300030208a9020100aa02011fab0503f8250000ac050308020000ad02015cae020100af020100b0050360670100b10503b86e0000b205036f830200b3050345670000b402010ab5020105b602010ab7050300000000b8020101b9020100ba050328000000bb020100bc050300000000bd050300000000be050300000000bf050300000000c0110000000000000000000000000000000000c1020100c203022003c4050308020000c5020100c6020101c703023200c8050300000000c9050315",
    "ff09fd0003010f84052300000000ca050300000000cb0503da0c0000cc0503a80c0000cd0503760c0000d2020100d3050308020000d4110000000000000000000000000000000000d503020000d6110000000000000000000000000000000000d703020000d8110000000000000000000000000000000000d903020000da110000000000000000000000000000000000db03020000dc110000000000000000000000000000000000dd03020000de110000000000000000000000000000000000df03020000e0020103e1020100e2020100e3020100e4020100e5020100e6020100e7020100e8020100e9020100ea020101fe0503c6423868fb05030099",
    "ff09260003010f840533000000fc160401010101000101010101000000000000000000000080",
]

/// 757 PowerHouse telemetry (tests/fixtures/sample_telemetry.txt).
private let powerHouseFrames = [
    "09ff00000101495e0000000000000000003300000035010000000000000000010003000000000100013901000000007000ca00670000006c007000010001270133000000000001010000000000414b45523030303030303030303030319a",
    "09ff00000101495e000000000000000000330000002a010000000000000000010003000000000100012e01000000007000ca00670000006c007000010001270133000000000001010000000000414b455230303030303030303030303184",
]

final class AnkerTests: XCTestCase {

    // MARK: Helpers

    private func station(_ model: String, outer: String? = nil) -> DetectedStation {
        var info = ["transport": "ff09"]
        if let outer { info["outer"] = outer }
        return DetectedStation(brand: .anker, model: model, info: info)
    }

    /// A driver with SolixBLE's pinned key, clock and time zone.
    private func pinned(_ model: String, outer: String, key: [UInt8]) throws -> AnkerDriver {
        let d = try AnkerDriver(station: station(model, outer: outer), secret: nil)
        d.makeKeyPair = { try! BluettiCrypto.keyPair(rawPrivateKey: key) }
        d.timeZone = TimeZone(secondsFromGMT: 0)!
        d.posixTimeZone = fallbackTZ
        return d
    }

    /// Runs the recorded C1000X negotiation; returns the driver and the events after the last reply.
    private func negotiatedSolix(_ model: String = "C1000") throws -> (AnkerDriver, [DriverEvent]) {
        let d = try pinned(model, outer: "plain", key: solixKey)
        var events = try d.start(now: solixNow)
        for step in solixExchange {
            XCTAssertEqual(sent(events).first, step.request)
            guard let reply = step.reply else { break }
            events = try d.receive(bytes(reply), now: solixNow)
        }
        return (d, events)
    }

    private func telemetryFrame(_ plain: String, secret: [UInt8], command: UInt16 = 0xC402) throws -> [UInt8] {
        let sealed = try AnkerCipher.cbcEncrypt(key: Array(secret[0..<16]), iv: Array(secret[16..<32]), bytes(plain))
        return AnkerFrame(pattern: [0x03, 0x01, 0x0F], command: command, payload: [0x11] + sealed).encoded()
    }

    private func reading(_ model: AnkerModel, _ payload: String) -> Reading {
        model.reading(AnkerTags(values: AnkerParams(parsing: bytes(payload)).values), now: solixNow)
    }

    // MARK: Framing

    func testFrameRoundTripAndChecksum() {
        let raw = bytes(solixExchange[0].request)
        let frame = AnkerFrame(bytes: raw)
        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?.pattern, [0x03, 0x00, 0x01])
        XCTAssertEqual(frame?.messageType, 0x001)
        XCTAssertEqual(frame?.encoded(), raw)
        var broken = raw
        broken[broken.count - 1] ^= 0x01
        XCTAssertNil(AnkerFrame(bytes: broken))
    }

    func testCommandBits() {
        // test_constructs.py::test_packet_command
        let cases: [(UInt16, Bool, Bool, UInt16)] = [
            (0x0001, false, false, 0x001), (0x0803, false, false, 0x803), (0x4827, false, true, 0x827),
            (0xC402, true, true, 0x402), (0xC900, true, true, 0x900), (0x4A00, false, true, 0xA00),
        ]
        for (cmd, fragmented, encrypted, type) in cases {
            let f = AnkerFrame(pattern: [3, 0, 1], command: cmd, payload: [])
            XCTAssertEqual(f.fragmented, fragmented)
            XCTAssertEqual(f.encrypted, encrypted)
            XCTAssertEqual(f.messageType, type)
        }
    }

    func testParamsStatusPrefix() {
        // test_constructs.py::test_status_prefix
        var p = AnkerParams(parsing: bytes("00a10101"))
        XCTAssertEqual(p.status, 0x00)
        XCTAssertEqual(p[0xA1], [0x01])
        p = AnkerParams(parsing: bytes("09a1021e00"))
        XCTAssertEqual(p.status, 0x09)
        XCTAssertEqual(p[0xA1], [0x1E, 0x00])
        p = AnkerParams(parsing: bytes("01"))
        XCTAssertEqual(p.status, 0x01)
        XCTAssertTrue(p.values.isEmpty)
        p = AnkerParams(parsing: bytes("a10121a2020101"))
        XCTAssertNil(p.status)
        XCTAssertEqual(p.values, [0xA1: [0x21], 0xA2: [0x01, 0x01]])
        XCTAssertEqual(hex(AnkerParams.encode([(0xA1, [0x21]), (0xA2, [0x01, 0x01])])), "a10121a2020101")
    }

    func testStreamSplitsJoinsAndResyncs() {
        let a = bytes(solixExchange[0].reply!), b = bytes(solixExchange[3].reply!)
        var s = AnkerFrameStream(kind: .solix)
        XCTAssertEqual(s.append(Array(a[0..<5])), [])
        XCTAssertEqual(s.append(Array(a[5...]) + b + [0xFF]), [a, b])
        // Junk and a frame with a bad checksum are skipped.
        var bad = a
        bad[6] ^= 0x10
        XCTAssertEqual(s.append([0x00, 0x13] + bad + a), [a])
    }

    func testFragmentsReassembleClearTelemetry() {
        // test_routing.py::test_clear_fragmented_telemetry_is_telemetry
        var parts = AnkerFragments()
        var whole: [UInt8]?
        for f in solarbankFragments {
            let frame = AnkerFrame(bytes: bytes(f))!
            XCTAssertTrue(frame.fragmented)
            XCTAssertFalse(frame.encrypted)
            whole = parts.add(frame)
        }
        let p = AnkerParams(parsing: whole ?? [])
        XCTAssertEqual(p[0xA2].map { String(decoding: $0.dropFirst(), as: UTF8.self) }, "APCGQ80F08600350")
        // A fragment out of order resets the buffer.
        var fresh = AnkerFragments()
        XCTAssertNil(fresh.add(AnkerFrame(bytes: bytes(solarbankFragments[1]))!))
        XCTAssertNil(fresh.add(AnkerFrame(bytes: bytes(solarbankFragments[2]))!))
    }

    // MARK: Advertisement and detection

    func testAdvertisementRecords() {
        // test_advertisement.py::test_parse_record
        let c1000g2 = AnkerAdvertRecord(bytes("02007f1d23a37000b118444b393604"))
        XCTAssertEqual(c1000g2?.mac, bytes("007f1d23a370"))
        XCTAssertEqual(c1000g2?.productType, 0xB118)
        XCTAssertEqual(c1000g2?.sku, "DK96")
        XCTAssertEqual(c1000g2?.capability, 0x04)
        let f3800 = AnkerAdvertRecord(bytes("01aabbccddeeff02b106373434"))
        XCTAssertEqual(f3800?.sku, "744")
        XCTAssertNil(f3800?.capability)
        XCTAssertEqual(AnkerAdvertRecord(bytes("01e8eeccc7011802010100000004"))?.sku, "")
        for malformed in ["01f49d8a", "03aa12deadb34500b402514a4204", "01aa12deadb34500b402ffffff04", "1fa63fcceee8"] {
            XCTAssertNil(AnkerAdvertRecord(bytes(malformed)), malformed)
        }
    }

    func testDetect() {
        let ff09 = ["FF09"]
        func detect(_ record: String?, _ name: String?, _ services: [String] = ff09) -> DetectedStation? {
            AnkerDriver.detect(Advertisement(name: name, manufacturerData: record.map { [0xFF, 0xFF] + bytes($0) },
                                             serviceUUIDs: services))
        }
        let g2 = detect("02007f1d23a37000b118444b393604", "SOLIX C1000X Gen 2")
        XCTAssertEqual(g2?.brand, .anker)
        XCTAssertEqual(g2?.model, "C1000 Gen 2")
        XCTAssertEqual(g2?.info["outer"], "encrypted")
        XCTAssertEqual(g2?.info["mac"], "00:7F:1D:23:A3:70")
        XCTAssertEqual(detect("01aabbccddeeff02b106373434", nil)?.model, "F3800")
        XCTAssertNil(detect("01aabbccddeeff02b106373434", nil)?.info["outer"])
        XCTAssertEqual(detect("01f49d8a8a022602b103445a4204", nil)?.model, "C800")
        XCTAssertEqual(detect(nil, "Anker SOLIX C1000")?.model, "C1000")
        XCTAssertEqual(detect(nil, "Anker SOLIX C300 DC")?.model, "C300 DC")
        XCTAssertEqual(detect(nil, "Anker SOLIX F3800 Plus")?.model, "F3800")
        XCTAssertEqual(detect(nil, "SOLIX C1000 Gen 2")?.model, "C1000 Gen 2")
        XCTAssertEqual(detect(nil, "A1761_A370")?.model, "C1000")
        XCTAssertEqual(detect(nil, "Anker SOLIX F2600")?.model, "F2600")
        // Solarbank, Prime chargers, unknown names and other transports are not ours.
        XCTAssertNil(detect("01f49d8aa1b3aa02b00647513800", nil))
        XCTAssertNil(detect("01aa12deadb34500b402514a4204", "A2345_B345"))
        XCTAssertNil(detect(nil, "AFYDKPN0F49300504"))
        XCTAssertNil(detect("1fa63fcceee8", "767_PowerHouse", ["1780"]))
        XCTAssertNil(detect(nil, "Some speaker", []))
        // 757 PowerHouse: plain protocol.
        let ph = detect(nil, "757_PowerHouse", [])
        XCTAssertEqual(ph?.model, "757")
        XCTAssertEqual(ph?.info["transport"], "plain")
        XCTAssertEqual(detect(nil, nil, ["0159F5DA"])?.model, "757")
        XCTAssertEqual(AnkerDriver.capacities["C1000"], 1056)
        XCTAssertEqual(batteryCapacity("F3800"), 3840)
    }

    // MARK: Plain-outer negotiation (recorded C1000X)

    func testPlainNegotiationMatchesRecording() throws {
        let (d, events) = try negotiatedSolix()
        // After x821: 4022 (CBC, client id, clock), then ready and the first status request.
        XCTAssertEqual(sent(events).first, solixExchange.last!.request)
        XCTAssertTrue(events.contains(.ready))
        XCTAssertTrue(d.authorized)
        XCTAssertEqual(d.serial, "APC9FE0E27300275")
        XCTAssertEqual(d.keys?.key, Array(solixSecret[0..<16]))
        XCTAssertEqual(d.keys?.iv, Array(solixSecret[16..<32]))
        let status = AnkerFrame(bytes: bytes(sent(events)[1]))!
        XCTAssertEqual(status.pattern, [0x03, 0x00, 0x0F])
        XCTAssertEqual(status.command, 0x4040)
        XCTAssertEqual(hex(try AnkerCipher.cbcDecrypt(key: Array(solixSecret[0..<16]), iv: Array(solixSecret[16...]),
                                                     status.payload)), "a10121fe050342ad8c69")
    }

    func testNegotiationRepliesSplitAcrossNotifications() throws {
        let d = try pinned("C1000", outer: "plain", key: solixKey)
        _ = try d.start(now: solixNow)
        let reply = bytes(solixExchange[0].reply!)
        XCTAssertEqual(try d.receive(Array(reply[0..<3]), now: solixNow), [])
        XCTAssertEqual(sent(try d.receive(Array(reply[3...]), now: solixNow)), [solixExchange[1].request])
    }

    func testOutputCommandsMatchRecording() throws {
        // tests/devices/c1000.py, c1000g2.py, c300dc.py: C1000_TEST_COMMANDS_E2E etc.
        let (c1000, _) = try negotiatedSolix()
        XCTAssertEqual(sent(try c1000.setOutput(.ac, on: true, now: solixNow)),
                       ["ff091a0003000f404acf1b676bb8c648a6f066b90d0c2025028b"])
        XCTAssertEqual(sent(try c1000.setOutput(.ac, on: false, now: solixNow)),
                       ["ff091a0003000f404aa665f0bcc4f9a3a154d50bb71d7c300e38"])
        XCTAssertEqual(sent(try c1000.setOutput(.dc, on: true, now: solixNow)),
                       ["ff091a0003000f404bcf1b676bb8c648a6f066b90d0c2025028a"])
        let (g2, g2Events) = try negotiatedSolix("C1000 Gen 2")
        XCTAssertEqual(AnkerFrame(bytes: bytes(sent(g2Events)[1]))?.command, 0x4100, "Gen 2 subscribes")
        XCTAssertEqual(sent(try g2.setOutput(.ac, on: true, now: solixNow)),
                       ["ff091a0003000f4101cf1b676bb8c648a6f066b90d0c202502c1"])
        XCTAssertEqual(sent(try g2.setOutput(.dc, on: false, now: solixNow)),
                       ["ff091a0003000f4102a665f0bcc4f9a3a154d50bb71d7c300e71"])
        let (dc, _) = try negotiatedSolix("C300 DC")
        XCTAssertEqual(sent(try dc.setOutput(.dc, on: false, now: solixNow)),
                       ["ff091a0003000f404ba665f0bcc4f9a3a154d50bb71d7c300e39"])
        XCTAssertThrowsError(try dc.setOutput(.ac, on: true, now: solixNow))
    }

    func testCommandsNeedAuthorization() throws {
        let d = try pinned("C1000", outer: "plain", key: solixKey)
        _ = try d.start(now: solixNow)
        XCTAssertThrowsError(try d.setOutput(.ac, on: true, now: solixNow))
    }

    func testEncryptedTelemetryBecomesReading() throws {
        let (d, _) = try negotiatedSolix()
        let events = try d.receive(try telemetryFrame(c1000ACLoad, secret: solixSecret), now: solixNow)
        let r = try XCTUnwrap(readings(events).first)
        XCTAssertEqual(r.brand, .anker)
        XCTAssertEqual(r.model, "C1000")
        XCTAssertEqual(r.soc, 79)
        XCTAssertEqual(r.acIn, 0)
        XCTAssertEqual(r.acOut, 978)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.dcOut, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        XCTAssertEqual(r.canSwitch, [.ac, .dc])
        XCTAssertEqual(r.reportedEta, .toEmpty(minutes: 48))
        // The same values again emit nothing; the status reply (c840) is telemetry too.
        XCTAssertEqual(try d.receive(try telemetryFrame(c1000ACLoad, secret: solixSecret, command: 0xC840),
                                     now: solixNow.addingTimeInterval(5)), [])
        let idle = readings(try d.receive(try telemetryFrame(c1000Idle, secret: solixSecret), now: solixNow))
        XCTAssertEqual(idle.first?.soc, 87)
        XCTAssertEqual(idle.first?.acOn, false)
    }

    func testPollSendsStatusRequestsAtMostEveryTenSeconds() throws {
        let (d, _) = try negotiatedSolix()
        XCTAssertEqual(d.poll(now: solixNow.addingTimeInterval(3)), [])
        let later = sent(d.poll(now: solixNow.addingTimeInterval(11)))
        XCTAssertEqual(later.count, 1)
        XCTAssertEqual(AnkerFrame(bytes: bytes(later[0]))?.command, 0x4040)
        let (g2, _) = try negotiatedSolix("C1000 Gen 2")
        XCTAssertEqual(g2.poll(now: solixNow.addingTimeInterval(60)), [], "the Gen 2 pushes by itself")
    }

    func testNegotiationRestartsWhenSilent() throws {
        let d = try pinned("C1000", outer: "plain", key: solixKey)
        _ = try d.start(now: solixNow)
        XCTAssertEqual(d.poll(now: solixNow.addingTimeInterval(10)), [])
        XCTAssertEqual(sent(d.poll(now: solixNow.addingTimeInterval(16))).count, 1)
    }

    // MARK: Encrypted-outer negotiation (recorded Prime charger)

    private func negotiatedPrime() throws -> (AnkerDriver, [DriverEvent]) {
        let d = try pinned("C1000 Gen 2", outer: "encrypted", key: primeKey)
        d.clientToken = primeToken
        var events = try d.start(now: primeNow)
        for step in primeExchange {
            XCTAssertEqual(sent(events).first, step.request)
            events = try d.receive(bytes(step.reply), now: primeNow)
        }
        return (d, events)
    }

    func testEncryptedNegotiationMatchesRecording() throws {
        let (d, events) = try negotiatedPrime()
        XCTAssertEqual(d.outer, .encrypted)
        XCTAssertTrue(events.contains(.ready))
        XCTAssertEqual(d.keys?.key, Array(primeSecret[0..<16]))
        // The subscribe goes out under AES-GCM with the ECDH key.
        let sub = try XCTUnwrap(AnkerFrame(bytes: bytes(sent(events)[0])))
        XCTAssertEqual(sub.command, 0x4100)
        XCTAssertEqual(hex(try AnkerCipher.gcmOpen(key: Array(primeSecret[0..<16]), nonce: Array(primeSecret[16..<28]),
                                                  sub.payload)), "a10121fe0503ef79b569")
    }

    func testButtonConfirmationWaitsForGrant() throws {
        let d = try pinned("C1000 Gen 2", outer: "encrypted", key: primeKey)
        d.clientToken = primeToken
        var events = try d.start(now: primeNow)
        for step in primeExchange.dropLast() {
            events = try d.receive(bytes(step.reply), now: primeNow)
        }
        XCTAssertEqual(sent(events), [primeExchange.last!.request])
        func push(_ plain: String, pattern: [UInt8]) throws -> [UInt8] {
            let sealed = try AnkerCipher.gcmSeal(key: Array(primeSecret[0..<16]), nonce: Array(primeSecret[16..<28]),
                                                 bytes(plain))
            return AnkerFrame(pattern: pattern, command: 0x4827, payload: sealed).encoded()
        }
        // Status 09 with a 30 s window (test_routing.py): wait silently.
        XCTAssertEqual(try d.receive(try push("09a1021e00", pattern: [3, 0, 1]), now: primeNow), [])
        XCTAssertEqual(d.poll(now: primeNow.addingTimeInterval(20)), [])
        // The grant the station pushes on 030101 after the button press.
        let granted = try d.receive(try push("00", pattern: [3, 1, 1]), now: primeNow.addingTimeInterval(21))
        XCTAssertTrue(granted.contains(.ready))
        XCTAssertTrue(d.authorized)
    }

    func testButtonConfirmationTimesOut() throws {
        let d = try pinned("C1000 Gen 2", outer: "encrypted", key: primeKey)
        d.clientToken = primeToken
        _ = try d.start(now: primeNow)
        for step in primeExchange.dropLast() { _ = try d.receive(bytes(step.reply), now: primeNow) }
        let sealed = try AnkerCipher.gcmSeal(key: Array(primeSecret[0..<16]), nonce: Array(primeSecret[16..<28]),
                                             bytes("09a1021e00"))
        _ = try d.receive(AnkerFrame(pattern: [3, 0, 1], command: 0x4827, payload: sealed).encoded(), now: primeNow)
        let events = d.poll(now: primeNow.addingTimeInterval(31))
        guard case let .failed(text)? = events.first else { return XCTFail("expected failure, got \(events)") }
        XCTAssertTrue(text.contains("button"))
    }

    func testStaticPreKeyDecryptsRecordedReply() throws {
        // 4801 under the static GCM key: status 00, a1 = 01.
        let frame = try XCTUnwrap(AnkerFrame(bytes: bytes(primeExchange[0].reply)))
        XCTAssertEqual(hex(try AnkerCipher.gcmOpen(key: AnkerCipher.staticKey, nonce: AnkerCipher.staticNonce,
                                                  frame.payload)), "00a10101")
    }

    // MARK: Per-model telemetry maps (test_devices.py)

    func testC300() {
        var r = reading(.c300, c300USBLoad)
        XCTAssertEqual(r.soc, 100)
        XCTAssertEqual(r.acOut, 83)
        XCTAssertEqual(r.dcOut, 9 + 32 + 16)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        XCTAssertEqual(r.reportedEta, .toEmpty(minutes: 108)) // 1.8 h, discharging
        r = reading(.c300, c300Passthrough)
        XCTAssertEqual(r.acOut, 84)
        XCTAssertEqual(r.dcOut, 1)
        XCTAssertNil(r.reportedEta, "ffff means no estimate")
    }

    func testC1000Gen2() {
        var r = reading(.c1000Gen2, c1000Gen2DCOn)
        XCTAssertEqual(r.soc, 100)
        XCTAssertEqual(r.dcOn, true)
        XCTAssertEqual(r.dcOut, 6)
        XCTAssertEqual(r.acOn, false)
        r = reading(.c1000Gen2, c1000Gen2ACOn)
        XCTAssertEqual(r.soc, 57)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.acIn, 0)
        XCTAssertEqual(r.acOut, 0)
    }

    func testF2600() {
        var r = reading(.f2600, f2600ACCharging)
        XCTAssertEqual(r.soc, 64)
        XCTAssertEqual(r.acIn, 1444)
        XCTAssertEqual(r.acOut, 280)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        XCTAssertEqual(r.reportedEta, .toFull(minutes: 54))
        r = reading(.f2600, f2600Solar)
        XCTAssertEqual(r.soc, 89)
        XCTAssertEqual(r.dcIn, 150)
        XCTAssertEqual(r.dcOut, 50)
        XCTAssertEqual(r.dcOn, true)
        XCTAssertEqual(r.reportedEta, .toEmpty(minutes: 792))
    }

    func testC800UsesC1000Data() {
        let r = reading(.c800, c1000Idle)
        XCTAssertEqual(r.soc, 87)
        XCTAssertEqual(r.acOn, false)
        XCTAssertNil(r.dcOn)
        XCTAssertEqual(r.canSwitch, [.ac, .dc])
    }

    // MARK: 757 PowerHouse / F1200

    func testPowerHouseTelemetryAndCommands() throws {
        let d = try AnkerDriver(station: DetectedStation(brand: .anker, model: "757", info: ["transport": "plain"]),
                                secret: nil)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let start = try d.start(now: now)
        XCTAssertEqual(sent(start), ["08ee00000001010a0002"])
        XCTAssertTrue(start.contains(.ready))
        // Two frames in one notification, the second split; plus a 15-byte ACK frame.
        let a = bytes(powerHouseFrames[0]), b = bytes(powerHouseFrames[1])
        var events = try d.receive(a + bytes("09ff00000101480f00010000000163") + Array(b[0..<40]), now: now)
        let r = try XCTUnwrap(readings(events).first)
        XCTAssertEqual(r.acIn, 0)
        XCTAssertEqual(r.acOut, 309)
        XCTAssertEqual(r.dcIn, 256)
        XCTAssertEqual(r.dcOut, 4)
        XCTAssertEqual(r.soc, 51)
        events = try d.receive(Array(b[40...]), now: now)
        XCTAssertEqual(readings(events).first?.acOut, 298)

        XCTAssertEqual(sent(try d.setOutput(.ac, on: true, now: now)), ["08ee00000001020a0003", "08ee00000002860b00018a"])
        XCTAssertEqual(sent(try d.setOutput(.ac, on: false, now: now)).last, "08ee00000002860b000089")
        XCTAssertEqual(sent(try d.setOutput(.dc, on: true, now: now)).last, "08ee00000002870b00018b")
        XCTAssertEqual(sent(try d.setOutput(.dc, on: false, now: now)).last, "08ee00000002870b00008a")

        XCTAssertEqual(d.poll(now: now.addingTimeInterval(10)), [])
        XCTAssertEqual(sent(d.poll(now: now.addingTimeInterval(31))), ["08ee00000001010a0002"])
    }

    // MARK: Clock values

    func testClockValues() {
        XCTAssertEqual(hex(AnkerClock.timestamp(solixNow)), "42ad8c69")
        let east = TimeZone(secondsFromGMT: 7200)!
        XCTAssertEqual(hex(AnkerClock.secondsWest(east, at: solixNow)), "e0e3ffff") // -7200
        XCTAssertEqual(AnkerClock.tzifFooter(Array("TZif2...\nEST5EDT,M3.2.0,M11.1.0\n".utf8)), "EST5EDT,M3.2.0,M11.1.0")
        XCTAssertEqual(AnkerClock.posixString(TimeZone(secondsFromGMT: 19800)!, at: solixNow), "UTC-5:30")
        // A real zone on this machine, if tzdata is installed, ends in a POSIX rule.
        if FileManager.default.fileExists(atPath: "/usr/share/zoneinfo/America/New_York") {
            XCTAssertEqual(AnkerClock.posixString(TimeZone(identifier: "America/New_York")!, at: solixNow),
                           "EST5EDT,M3.2.0,M11.1.0")
        }
    }
}
