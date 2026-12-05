// EcoFlow framing, crypto, handshake and command tests. Expected bytes were
// produced with rabits/ha-ef-ble's own Packet / EncPacket code (Apache-2.0) and
// pyca/cryptography for AES, from the inputs shown in each test.

import XCTest
@testable import BluettiCore

final class EcoFlowProtocolTests: XCTestCase {
    let serial = "R331ZEB4ZE1A2345"
    let userID = "1234567890123456789"

    /// Manufacturer data as CoreBluetooth gives it: company ID B5B5, proto 0x13,
    /// 16-byte serial, status, product type, 3 bytes, capability flags.
    func advertisement(serial: String, flags: UInt8) -> Advertisement {
        var m: [UInt8] = [0xB5, 0xB5, 0x13] + Array(serial.utf8)
        m += [UInt8](repeating: 0, count: 16 - serial.utf8.count)
        m += [0x80, 0x45, 0x00, 0x00, 0x00, flags, 0x00]
        return Advertisement(name: "EF-R3P50256", manufacturerData: m)
    }

    // MARK: Detection

    func testDetectsRiver3PlusWithEncryptType7() throws {
        let s = try XCTUnwrap(EcoFlowDriver.detect(advertisement(serial: "R631ZE1AWH550256", flags: 0b0011_1111)))
        XCTAssertEqual(s, DetectedStation(brand: .ecoflow, model: "River 3 Plus", serial: "R631ZE1AWH550256",
                                          info: ["encryptType": "7"], secret: .ecoflowUserID))
        XCTAssertEqual(EcoFlowDriver.capacities["River 3 Plus"], 286)
    }

    func testDetectsDelta2WithEncryptType1() throws {
        let s = try XCTUnwrap(EcoFlowDriver.detect(advertisement(serial: serial, flags: 0b0000_1011)))
        XCTAssertEqual(s.model, "Delta 2")
        XCTAssertEqual(s.info["encryptType"], "1")
    }

    func testDetectsDeltaProByShortPrefix() throws {
        XCTAssertEqual(EcoFlowDriver.detect(advertisement(serial: "DCABZ8ZE5130XXXX", flags: 0x0B))?.model, "Delta Pro")
    }

    func testIgnoresOtherCompaniesAndUnsupportedModels() {
        var ad = advertisement(serial: serial, flags: 0x38)
        ad.manufacturerData![0] = 0x4C
        XCTAssertNil(EcoFlowDriver.detect(ad))
        // A Smart Home Panel 2 serial: not a portable station.
        XCTAssertNil(EcoFlowDriver.detect(advertisement(serial: "HD31ZAB1234567", flags: 0x38)))
    }

    func testInitNeedsTheUserID() {
        let station = DetectedStation(brand: .ecoflow, model: "Delta 2", serial: serial, info: ["encryptType": "1"], secret: .ecoflowUserID)
        XCTAssertThrowsError(try EcoFlowDriver(station: station, secret: nil))
        XCTAssertThrowsError(try EcoFlowDriver(station: station, secret: "  "))
    }

    // MARK: Packets and checksums

    func testChecksums() {
        // CRC-8/SMBUS and CRC-16/ARC check values for "123456789".
        XCTAssertEqual(EcoFlowCRC.crc8(Array("123456789".utf8)), 0xF4)
        XCTAssertEqual(EcoFlowCRC.crc16(Array("123456789".utf8)), 0xBB3D)
    }

    func testInnerPacketRoundTrip() throws {
        let status = EcoFlowPacket(src: 0x21, dst: 0x35, cmdSet: 0x35, cmdID: 0x89, version: 2)
        XCTAssertEqual(status.bytes(), ecoHex("aa020000b50d00000000000021353589c584"))
        let config = EcoFlowPacket(src: 0x20, dst: 0x02, cmdSet: 0xFE, cmdID: 0x11, payload: [0xE0, 0x04, 0x01], version: 0x13)
        XCTAssertEqual(config.bytes(), ecoHex("aa130300430d00000000000020020101fe11e004013242"))
        XCTAssertEqual(try EcoFlowPacket.parse(config.bytes(), xorPayload: true), config)
        var v2 = status
        v2.dsrc = 0
        v2.ddst = 0
        XCTAssertEqual(try EcoFlowPacket.parse(status.bytes(), xorPayload: false), v2)
    }

