import XCTest
@testable import BluettiCore

final class OutageTests: XCTestCase {
    /// A row the way poe.pl.ua writes it; `pattern` has one character per half hour.
    private func row(_ queue: String, _ pattern: String) -> String {
        let cells = pattern.map { ch -> String in
            let s = ch == "X" ? "gpv-s2" : ch == "~" ? "gpv-s3" : "gpv-s1"
            return "<td class=\"gpv-c \(s) gpv-h gpv-past\" title=\"\(queue)\"></td>"
        }
        return "<tr class=\"gpv-first\"><td class=\"gpv-q\" title=\"Черга\">\(queue)</td>\(cells.joined())</tr>"
    }

    private func page(_ rows: [String]) -> String {
        """
        <div class="gpvinfodetail">У зв'язку зі складною ситуацією…</div>
        <table class="gpv-table"><thead><tr><th class="gpv-q" rowspan="2">Черга</th></tr></thead>
        <tbody>\(rows.joined(separator: "\n"))</tbody></table>
        <table class="gpv-vtable"><tr><td class="gpv-q">1.1</td></tr></table>
        """
    }

    // 05.12.2026, sub-queue 6.2 as published: off 05:00–06:30, 10:30–13:30, 16:30–19:30, 22:30–24:00.
    private let q62 = "..........XXX~......." + "XXXXXX~.....XXXXXX~.....XXX"

    private func at(_ h: Int, _ m: Int = 0, day: Int = 5) -> Date {
        kyivCalendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    func testParse() throws {
        XCTAssertEqual(q62.count, 48)
        let q = try XCTUnwrap(parsePoltavaSchedule(page([row("6.1", String(repeating: ".", count: 48)), row("6.2", q62)])))
        XCTAssertEqual(q.keys.sorted(), ["6.1", "6.2"])
        XCTAssertEqual(q["6.2"]?[10], .off)
        XCTAssertEqual(q["6.2"]?[13], .maybe)
        XCTAssertEqual(q["6.2"]?[14], .on)

        XCTAssertNil(parsePoltavaSchedule(""))
        XCTAssertEqual(parsePoltavaSchedule("<div>На 5 липня 2026 року застосування графіка … не прогнозується.</div>"), [:])
        XCTAssertNil(parsePoltavaSchedule(page([row("6.2", "XX")])), "a row without 48 slots is not trusted")
        XCTAssertEqual(poltavaDateString(at(0)), "05-12-2026")
    }

    func testPeriods() throws {
        let today = DaySchedule(day: at(0), queues: ["6.2": try XCTUnwrap(parsePoltavaSchedule(page([row("6.2", q62)])))["6.2"]!])
        let tomorrow = DaySchedule(day: at(0, day: 6), queues: ["6.2": Array("XX~" + String(repeating: ".", count: 45)).map {
            $0 == "X" ? Slot.off : $0 == "~" ? .maybe : .on
        }])
        let p = offPeriods([tomorrow, today], queue: "6.2")
        XCTAssertEqual(p.count, 4)
        XCTAssertEqual(p[0], OffPeriod(start: at(5), end: at(6, 30), latestEnd: at(7)))
        XCTAssertEqual(p[1], OffPeriod(start: at(10, 30), end: at(13, 30), latestEnd: at(14)))
        // 22:30 today runs on into tomorrow
        XCTAssertEqual(p[3], OffPeriod(start: at(22, 30), end: at(1, day: 6), latestEnd: at(1, 30, day: 6)))

        // With the grid on: 13:34 is past the 10:30–13:30 outage (its switching
        // half hour runs to 14:00), so the next one is 16:30.
        XCTAssertEqual(nextOffPeriod(p, now: at(13, 34))?.start, at(16, 30))
        XCTAssertEqual(nextOffPeriod(p, now: at(10, 45))?.start, at(10, 30), "may still go off")
        XCTAssertEqual(nextOffPeriod(p, now: at(11, 30))?.start, at(16, 30), "skipped by the operator")

        // a day with no outages planned
        XCTAssertEqual(offPeriods([DaySchedule(day: at(0), queues: [:])], queue: "6.2"), [])
        // a day without this queue breaks the run
        XCTAssertEqual(offPeriods([today, DaySchedule(day: at(0, day: 6), queues: ["1.1": []])], queue: "6.2").last?.end, at(0, day: 6))
    }

    func testForecast() {
        let p = OffPeriod(start: at(10, 30), end: at(13, 30), latestEnd: at(14))
        let f = { (now: Date, off: Bool, soc: Double, out: Double, inp: Double) in
            outageForecast(periods: [p], now: now, gridOff: off, soc: soc, capacityWh: 2048, outputW: out, inputW: inp)
        }
        // Grid off at 13:00, an hour to go: 50 % of 2048 Wh at 400 W lasts 2 h 34 min.
        XCTAssertEqual(f(at(13), true, 50, 400, 0)?.verdict, .enough)
        XCTAssertEqual(f(at(13), true, 50, 400, 0)?.runtime, 154)
        XCTAssertEqual(f(at(13), true, 50, 400, 0)?.phase, .now)
        // 10 % at 400 W: 31 min, the grid may be back at 13:30 but should be by 14:00.
        XCTAssertEqual(f(at(13), true, 10, 400, 0)?.verdict, .tight)
        // 5 %: 15 min, before the outage ends.
        XCTAssertEqual(f(at(13), true, 5, 400, 0)?.verdict, .short)
        // Solar covers the load.
        XCTAssertEqual(f(at(13), true, 5, 300, 400)?.verdict, .enough)
        // Off outside the schedule: nobody knows when it is back.
        XCTAssertEqual(f(at(15), true, 80, 400, 0)?.phase, .unscheduled)
        XCTAssertEqual(f(at(15), true, 80, 400, 0)?.verdict, .tight)

        // Grid on at 09:00, next outage 10:30–14:00 (3.5 h): 40 % at 300 W lasts 2 h 44 min…
        XCTAssertEqual(f(at(9), false, 40, 300, 300)?.verdict, .short)
        // …unless the grid charges it for 1.5 h at 1000 W first.
        XCTAssertEqual(f(at(9), false, 40, 300, 1300)?.verdict, .enough)
        XCTAssertEqual(f(at(9), false, 40, 300, 300)?.phase, .next)
        // Nothing scheduled after it.
        XCTAssertNil(f(at(15), false, 40, 300, 300))
    }
}
