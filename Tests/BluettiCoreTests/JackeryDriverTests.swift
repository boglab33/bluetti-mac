// Jackery driver tests.
//
// Known vectors: RC4 ("Plaintext"/"Key") and CRC-16/MODBUS ("123456789") from
// charlieh0tel/jackerymon cipher.rs; request layouts (`DEED01070201` = status read
// masked with 1, `DFEC00110408{"lm":1}`) from jackerymon frame.rs / control.rs; the
// advertisement fixture (serial 123456789012345, model 12, GUID 112233445566,
// counter 7, mask 0x52) from jackerymon advertisement.rs; status JSON values from
// jackerymon status.rs live captures. No real captured frames are published, so the
// encrypted bytes were computed independently in Python with private_jack's algorithms
// (lib/key_derivation.py, lib/crypto.py, lib/crc.py) and `openssl enc -aes-128-cbc`
// for AES, with the derived key below and fixed mask/suffix bytes: requests 0x01,
// status reply 0x42, pages 0x37 and 0x99, push 0x10, AES reply suffix 0x5a.
import XCTest
@testable import BluettiCore

private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

private let serial = "123456789012345"
/// CoreBluetooth manufacturer data: company ID 0x3102 little-endian (category 2, '1'), then the rest.
private let manufacturer: [UInt8] = [0x02] + Array(serial.utf8)
private let serviceData = bytes("446e38cc10339e74b0e09009eb56")
private let derivedKeyBase64 = "MDEyMzQ1ESIzRFVmNipTWTFjNUI5QA=="
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private let statusReply = bytes("3350e808b708474fe90fee27a633bf76e3b8615139f02e4786fb60ea2983bff497cb5ed5d4de485643b241a6ac7d215837353d85b92063a670f5fb9de7822e9d1d2d110c7a785b5cebbf4ab26220143bb8f24d7f0f09fdd93c5d7ed7e62ab0cd5287a9773cc5837a7965c27bfb216ff711cb547333e2923bcbef57f22604a6ffaff4c65dc7f5d9bbf568441447209c3d")

private func station(code: Int = 12) -> DetectedStation {
    DetectedStation(brand: .jackery, model: JackeryDriver.model(code: code).name, serial: serial,
                    info: ["modelCode": String(code), "guid": "112233445566"], secret: .jackeryKey)
}

private func reading(_ events: [DriverEvent]) -> Reading? {
    for case let .reading(r) in events { return r }
    return nil
}

/// Feeds bytes as 20-byte notifications, as an MTU-23 link delivers them.
private func feed(_ driver: JackeryDriver, _ data: [UInt8]) throws -> [DriverEvent] {
    var events: [DriverEvent] = []
    for start in stride(from: 0, to: data.count, by: 20) {
        events += try driver.receive(Array(data[start..<min(start + 20, data.count)]), now: t0)
    }
    return events
}

final class JackeryDriverTests: XCTestCase {
    func testRC4AndCRCVectors() {
        XCTAssertEqual(hex(jackeryRC4(Array("Plaintext".utf8), key: Array("Key".utf8))), "bbf316e8d940af0ad3")
        XCTAssertEqual(jackeryCRC(Array("123456789".utf8)[...]), [0x37, 0x4b])
    }

    func testDetectsEncryptedAdvertisement() throws {
        let ad = Advertisement(name: "HT", manufacturerData: manufacturer, serviceUUIDs: ["BDEE"],
                               serviceData: ["BDEE": serviceData])
        let s = try XCTUnwrap(JackeryDriver.detect(ad))
        XCTAssertEqual(s.brand, .jackery)
        XCTAssertEqual(s.model, "Explorer 2000 v2")
        XCTAssertEqual(s.serial, serial)
        XCTAssertEqual(s.info["modelCode"], "12")
        XCTAssertEqual(s.info["guid"], "112233445566")
        XCTAssertEqual(s.info["battery"], "73")
        XCTAssertEqual(s.secret, .jackeryKey)
        XCTAssertEqual(JackeryDriver.capacities["Explorer 2000 v2"], 2042)
        XCTAssertEqual(detectStation(ad)?.brand, .jackery)
    }