    func testParseRejectsBadChecksums() {
        var b = EcoFlowPacket(src: 0x21, dst: 0x35, cmdSet: 0x35, cmdID: 0x89, version: 3).bytes()
        b[b.count - 1] ^= 1
        XCTAssertThrowsError(try EcoFlowPacket.parse(b, xorPayload: false))
        b[b.count - 1] ^= 1
        b[4] ^= 1
        XCTAssertThrowsError(try EcoFlowPacket.parse(b, xorPayload: false))
    }

    func testXorIsUndoneForV19ButNotForPlainV3() throws {
        var p = EcoFlowPacket(src: 0x35, dst: 0x21, cmdSet: 0x35, cmdID: 0x86, payload: [0x04], version: 3)
        p.seq = [0x02, 0, 0, 0]
        // A V3 sign-in reply keeps its code (arselzer's XOR finding).
        XCTAssertEqual(try EcoFlowPacket.parse(p.bytes(), xorPayload: true).payload, [0x04])
        p.version = 0x13
        XCTAssertEqual(try EcoFlowPacket.parse(p.bytes(), xorPayload: true).payload, [0x06])
    }

    func testOuterFrameReassembly() {
        let a = EcoFlowFrame.encode(type: 1, payload: Array(0..<40))
        let b = EcoFlowFrame.encode(type: 0, payload: [0x02])
        XCTAssertEqual(b, ecoHex("5a5a000103000286c2"))
        var reader = EcoFlowFrameReader()
        // Noise, then a frame split in three, with the second frame in the last piece.
        XCTAssertTrue(reader.feed([0x01, 0x02] + a.prefix(5)).isEmpty)
        XCTAssertTrue(reader.feed(Array(a[5..<30])).isEmpty)
        let frames = reader.feed(Array(a[30...]) + b)
        XCTAssertEqual(frames.map(\.type), [1, 0])
        XCTAssertEqual(frames.map(\.payload), [Array(0..<40), [0x02]])
        // A corrupted frame is skipped.
        var bad = a
        bad[10] ^= 0xFF
        XCTAssertTrue(reader.feed(bad).isEmpty)
    }

    func testProtobufReader() {
        // field 262 float 75.0, field 367 varint 2, field 5 bytes (skipped), field 268 varint 3807
        let msg: [UInt8] = [0xB5, 0x10, 0x00, 0x00, 0x96, 0x42, 0xF8, 0x16, 0x02, 0x2A, 0x02, 0xAA, 0xBB, 0xE0, 0x10, 0xDF, 0x1D]
        XCTAssertEqual(EcoFlowProtobuf.scalars(msg), [262: 75, 367: 2, 268: 3807])
        XCTAssertEqual(EcoFlowProtobuf.field(76, 1), [0xE0, 0x04, 0x01])
    }

    // MARK: Crypto

    func testType1KeysFromSerial() {
        let c = EcoFlowCrypto.type1Cipher(serial: serial)
        XCTAssertEqual(c.key, ecoHex("7b5010b99c6c824165e1db971bd1dbaa"))
        XCTAssertEqual(c.iv, ecoHex("86c4ea106c0da4e469c06ee3772028c2"))
    }

    func testAuthPayloadIsUppercaseHexMD5() {
        XCTAssertEqual(String(decoding: EcoFlowCrypto.authPayload(userID: userID, serial: serial), as: UTF8.self),
                       "27A2625700452C9F8DF7DEAAAADE6F0B")
    }

