// Captured EcoFlow notifications (plain inner packets, as decrypted by the
// station link), copied from rabits/ha-ef-ble tests/eflib/test_{river3,
// delta2_plus,delta3_max_plus,delta_pro_3}.py (Apache License 2.0, Copyright (c)
// rabits and the ha-ef-ble contributors). Modified: collected into Swift arrays.

import XCTest
@testable import BluettiCore

enum EcoFlowCaptures {
    /// From test_river3.py.
    static let river3: [String] = [
        "aa132c01292c7537e009014502210101fe157d75687575213750757521374d74353e3875757575207575757528757575751075757575fd74d57ee5747fed7475c57475cd747abd7475d87775757575d87675757575c0760c324c37a57175987175757575ed7c74d57c75807c757575b5ed7974ed7847d57875af7875ed7b9374e07a7575e337e87a7575bd37b57af511857aaa688d7a8668e56555ed6554d5656cdd656cc0657575e337c8657575bd379565aa689d65866885652f8d657fed6474bd6475a564759d6475856475ed6375dd6375c56375cd6347b86375757575f0620c324cb7b86f757575758f69257f737d776580847e7f777d767f717d7165557f777d707f717d7365707f777d727f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f757f753e0a",
        "aa135f00b32c7e37e009014502210101fe158e7f7ee67b7ede7b7ed67b7ece7b7ec67b7ebc7b7eb67b7eae7b7ea47b7e9e767e94765d747d76a07a747d76a07a747d76a07a747d76a67d747d76ef7d747e747e747e747e747ed6737ec6737ebe707efc657eee657ede657ece657ec6657e22b0",
        "aa136500c82c8a37e009014502210101fe15e28afa8af28a0a8b8a02888a62888a7a888a72888862898a7a898a7a8e8a728e8a4a83944283945a868b0287b87a8426882a9c8c4a9c8a5a9c8a529c8b6a9c8a629c8a7a9c8a729c8832908a4a908a5a908a52908a6a908a72908a00918a12918a5a963b881f06",
        "aa132c01292c9237e009014502210101fe159a928f9292f2d0b79292f2d0aa93d2d9df92929292c792929292cf92929292f7929292921a9332990293980a93922293922a939d5a93923f90929292923f919292929227913897bdd04296927f96929292920a9b93329b92679b929292520a9e930a9fa0329f92489f920a9c7493079d929204d00f9d92925ad0529d12f6629d4d8f6a9d618f0282b20a82b332828b3a828b2782929204d02f8292925ad072824d8f7a82618f6282c86a82980a83935a83924283927a83926283920a84923a84922284922a84a05f849292929217853897bd505f8892929292688ec298949a908267639998909a9198969a9682b298909a9798969a94829798909a959892989298929892989298929892989298929892989298929892989298929892989298929892989298929892989298928c2e",
        "aa135f00b32c9b37e009014502210101fe156b9a9b039e9b3b9e9b339e9b2b9e9b239e9b599e9b539e9b4b9e9b419e9b7b939b7193b8919893459f919893459f919893459f91989343989198930a98919b919b919b919b919b33969b23969b5b959b19809b0b809b3b809b2b809b23809bbdb3",
    ]
    /// From test_delta2_plus.py.
    static let delta3_1500: [String] = [
        "aa028500422c000000000200022120024e000000004d0000010000000000623e01b501cde8ffff0000000000000000000000002978000000030000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000b5013e0100000000010000005005000000000000000c55",
        "aa025300860db6e13d0000000321030eb7e5b6b4b6b7e6858087e2f3e5e2878485828380818ef9b6b1b6b7f7b6b6b4b4b6b6b4b6b6b6b60c4971f4d2b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b64269",
        "aa023700272cb8e13d00024e03212002b9b9b9656fb8b81ef9b8b8b8dcbadbb8b88bafb8b88bafb8b8b9ba937efabbbbb8b9b99c74b8b84c6bb8b8b8b8dcbfb8b9b8b8b8b8bbb912d4",
        "aa02be002c2fa04a5000024e03212032a0a1a2a0a0a0a085a0a0a2c28670a0a0315f5f5f80a190d5a0a0ccd3a0a090d5a0a0a1a0a0a0c4a6ada3adbfbe8282a0a090d5a0a0c86c64e2a0a0a0a0a0a0a0a0a0a0a0a0a3a0a0a3a0b0a5ada4ada3ada5ada5ada4ada4ada4ada4ada3ada5ada5ada5ada3ada6ada5ada4bfa0bea0bea0bea0f6908e918e91a3a15f5f90909090909090909090909090909090eea2a0a064e2a0a0a0a0167964e2a4a0a0a2a2a0a0a0a0a0a0a0a0a00c1da0a045f7a0a0a0a0a0a0a0a0a0a0a057e7e76885",
        "aa024600902c00000000010104212002000000001900010301b5013e0100676d030017070000323b710300ed010000322c0000000000000000000000000101708203000100000000000000d0020000000000000000005a08",
        "aa025e006f2c000000000101052120020000000026000106e0050000000000000000e3cd0000000000000000270000000000000000000000000000006100000000000000000027000000000000401f0000000101e600000032dc05d00200d002d002780000000000000000000000044f",
        "aa023301742ff5633300074f06212032f4f4f7f5f5f5f5b4f5f5f791fb25f5f5f7f5f5f5d5f5d5bbf5f5eabbf5f5d5bbf5f5f4f5f5f591f6f8f5f8d5ebebebf5f625f2f5f54f0a32b7f5f5f5f5f5f5f5f56afaf5f5f5f5f5f6f5e5f5f8f5f8f5f8f4f8f5f8f5f8f4f8f4f8f4f8f4f8f7f8f5f8f6f8f7f8f4f8f4f8f1ebf5ebf5d5f5ebf5a3c4dbc5dbc4f3f40a0aa5c6c3c4afc4bdb4a5bdc6c3c5c7c7cdbaf22cde3db7a5a0a0cab9d93db70a0a0a0af6f5f5f5f5f5f5f5f5f5fc9ff5f55dc4f5f5f5f53db7f5f5f5f5f5f53db7f7ebf5ebf5f4d5f5f5f4eaf5d5f5d5f5f5f5f5f5eaf5eaf5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f6f5f5f5d234f5f5e2d5f4f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f526f0f5f56df7f5f5a5c6c3c4a5c2c5cda5bdc6c3c5c4c1c2f5f8f2",
    ]
    /// From test_delta3_max_plus.py.
    static let delta3MaxPlus: [String] = [
        "aa13ff00ab0d4cb80400000002210101fe15444c64cc4d744c0c7ec44d4cdc4de04ed44d4cec4d4c844d4ca64b6c464a444d5c4d5444464a444d5c4f545e464a444e5c4d5444464a444e5c4f545ee4444cfe444b09382f6319180ff4444dac444cdc454cd4454cfc474dd4404cd44170ec414ce4414c96414cd4424dd9434c4c8a0ed1434c4c840e8c438cf44ebc43b308b443b328dc5c59d45c5aec5c54e45c56f95c4c4c8a0ef15c4c4c840eac5cb308a45cb328bc5c28b45c4cd45d4d845d4c9c5d4cd45a4ca4544cbc544ce4574cfc574cf4574cdc504c9450f45bac50ec4abc50b153d4514dec514ce4519cfc9d804ab470caccc844ce715c464a44b3b3b3b343464a44b3b3b3b343c4714cec174c3ae9",
        "aa133c017e0d4db80400000002210101fe15504d4d4d4d684d4d4d4d004d4d4d4d184d4d4d4d104d4d4d4d284d4d4d4d25433d4d3543cd4c43c54f49e04f4d4d4d4da54f41bd4f4bb54f41e04e4d4d4d4df84e4d4d4d4df8494d4d4d4da0494d4d4d4dbd494db5494dc54845dd4871e84b4d4d4d4d8f45414749454c5d454749454e5d5f8745414749454c5d454749454e5d5fb5454dcd4459c544298d4443854443b8444d4d4d4dcd5c59c55c17dd5c4ca55c4dbd5c4d805f4d4d3d8c8d5b41805b4d4d4d4d9d5b4c955b4dad5b4ca55b45bd5b71b55b43c85a4d4d4d4d87554d9d554d95554dad554dbd5441e5574cfd574df5574d8d574d80574d4d4d4dbd574c8d514da5517f8f715947495d4c555447495d4f5554474b454c5d4e556c87714747454d4d4d4d4d4d4d4d957143af715b47594d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4dd57043b5024c7b75",
        "aa13c200bb0d4eb80400000002210101fe15be4f4ea64d4ebe4d7cd64b4eee4b4ee64b4efe4b4ef64b4e8c4b5e7e7e7e7e7e7e7e7e7e7e7e7e7e7e7e7e864b4e9e4bd3cece56944b5c445e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4eae494ebc464e9e424ec643ee48de404ebe40f6599e544f965417ae544ab6544ccc5569446bceced6d84aceceeed84a4ef9f64c8ef64ce6f84c4e4e4e4e4e4eb4d7b629deec8ade4f4f4ec4555e0a7d0b7f1a0b1d1a7f7c7d7a7b787976de55d3cece56d6554eee554c9e52ae5c9b6b4e4e4e4ec6014ed62e4febd6",
    ]
    /// From test_delta_pro_3.py.
    static let deltaPro3: [String] = [
        "aa138601b32c078a0502011c02210101fe150f071a0707134422070714442f870637073f0747354a0707070752070707075a0707070762070707076f0977097f098706098f06199706ab059f06d702a706d702cf0607ff06078705078f05079705059a0507070707a20507070707aa0507070707b20507070707ef0507f70507a20407070707aa0407070707b20407071344ba04070714c4c20407070707ca0407070707d20407070707ed000f0d010f0617051f01f50007af0fd905b50f0c46746e662853626f756669bf0f06e70f079f0e06f20e07070707fa0e07070707820d07070707b70c069f0b06c70b079f0a35a70a07af0a07b70a07bf0a079f0905c7090792083a6c6a459a080707cf45c70887f603f708eb46ff08a23497171d9f171aa7171caf1719b2173a6c6a45ba170707cf45e717eb46ef17a234f7173aff17068716138f16349716069f1606cf1607d71607ef1607f716079715971bcd1f07df1f07e71f07ef1f079f1b06a71b57af1b07b71bbf0fbf1b07c71b07df1ba718e71b9704ef1b35f71b87279f1a07a71a07af1a078f19072034",
        "aa130201512cfb890502011c02210101fe150bfafb43f9fb3bf9fe2bf9fb23f9fe03f9f97bf8f973f8fb6bf8fb63f8fb13f8fb0bf8c903f8fb7bfffb73fffb39fefb3bf2f933f2fb2bf2fb23f2fb1bf2fb13f2fb73f1fb6bf1fb63f1fb5bf1fb53f1fb4bf1fb2bf1fb23f1fb5bf0fd53f0eb43f0fb39f0e9f1ebfbfbfbfbfbfbfbfbfbfbfbfbfbfbfbfb2bf0fb23f0fb19f0e9f1ebfbfbfbfbfbfbfbfbfbfbfbfbfbfbfbfb0bf0fb03f0fb79f7e9f1ebfbfbfbfbfbfbfbfbfbfbfbfbfbfbfbfb71f7fb6bf7fb2bf7fa23f7fb1bf7fb13f7fb0bf7fb03f7fb7bf6fb73f66bf86bf657e03bf6fb33f6fb2bf6fb6bf5fb33f5fb2bf5fb23f5f31bf5ef13f55be40bf55be471e0fb33e75be42be72fed7bb4fb73b4fbfa51",
    ]
}