    func testDetectsPlainThirteenByteVariant() throws {
        let adv = try XCTUnwrap(JackeryAdvertisement.decode(manufacturerData: manufacturer,
                                                            serviceData: bytes("525e4370611607345255529a42")))
        XCTAssertEqual(adv.modelCode, 12)
        XCTAssertEqual(adv.guid, bytes("112233445566"))
        XCTAssertNil(adv.battery)
        XCTAssertEqual(adv.bindCounter, 7)
    }

    func testRejectsDamagedOrForeignAdvertisements() {
        var damaged = serviceData
        damaged[13] ^= 1
        XCTAssertNil(JackeryAdvertisement.decode(manufacturerData: manufacturer, serviceData: damaged))
        // Accessory category.
        XCTAssertNil(JackeryAdvertisement.decode(manufacturerData: [0x03] + Array(serial.utf8), serviceData: serviceData))
        XCTAssertNil(JackeryDriver.detect(Advertisement(name: "HT", manufacturerData: manufacturer)))
        XCTAssertNil(JackeryDriver.detect(Advertisement(name: "Other", manufacturerData: [0x4c, 0x00, 1, 2, 3])))
    }

    func testDerivedKeyMatchesPrivateJack() {
        let key = jackeryDerivedKey(serial: serial, guid: bytes("112233445566"))
        XCTAssertEqual(Data(key).base64EncodedString(), derivedKeyBase64)
        XCTAssertEqual(JackeryDriver.parseKey(derivedKeyBase64), key)
    }

    func testStatusRequestBytes() throws {
        let driver = try JackeryDriver(station: station(), secret: nil)
        driver.randomByte = { 1 }
        XCTAssertEqual(try driver.start(now: t0), [.send(bytes("7013ab4bf4cc7f408d"), withResponse: false)])
        // Inside: DFEC00060300 masked with 1, then the mask and the CRC (jackerymon frame.rs).
        let wrapped = jackeryRC4(bytes("7013ab4bf4cc7f408d"), key: driver.key)
        XCTAssertEqual(hex(Array(wrapped.prefix(6))), "deed01070201")
    }

    func testControlRequestLayout() throws {
        let key = Array("test-key".utf8)
        let light = JackeryCodec.encode(action: 17, messageType: 4, body: Array("{\"lm\":1}".utf8),
                                        key: key, cipher: .rc4, random: 1)
        let unmasked = jackeryRC4(light, key: key).dropLast(3).map { $0 ^ 1 }
        XCTAssertEqual(hex(Array(unmasked.prefix(6))), "dfec00110408")

        let driver = try JackeryDriver(station: station(), secret: nil)
        driver.randomByte = { 1 }
        XCTAssertEqual(try driver.setOutput(.ac, on: true, now: t0),
                       [.send(bytes("7013ab40f3c5040cb74fec7ce776ad17d79c"), withResponse: false)])
    }

    func testDCSwitchOnSplitModels() throws {
        let driver = try JackeryDriver(station: station(code: 13), secret: nil)
        driver.randomByte = { 7 }
        let events = try driver.setOutput(.dc, on: false, now: t0)
        let bodies: [String] = events.compactMap {
            guard case let .send(b, _) = $0 else { return nil }
            let inner = jackeryRC4(b, key: driver.key).dropLast(3).map { $0 ^ 7 }
            return "\(inner[3]) " + String(decoding: inner.dropFirst(6), as: UTF8.self)
        }
        XCTAssertEqual(bodies, ["11 {\"odcu\":0}", "12 {\"odcc\":0}"])
        let e240 = try JackeryDriver(station: station(code: 9), secret: nil)
        XCTAssertThrowsError(try e240.setOutput(.ac, on: true, now: t0))
    }