    func testKeyTable() {
        XCTAssertEqual(EcoFlowKeyData.table.count, 65_280)
        XCTAssertEqual(BluettiCrypto.md5(EcoFlowKeyData.table), ecoHex("7b670dee9677ca6dff5285656484dfa9"))
    }

    func testSessionKeyDerivation() throws {
        let srand = ecoHex("00112233445566778899aabbccddeeff")
        XCTAssertEqual(try EcoFlowCrypto.sessionKey(seed: [0x05, 0x01], srand: srand), ecoHex("421fd38ea1dcbd7f58824038494c0420"))
        XCTAssertEqual(try EcoFlowCrypto.sessionKey(seed: [0x9C, 0x2F], srand: srand), ecoHex("65ad7ec70f539272842adb2ed4e7d99c"))
        XCTAssertThrowsError(try EcoFlowCrypto.sessionKey(seed: [0xFF, 0x00], srand: srand))
    }

    // MARK: Handshakes

    func testType1SignInAndRefusal() throws {
        let station = DetectedStation(brand: .ecoflow, model: "Delta 2", serial: serial, info: ["encryptType": "1"], secret: .ecoflowUserID)
        let driver = try EcoFlowDriver(station: station, secret: userID)
        XCTAssertEqual(try driver.start(now: Date()), [
            .send(ecoHex("aa020000b53adeb92064228ff6aa1677c5765565bc"), withResponse: false),
            .send(ecoHex("aa0220001b377dd562d59fba4e7ea8ff743bc826db27088597681a4fa2c9a0e42c9fc5b0b212d8ed67f2af440bea08edb928c13fe2"),
                  withResponse: false),
        ])
        XCTAssertEqual(try driver.receive(ecoHex("aa020100a02214c586e4eef4e27f59c2fcd2e5c9f2"), now: Date()), [.ready])

        let other = try EcoFlowDriver(station: station, secret: userID)
        _ = try other.start(now: Date())
        XCTAssertEqual(try other.receive(ecoHex("aa020100a05eb52aafa2f47787381011ad70fb9eaf"), now: Date()), [.failed("Wrong EcoFlow user ID")])
    }

    func testType7HandshakeAfterECDH() throws {
        let station = DetectedStation(brand: .ecoflow, model: "River 3", serial: "R651ZE1AWH550256", info: ["encryptType": "7"], secret: .ecoflowUserID)
        let driver = try EcoFlowDriver(station: station, secret: userID)
        // The ECDH step itself belongs to Secp160r1; continue from a known shared secret.
        let shared = Array<UInt8>(0x10..<0x24)
        XCTAssertEqual(try driver.didAgree(sharedSecret: shared), [.send(ecoHex("5a5a000103000286c2"), withResponse: true)])
        XCTAssertEqual(driver.cipher?.key, ecoHex("101112131415161718191a1b1c1d1e1f"))
        XCTAssertEqual(driver.cipher?.iv, ecoHex("1f6098d4697246af6edc4ee252f28c1a"))

        // Reply 02 + AES(srand ‖ seed 05 01): the session key follows, then the status query.
        let keyInfo = ecoHex("5a5a00012300028205a3fb50fa1c59668cf37c7410923b79c3d2d21634f541c0b813bc8deec3981778")
        XCTAssertEqual(try driver.receive(Array(keyInfo.prefix(10)), now: Date()), [])
        XCTAssertEqual(try driver.receive(Array(keyInfo.dropFirst(10)), now: Date()), [
            .send(ecoHex("5a5a1001220008ebe12672e4ebe402dc2b69457aa5e944b1a126ce76e5e29c7a9c70d2223b190a5c"), withResponse: true),
        ])
        XCTAssertEqual(driver.cipher?.key, ecoHex("421fd38ea1dcbd7f58824038494c0420"))

        // Status reply (0x35:0x89) → the sign-in, encrypted with the session key.
        let events = try driver.receive(ecoHex("5a5a10012200ec3403f5fcd52c5bc9817ae4e60b06a236afe57b1024da4260008fd7b1607de1c1ca"), now: Date())
        guard case let .send(bytes, withResponse) = try XCTUnwrap(events.first), events.count == 1 else { return XCTFail("\(events)") }
        XCTAssertTrue(withResponse)
        let frame = try XCTUnwrap(EcoFlowFrameReader().feedOnce(bytes))
        let auth = try EcoFlowPacket.parse(try XCTUnwrap(driver.cipher).decrypt(frame), xorPayload: false)
        XCTAssertEqual([auth.src, auth.dst, auth.cmdSet, auth.cmdID, auth.version], [0x21, 0x35, 0x35, 0x86, 3])
        XCTAssertEqual(auth.payload, EcoFlowCrypto.authPayload(userID: userID, serial: "R651ZE1AWH550256"))

        XCTAssertEqual(try driver.receive(ecoHex("5a5a10012200ec3403f5fcd52c5bc9817ae4e60b06a229f42ff3d8f2c8d0b710268d351034d2ba87"), now: Date()), [.ready])
    }