func ecoHex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

/// A driver past sign-in on a plain (encrypt_type 0) link, so captures can be fed as they are.
func ecoReadyDriver(serial: String) throws -> EcoFlowDriver {
    let station = DetectedStation(brand: .ecoflow, model: "", serial: serial, info: ["encryptType": "0"], secret: .ecoflowUserID)
    let driver = try EcoFlowDriver(station: station, secret: "1234567890123456789")
    _ = try driver.start(now: Date())
    // The sign-in reply: src 0x35, 0x35:0x86, payload 00.
    let version: UInt8 = driver.model.family.packetVersion
    let ok = EcoFlowPacket(src: driver.model.family.authAddress, dst: 0x21, cmdSet: 0x35, cmdID: 0x86, payload: [0], version: version)
    XCTAssertEqual(try driver.receive(ok.bytes(), now: Date()), [.ready])
    return driver
}

func ecoLastReading(_ events: [DriverEvent]) -> Reading? {
    for case let .reading(r) in events.reversed() { return r }
    return nil
}

final class EcoFlowCaptureTests: XCTestCase {
    func testCapturedFramesHaveValidChecksums() {
        for h in EcoFlowCaptures.river3 + EcoFlowCaptures.delta3_1500 + EcoFlowCaptures.deltaPro3 {
            let b = ecoHex(h)
            XCTAssertEqual(EcoFlowCRC.crc8(b[0..<4]), b[4])
            XCTAssertEqual(EcoFlowCRC.crc16(b.dropLast(2)), UInt16(b[b.count - 2]) | UInt16(b[b.count - 1]) << 8)
        }
    }

