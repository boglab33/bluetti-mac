// Planned hourly outage schedules (ГПВ) from the grid operator, and whether
// the battery lasts until the grid is back.
//
// Poltavaoblenergo (poe.pl.ua) publishes one table per day: 12 sub-queues
// (1.1 ... 6.2) in half-hour slots, each "on", "off" or "maybe" (the half hour
// after an outage while the grid is switched back, power may still be off).

import Foundation

public enum Slot: String, Codable, Sendable {
    case on, off, maybe
}

/// Sub-queues in the order the operator lists them.
public let outageQueues: [String] = (1...6).flatMap { q in [1, 2].map { "\(q).\($0)" } }

public let kyivTimeZone = TimeZone(identifier: "Europe/Kyiv") ?? TimeZone(identifier: "Europe/Kiev") ?? .current

public var kyivCalendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = kyivTimeZone
    return c
}

/// One day of the schedule.
public struct DaySchedule: Codable, Equatable, Sendable {
    /// Midnight, Kyiv time.
    public var day: Date
    /// 48 half-hour slots per sub-queue. Empty: no outages planned that day.
    public var queues: [String: [Slot]]

    public init(day: Date, queues: [String: [Slot]]) {
        self.day = day
        self.queues = queues
    }
}

// MARK: - Poltavaoblenergo

/// The day as poe.pl.ua expects it: "05-12-2026".
public func poltavaDateString(_ day: Date) -> String {
    let c = kyivCalendar.dateComponents([.year, .month, .day], from: day)
    return String(format: "%02d-%02d-%04d", c.day ?? 0, c.month ?? 0, c.year ?? 0)
}

/// Parses the HTML that `POST https://www.poe.pl.ua/customs/newgpv-info.php`
/// returns. nil: nothing published yet (empty answer) or a page we do not
/// understand. Empty: no outages planned that day.
public func parsePoltavaSchedule(_ html: String) -> [String: [Slot]]? {
    guard let table = matches(#"<table class="gpv-table".*?</table>"#, in: html).first?.first else {
        return html.contains("не прогнозується") ? [:] : nil
    }
    var queues: [String: [Slot]] = [:]
    for row in matches(#"<tr[^>]*>(.*?)</tr>"#, in: table) {
        guard let name = matches(#"<td class="gpv-q"[^>]*>\s*(\d\.\d)\s*</td>"#, in: row[1]).first?[1] else { continue }
        let slots = matches(#"<td class="(gpv-c[^"]*)""#, in: row[1]).map { cell -> Slot? in
            let cls = cell[1]
            if cls.contains("gpv-s1") { return .on }
            if cls.contains("gpv-s2") { return .off }
            if cls.contains("gpv-s3") { return .maybe }
            return nil
        }
        if slots.count == 48, !slots.contains(nil), queues[name] == nil {
            queues[name] = slots.compactMap { $0 }
        }
    }
    return queues.isEmpty ? nil : queues
}

/// All matches of `pattern`; each is [whole match, group 1, ...].
private func matches(_ pattern: String, in text: String) -> [[String]] {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
        (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}

// MARK: - Outages

public struct OffPeriod: Equatable, Sendable {
    public var start: Date
    /// End of the definite "off" part: the grid may be back from here...
    public var end: Date
    /// ...and should be back by here (end of the switching half hour).
    public var latestEnd: Date

    public init(start: Date, end: Date, latestEnd: Date) {
        self.start = start
        self.end = end
        self.latestEnd = latestEnd
    }
}

/// Outages of one sub-queue, merged across midnight. A day without data for
/// the queue breaks the run.
public func offPeriods(_ days: [DaySchedule], queue: String) -> [OffPeriod] {
    var out: [OffPeriod] = []
    var current: OffPeriod?
    var lastDay: Date?
    let cal = kyivCalendar
    for day in days.sorted(by: { $0.day < $1.day }) {
        let slots: [Slot]
        if day.queues.isEmpty {
            slots = Array(repeating: .on, count: 48)
        } else if let s = day.queues[queue], s.count == 48 {
            slots = s
        } else {
            if let c = current { out.append(c); current = nil }
            continue
        }
        if let lastDay, cal.date(byAdding: .day, value: 1, to: lastDay) != day.day, let c = current {
            out.append(c)
            current = nil
        }
        lastDay = day.day
        for (i, slot) in slots.enumerated() {
            let t = day.day.addingTimeInterval(Double(i) * 1800)
            let next = t.addingTimeInterval(1800)
            switch slot {
            case .on:
                if let c = current { out.append(c); current = nil }
            case .off:
                if current == nil { current = OffPeriod(start: t, end: next, latestEnd: next) }
                current!.end = next
                current!.latestEnd = next
            case .maybe:
                if current == nil { current = OffPeriod(start: t, end: t, latestEnd: next) }
                current!.latestEnd = next
            }
        }
    }
    if let c = current { out.append(c) }
    return out
}

public enum OutageVerdict: String, Equatable, Sendable {
    /// The battery lasts until the grid is back, with a margin.
    case enough
    /// Close, or nobody knows when the grid is back.
    case tight
    /// The battery runs out before the grid is back.
    case short
}

public struct OutageForecast: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The grid is off now, as scheduled.
        case now
        /// The grid is on; this is the next scheduled outage.
        case next
        /// The grid is off but the schedule does not say so.
        case unscheduled
    }

    public var phase: Phase
    public var period: OffPeriod?
    /// Minutes the battery lasts at the recent load; nil if it is not running down.
    public var runtime: Int?
    public var verdict: OutageVerdict
    /// The load the runtime assumes, W.
    public var loadW: Double = 0
    /// Battery level the runtime starts from: now, or projected to the start of the next outage.
    public var startSoc: Double = 0
}