    func testStartFailsWithoutSecp160r1() throws {
        // Until Secp160r1 is in place its key pair is empty; the driver must not send garbage.
        guard Secp160r1.newKeyPair().publicKey.count != 40 else { return }
        let station = DetectedStation(brand: .ecoflow, model: "River 3", serial: "R651ZE1AWH550256", info: ["encryptType": "7"], secret: .ecoflowUserID)
        XCTAssertThrowsError(try EcoFlowDriver(station: station, secret: userID).start(now: Date()))
    }

    func testAuthRefusalTexts() {
        XCTAssertEqual(EcoFlowDriver.authFailure([0x06]), "Wrong EcoFlow user ID")
        XCTAssertTrue(EcoFlowDriver.authFailure([0x04]).contains("not bound"))
        XCTAssertTrue(EcoFlowDriver.authFailure([0x09]).contains("09"))
    }

    // MARK: Commands and time

    func testGen3OutputCommands() throws {
        let driver = try ecoReadyDriver(serial: "R651TEST1234")
        XCTAssertEqual(try driver.setOutput(.ac, on: true, now: Date()), [.send(ecoHex("aa130300430d00000000000020020101fe11e004013242"), withResponse: false)])
        let dc = try driver.outputPackets(.dc, on: false)
        XCTAssertEqual(dc.map(\.payload), [[0x90, 0x01, 0x00]]) // cfg_dc_12v_out_open = 18
        let dp3 = try ecoReadyDriver(serial: "MR51TEST12345678")
        XCTAssertEqual(try dp3.outputPackets(.ac, on: true).map(\.payload), [[0x78, 0x01], [0x80, 0x01, 0x01]])
        let maxPlus = try ecoReadyDriver(serial: "D3M1TEST1234")
        XCTAssertEqual(try maxPlus.outputPackets(.ac, on: false).map(\.payload), [[0xE0, 0x04, 0x00], [0xC8, 0x17, 0x00]])
        let air = try ecoReadyDriver(serial: "PR11TEST1234")
        XCTAssertThrowsError(try air.setOutput(.dc, on: true, now: Date()))
    }

    func testGen2OutputCommands() throws {
        let delta2 = try ecoReadyDriver(serial: serial)
        XCTAssertEqual(try delta2.setOutput(.ac, on: true, now: Date()),
                       [.send(ecoHex("aa020700de0d0000000000002105204201ffffffffffff6b11"), withResponse: false)])
        let dc = try delta2.outputPackets(.dc, on: true)
        XCTAssertEqual(dc.map { [$0.dst, $0.cmdSet, $0.cmdID] }, [[0x05, 0x20, 0x51], [0x02, 0x20, 0x22]])
        XCTAssertEqual(dc.map(\.payload), [[1], [1]])
        let max = try ecoReadyDriver(serial: "R351TEST1234")
        XCTAssertEqual(try max.outputPackets(.ac, on: false).first?.dst, 0x04)
        let river2 = try ecoReadyDriver(serial: "R601TEST1234")
        XCTAssertEqual(try river2.outputPackets(.dc, on: true).count, 1)
    }