    func testRiver3Telemetry() throws {
        let driver = try ecoReadyDriver(serial: "R655TEST1234")
        XCTAssertEqual(driver.model.name, "River 3 UPS")
        var events: [DriverEvent] = []
        for h in EcoFlowCaptures.river3 {
            let p = try EcoFlowPacket.parse(ecoHex(h), xorPayload: true)
            XCTAssertEqual([p.src, p.cmdSet, p.cmdID], [0x02, 0xFE, 0x15])
            events += try driver.receive(ecoHex(h), now: Date())
        }
        let r = try XCTUnwrap(ecoLastReading(events))
        // Expected values from ha-ef-ble test_river3_exact_values_from_known_packets.
        XCTAssertEqual(r.brand, .ecoflow)
        XCTAssertEqual(r.soc, 75)
        XCTAssertEqual(r.acIn ?? 0, 43.76, accuracy: 0.01)
        XCTAssertEqual(r.acOut ?? 0, 43.76, accuracy: 0.01)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.dcOut, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        XCTAssertNil(r.gridVoltage)
        // Battery at -2 W is idle: no time from the station.
        XCTAssertNil(r.reportedEta)
        XCTAssertEqual(r.canSwitch, [.ac, .dc])
        XCTAssertEqual(driver.state.fields[EcoFlowField.chargeMinutes], 3827)
        XCTAssertEqual(driver.state.fields[EcoFlowField.dischargeMinutes], 3807)
    }