    func testParsesStatusReplySplitAcrossNotifications() throws {
        let driver = try JackeryDriver(station: station(), secret: nil)
        let events = try feed(driver, statusReply)
        XCTAssertEqual(events.first, .ready)
        let r = try XCTUnwrap(reading(events))
        XCTAssertEqual(r.brand, .jackery)
        XCTAssertEqual(r.model, "Explorer 2000 v2")
        XCTAssertEqual(r.soc, 87)
        XCTAssertEqual(r.acIn, 426)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.acOut, 120)
        XCTAssertEqual(r.dcOut, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        XCTAssertNil(r.gridVoltage)
        XCTAssertEqual(r.canSwitch, [.ac, .dc])
        XCTAssertEqual(r.reportedEta, .toFull(minutes: 90))  // it = 15 → 1.5 h
    }

    func testPaginatedReplyAndPush() throws {
        let driver = try JackeryDriver(station: station(), secret: nil)
        let page1 = bytes("46251d7dc2f54919ee1ac24a9913c41bc08b1a3c10c64824e2e796d8")
        let page2 = bytes("e88bb3d36c5fe7b440b427f669fd27eb3935a281ac184768")
        // Page 2 first, split mid-packet, then the rest joined with page 1.
        XCTAssertEqual(try driver.receive(Array(page2.prefix(3)), now: t0), [])
        let events = try driver.receive(Array(page2.dropFirst(3)) + page1, now: t0)
        let r = try XCTUnwrap(reading(events))
        XCTAssertEqual(r.soc, 42)
        XCTAssertEqual(r.dcOn, true)
        XCTAssertEqual(r.dcOut, 300)
        // An action-0 push ({"op":1}) updates the kept state.
        let push = try driver.receive(bytes("6102ba5ce2d5151da64fbc75fd2bc18926"), now: t0)
        XCTAssertEqual(reading(push)?.dcOut, 1)
        XCTAssertEqual(reading(push)?.soc, 42)
    }

    func testAESModel() throws {
        let driver = try JackeryDriver(station: station(code: 21), secret: nil)
        XCTAssertEqual(driver.cipher, .aes)
        driver.randomByte = { 1 }
        XCTAssertEqual(try driver.start(now: t0), [.send(bytes("e3ff1528b616f4a346261c2ca9ab6f09"), withResponse: false)])
        let reply = bytes("79ce50748ebfee2e6f57a38a1c33be493530ced2a5f3abdcab2ff2cb59e866013a75765f1e5f615acc5f9f6804bc796f4edaaf448700880fa1620867b3d94e92")
        let r = try XCTUnwrap(reading(try feed(driver, reply)))
        XCTAssertEqual(r.soc, 64)
        XCTAssertEqual(r.acOut, 250)
        XCTAssertNil(r.dcOut)  // both outputs on: the split of `op` is unknown
        XCTAssertEqual(r.reportedEta, .toEmpty(minutes: 270))
    }

    func testWrongKeyFails() throws {
        let other = Data("some-other-key".utf8).base64EncodedString()
        let driver = try JackeryDriver(station: station(), secret: other)
        XCTAssertFalse(driver.keyIsDerived)
        var events: [DriverEvent] = []
        for _ in 0..<3 { events += try driver.receive(statusReply, now: t0) }
        XCTAssertEqual(events, [.failed(JackeryDriver.wrongKeyMessage)])
    }

    func testDerivedKeySilenceFails() throws {
        let driver = try JackeryDriver(station: station(), secret: nil)
        _ = try driver.start(now: t0)
        var failures: [DriverEvent] = []
        for _ in 0..<8 { failures += driver.poll(now: t0).filter { if case .failed = $0 { true } else { false } } }
        XCTAssertEqual(failures, [.failed(JackeryDriver.silentMessage)])
    }

    func testNeedsKeyWithoutGuid() {
        let bare = DetectedStation(brand: .jackery, model: "Explorer 2000 v2", serial: serial)
        XCTAssertThrowsError(try JackeryDriver(station: bare, secret: nil))
        XCTAssertNoThrow(try JackeryDriver(station: bare, secret: derivedKeyBase64))
    }
}