    func testSetOutputBeforeSignInThrows() throws {
        let station = DetectedStation(brand: .ecoflow, model: "Delta 2", serial: serial, info: ["encryptType": "1"], secret: .ecoflowUserID)
        XCTAssertThrowsError(try EcoFlowDriver(station: station, secret: userID).setOutput(.ac, on: true, now: Date()))
    }

    func testTimeRequestIsAnsweredOnce() throws {
        let driver = try ecoReadyDriver(serial: "R651TEST1234")
        let request = EcoFlowPacket(src: 0x35, dst: 0x21, cmdSet: 0x01, cmdID: 0x52, version: 3).bytes()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let events = try driver.receive(request, now: now)
        XCTAssertEqual(events.count, 3)
        guard case let .send(utc, _) = events[0] else { return XCTFail() }
        let packet = try EcoFlowPacket.parse(utc, xorPayload: false)
        XCTAssertEqual([packet.dst, packet.cmdSet, packet.cmdID, packet.version], [0x0B, 0x01, 0x55, 0x13])
        XCTAssertEqual(EcoFlowProtobuf.scalars(packet.payload), [1: 1_780_000_000])
        guard case let .send(rtc, _) = events[1] else { return XCTFail() }
        XCTAssertEqual(Array(try EcoFlowPacket.parse(rtc, xorPayload: false).payload.prefix(4)), [0x00, 0xA5, 0x18, 0x6A])
        XCTAssertEqual(try driver.receive(request, now: now.addingTimeInterval(5)), [])
        XCTAssertEqual(try driver.receive(request, now: now.addingTimeInterval(31)).count, 3)
    }

    func testOnlyDeltaProPolls() throws {
        XCTAssertEqual(try ecoReadyDriver(serial: "R651TEST1234").poll(now: Date()), [])
        let pro = try ecoReadyDriver(serial: "DCABZ8ZE5130XXXX")
        // Dormant until the station reports its dormancy status.
        XCTAssertEqual(pro.poll(now: Date()), [])
        let dormancy = EcoFlowPacket(src: 0x03, dst: 0x21, cmdSet: 0x32, cmdID: 0x05, version: 2).bytes()
        let reply = try pro.receive(dormancy, now: Date())
        XCTAssertEqual(reply, [.send(EcoFlowPacket(src: 0x21, dst: 0x32, cmdSet: 0x33, cmdID: 0x01, payload: [1], version: 2).bytes(), withResponse: false)])
        XCTAssertEqual(pro.poll(now: Date()).count, 5)
    }

    func testEtaChoice() {
        XCTAssertEqual(EcoFlowState.eta(soc: 50, net: 120, toFull: 90, toEmpty: 600), .toFull(minutes: 90))
        XCTAssertEqual(EcoFlowState.eta(soc: 50, net: -120, toFull: 90, toEmpty: 600), .toEmpty(minutes: 600))
        XCTAssertEqual(EcoFlowState.eta(soc: 100, net: 3, toFull: 0, toEmpty: 600), .charged)
        XCTAssertNil(EcoFlowState.eta(soc: 50, net: 2, toFull: 90, toEmpty: 600))
        XCTAssertNil(EcoFlowState.eta(soc: 50, net: 100, toFull: 5939, toEmpty: 5939))
    }
}

extension EcoFlowFrameReader {
    /// The payload of the first whole frame in `data`.
    func feedOnce(_ data: [UInt8]) -> [UInt8]? {
        var copy = self
        return copy.feed(data).first?.payload
    }
}