    func testDelta3_1500Gen2Telemetry() throws {
        // A Delta 2 family member (same heartbeats), XOR-obfuscated V2 packets.
        let driver = try ecoReadyDriver(serial: "D361TEST1234")
        XCTAssertEqual(driver.model.family, .delta2)
        var events: [DriverEvent] = []
        for h in EcoFlowCaptures.delta3_1500 { events += try driver.receive(ecoHex(h), now: Date()) }
        let r = try XCTUnwrap(ecoLastReading(events))
        // Expected values from ha-ef-ble test_delta2_plus_exact_values_from_known_packets.
        XCTAssertEqual(r.model, "Delta 3 1500")
        XCTAssertEqual(r.soc, 99.08)
        XCTAssertEqual(r.acIn, 437)
        XCTAssertEqual(r.acOut, 318)
        XCTAssertEqual(r.gridVoltage ?? 0, 225.59, accuracy: 0.01)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.dcOut, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, false)
        // Both remaining times read 5939 min, the "unknown" value.
        XCTAssertNil(r.reportedEta)
    }

    func testDelta2ParsesSamePackets() throws {
        let driver = try ecoReadyDriver(serial: "R331ZEB4ZE1A2345")
        XCTAssertEqual(driver.model.name, "Delta 2")
        var events: [DriverEvent] = []
        for h in EcoFlowCaptures.delta3_1500 { events += try driver.receive(ecoHex(h), now: Date()) }
        let r = try XCTUnwrap(ecoLastReading(events))
        XCTAssertEqual(r.soc, 99.08)
        XCTAssertEqual(r.acIn, 437)
        XCTAssertEqual(r.acOut, 318)
    }

    func testDelta3PlusFamilyTelemetry() throws {
        // Captured on a Delta 3 Max Plus, a Delta 3 Plus variant with the same message.
        for serial in ["D3M1TEST1234", "P351TEST0001"] {
            let driver = try ecoReadyDriver(serial: serial)
            var events: [DriverEvent] = []
            for h in EcoFlowCaptures.delta3MaxPlus { events += try driver.receive(ecoHex(h), now: Date()) }
            let r = try XCTUnwrap(ecoLastReading(events))
            XCTAssertEqual(r.soc, 99)
            XCTAssertEqual(r.acIn, 0)
            XCTAssertEqual(r.acOut, 0)
            XCTAssertEqual(r.dcIn, 0)
            XCTAssertEqual(r.dcOut, 0)
            XCTAssertEqual(r.acOn, true)
            // 12 V off (flow 4), USB on (flow 14).
            XCTAssertEqual(r.dcOn, true)
            XCTAssertNil(r.reportedEta)
            XCTAssertEqual(driver.state.fields[EcoFlowField.chargeMinutes], 12927)
            XCTAssertEqual(driver.state.fields[EcoFlowField.dischargeMinutes], 8831)
        }
    }

    func testDeltaPro3Telemetry() throws {
        let driver = try ecoReadyDriver(serial: "MR51TEST12345678")
        var events: [DriverEvent] = []
        for h in EcoFlowCaptures.deltaPro3 { events += try driver.receive(ecoHex(h), now: Date()) }
        let r = try XCTUnwrap(ecoLastReading(events))
        // Expected values from ha-ef-ble test_delta_pro_3.
        XCTAssertEqual(r.soc, 59.35)
        XCTAssertEqual(r.acIn, 148)
        XCTAssertEqual(r.acOut, 147)
        XCTAssertEqual(r.dcIn, 0)
        XCTAssertEqual(r.acOn, true)
        XCTAssertEqual(r.dcOn, true) // USB on, 12 V off
    }

    func testPacketsSplitAcrossNotifications() throws {
        let driver = try ecoReadyDriver(serial: "R655TEST1234")
        let joined = EcoFlowCaptures.river3.map(ecoHex).reduce([], +)
        var events: [DriverEvent] = []
        var i = 0
        while i < joined.count {
            events += try driver.receive(Array(joined[i..<min(i + 20, joined.count)]), now: Date())
            i += 20
        }
        XCTAssertEqual(ecoLastReading(events)?.soc, 75)
        XCTAssertEqual(driver.state.fields[EcoFlowField.chargeMinutes], 3827)
    }

    func testRepeatedValuesEmitNoNewReading() throws {
        let driver = try ecoReadyDriver(serial: "R655TEST1234")
        let first = EcoFlowCaptures.river3[0]
        XCTAssertNotNil(ecoLastReading(try driver.receive(ecoHex(first), now: Date())))
        XCTAssertNil(ecoLastReading(try driver.receive(ecoHex(first), now: Date())))
    }
}