/// - Parameters:
///   - gridOff: what the station measures.
///   - outputW, inputW: average output and input over the last minutes. While
///     the grid is off all input is solar/DC; while it is on, input may be the
///     grid charging the battery.
///   - margin: the battery must last this much longer than the outage to be "enough".
/// The coming outage while the grid is on. One that has started already is
/// left out once its definite part is over or half an hour has passed: the
/// grid is back, or the operator skipped it.
public func nextOffPeriod(_ periods: [OffPeriod], now: Date) -> OffPeriod? {
    periods.first { $0.end > $0.start && $0.end > now && $0.start.addingTimeInterval(30 * 60) > now }
}

public func outageForecast(periods: [OffPeriod], now: Date, gridOff: Bool, soc: Double, capacityWh: Double,
                           outputW: Double, inputW: Double, margin: TimeInterval = 30 * 60) -> OutageForecast? {
    let energy = max(0, min(100, soc)) / 100 * capacityWh
    func runtime(_ wh: Double, drain: Double) -> Double? { drain > 5 ? wh / drain * 3600 : nil }
    func verdict(_ lasts: Double?, from: Date, _ p: OffPeriod) -> OutageVerdict {
        guard let lasts else { return .enough }
        if lasts < p.end.timeIntervalSince(from) { return .short }
        if lasts < p.latestEnd.timeIntervalSince(from) + margin { return .tight }
        return .enough
    }
    func minutes(_ s: Double?) -> Int? { s.map { Int(($0 / 60).rounded()) } }

    if gridOff {
        let lasts = runtime(energy, drain: outputW - inputW)
        // The grid goes off within half an hour after the scheduled start; allow a
        // few minutes of clock difference before it.
        guard let p = periods.first(where: { $0.start.addingTimeInterval(-15 * 60) <= now && now < $0.latestEnd }) else {
            return OutageForecast(phase: .unscheduled, period: nil, runtime: minutes(lasts),
                                  verdict: lasts == nil ? .enough : .tight, loadW: outputW, startSoc: soc)
        }
        return OutageForecast(phase: .now, period: p, runtime: minutes(lasts), verdict: verdict(lasts, from: now, p),
                              loadW: outputW, startSoc: soc)
    }

    guard let p = nextOffPeriod(periods, now: now) else { return nil }
    // Grid charging until the outage starts; solar is ignored during it.
    let from = max(now, p.start)
    let charged = min(capacityWh, energy + max(0, inputW - outputW) * from.timeIntervalSince(now) / 3600)
    let lasts = runtime(charged, drain: outputW)
    return OutageForecast(phase: .next, period: p, runtime: minutes(lasts), verdict: verdict(lasts, from: from, p),
                          loadW: outputW, startSoc: charged / capacityWh * 100)
}
