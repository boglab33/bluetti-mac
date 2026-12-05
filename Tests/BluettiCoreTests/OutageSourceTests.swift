import XCTest
@testable import BluettiCore

final class OutageSourceTests: XCTestCase {
    private func day(_ d: Int) -> Date {
        kyivCalendar.date(from: DateComponents(year: 2026, month: 12, day: d))!
    }

    func testDTEK() throws {
        // 05.12.2026 keyed by Kyiv midnight (1796421600) and 06.12 by UTC midnight (1796515200).
        var hours = (1...24).map { "\"\($0)\":\"yes\"" }
        hours[5] = "\"6\":\"no\""      // 05:00–06:00 off
        hours[6] = "\"7\":\"first\""   // 06:00–06:30 off
        hours[7] = "\"8\":\"msecond\"" // 07:30–08:00 maybe (slot 15)
        let h = "{\(hours.joined(separator: ","))}"
        let text = """
        {"fact":{"data":{"1796421600":{"GPV6.2":\(h),"GPV1.1":{"1":"yes"}},"1796515200":{"GPV6.2":\(h)}},"today":1796421600},
         "attention":{"text":"Увага! Через пошкодження застосовуються аварійні відключення.\\nГрафіки не діють."}}
        """
        let f = try XCTUnwrap(parseDTEKSchedule(Data(text.utf8)))
        XCTAssertEqual(f.days.map(\.day), [day(5), day(6)])
        let q = try XCTUnwrap(f.days[0].queues["6.2"])
        XCTAssertNil(f.days[0].queues["1.1"], "an incomplete queue is dropped")
        XCTAssertEqual(Array(q[9...16]), [.on, .off, .off, .off, .on, .on, .maybe, .on])
        XCTAssertNotNil(f.emergency)

        XCTAssertNil(emergencyNotice("За наказом НЕК Укренерго діють стабілізаційні відключення.\nБудь ласка, розумно споживайте електроенергію — це допоможе уникнути екстрених відключень."))
        XCTAssertNotNil(emergencyNotice("У Києві діють екстрені відключення."))
        XCTAssertNotNil(emergencyNotice("Графіки погодинних відключень не застосовуються."))
        // A day without data comes as an empty list.
        XCTAssertEqual(parseDTEKSchedule(Data(#"{"fact":{"data":[]}}"#.utf8))?.days, [])
    }

    func testYasno() throws {
        let text = """
        {"1.1":{"today":{"slots":[{"start":0,"end":60,"type":"NotPlanned"},{"start":60,"end":270,"type":"Definite"},
          {"start":270,"end":1440,"type":"NotPlanned"}],"date":"2026-12-05T00:00:00+02:00","status":"ScheduleApplies"},
          "tomorrow":{"slots":[],"date":"2026-12-06T00:00:00+02:00","status":"WaitingForSchedule"}},
         "2.1":{"today":{"slots":[],"date":"2026-12-05T00:00:00+02:00","status":"NoOutages"}}}
        """
        let f = try XCTUnwrap(parseYasnoSchedule(Data(text.utf8)))
        XCTAssertEqual(f.days.map(\.day), [day(5)], "tomorrow is not published yet")
        let q = try XCTUnwrap(f.days[0].queues["1.1"])
        XCTAssertEqual(Array(q[0...9]), [.on, .on, .off, .off, .off, .off, .off, .off, .off, .on])
        XCTAssertEqual(f.days[0].queues["2.1"], Array(repeating: .on, count: 48))
        XCTAssertNil(f.emergency)

        let em = #"{"1.1":{"today":{"slots":[],"date":"2026-12-05T00:00:00+02:00","status":"EmergencyShutdowns"}}}"#
        XCTAssertNotNil(parseYasnoSchedule(Data(em.utf8))?.emergency)
    }

    func testMykolaiv() throws {
        let active = """
        [{"id":212,"from":"2026-12-04T22:00:00.000000Z","to":"2026-12-05T21:59:00.000000Z","series":[
          {"time_series_id":17,"outage_queue_id":26,"type":"OFF"},{"time_series_id":18,"outage_queue_id":26,"type":"SURE_OFF"},
          {"time_series_id":19,"outage_queue_id":26,"type":"PROBABLY_OFF"}]}]
        """
        let queues = #"[{"id":14,"name":"1.1"},{"id":26,"name":"6.1"}]"#
        let series = (1...48).map { i in
            String(format: #"{"id":%d,"start":"%02d:%02d:00"}"#, i, (i - 1) / 2, (i - 1) % 2 * 30)
        }
        let f = try XCTUnwrap(parseMykolaivSchedule(active: Data(active.utf8), queues: Data(queues.utf8),
                                                    series: Data("[\(series.joined(separator: ","))]".utf8)))
        XCTAssertEqual(f.days.map(\.day), [day(5)])
        XCTAssertEqual(Array(f.days[0].queues["6.1"]![15...19]), [.on, .off, .off, .maybe, .on]) // 08:00–09:30
        XCTAssertEqual(f.days[0].queues["1.1"], Array(repeating: .on, count: 48))
    }

    func testPoltavaEmergency() {
        let rows = #"[{"unloaddata":"05-12-2026","unloadingtypename":"ГОП","note":"з 00:00 по 23:59"},{"unloaddata":"05-12-2026","unloadingtypename":"ГАВ","note":"з 14:00","unloadingreasonname":"за розпорядженням НЕК «Укренерго»"}]"#
        XCTAssertEqual(parsePoltavaEmergency(Data(rows.utf8), day: day(5)), "ГАВ з 14:00 за розпорядженням НЕК «Укренерго»")
        XCTAssertNil(parsePoltavaEmergency(Data(rows.utf8), day: day(6)))
    }

    func testRegions() {
        XCTAssertEqual(Set(outageRegions.map(\.id)).count, outageRegions.count)
        XCTAssertEqual(sortQueues(["10.1", "1.2", "2.1", "1.1"]), ["1.1", "1.2", "2.1", "10.1"])
        XCTAssertNotNil(outageRegion("lviv")?.attribution)
        XCTAssertNil(outageRegion("poltava")?.attribution)
    }
}
