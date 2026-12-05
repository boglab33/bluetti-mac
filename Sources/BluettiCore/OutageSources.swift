// Outage schedules for the regions of Ukraine, and parsers for the formats
// they come in. The app downloads; everything here is pure and tested.
//
// Sources, checked 05.12.2026:
// - YASNO (Kyiv city, Dnipro region): official JSON with day status, which
//   also says when emergency outages replace the schedule.
// - Poltavaoblenergo and Mykolaivoblenergo: the operators' own endpoints.
// - Everyone else: GitHub mirrors in DTEK's format, scraped from the operators'
//   sites every few minutes (OE_OUTAGE_DATA, outage-data-ua).

import Foundation

public struct ScheduleFetch: Equatable, Sendable {
    public var days: [DaySchedule]
    /// The operator's notice that emergency outages are in force.
    public var emergency: String?

    public init(days: [DaySchedule], emergency: String? = nil) {
        self.days = days
        self.emergency = emergency
    }
}

public enum ScheduleSource: Equatable, Sendable {
    case poltava
    case mykolaiv
    case yasno(region: Int, dso: Int)
    /// A JSON file in DTEK's format.
    case dtekMirror(URL)
}

public enum AddressSource: Equatable, Sendable {
    case poltava
    case mykolaiv
    case yasno(region: Int, dso: Int, hasCities: Bool)
    /// The "poweron" API several operators share (Lviv, Ternopil, Zakarpattia).
    case poweron(base: URL, byAccounts: Bool)
}

public struct OutageRegion: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let operatorName: String
    public let schedule: ScheduleSource
    public let address: AddressSource?
    /// Where people look up their queue on the operator's site.
    public let lookupPage: URL?

    /// Credit the data's source asks for, with a link.
    public var attribution: (text: String, url: URL)? {
        guard case .dtekMirror(let url) = schedule else { return nil }
        if url.path.contains("OE_OUTAGE_DATA") {
            return (loc("Schedule data: OE_OUTAGE_DATA · report a wrong schedule in t.me/OUTAGE_CHAT"),
                    URL(string: "https://t.me/OUTAGE_CHAT")!)
        }
        return (loc("Schedule data: outage-data-ua (scraped from the DTEK site)"),
                URL(string: "https://github.com/uapowerguardkit/outage-data-ua")!)
    }
}

private func yaroslav(_ file: String) -> ScheduleSource {
    .dtekMirror(URL(string: "https://raw.githubusercontent.com/yaroslav2901/OE_OUTAGE_DATA/main/data/\(file)")!)
}

private func powerguard(_ file: String) -> ScheduleSource {
    .dtekMirror(URL(string: "https://raw.githubusercontent.com/uapowerguardkit/outage-data-ua/main/data/\(file)")!)
}

private func url(_ s: String) -> URL { URL(string: s)! }

public let outageRegions: [OutageRegion] = [
    OutageRegion(id: "kyiv", name: loc("Kyiv"), operatorName: loc("DTEK Kyiv Electric Networks (YASNO)"),
                 schedule: .yasno(region: 25, dso: 902), address: .yasno(region: 25, dso: 902, hasCities: false),
                 lookupPage: url("https://yasno.ua/grafiki-vidklyuchen")),
    OutageRegion(id: "kyiv-region", name: loc("Kyiv region"), operatorName: loc("DTEK Kyiv Regional Electric Networks"),
                 schedule: powerguard("kyiv-region.json"), address: nil,
                 lookupPage: url("https://www.dtek-krem.com.ua/ua/shutdowns")),
    OutageRegion(id: "dnipro", name: loc("Dnipro region (DTEK)"), operatorName: loc("DTEK Dnipro Electric Networks (YASNO)"),
                 schedule: .yasno(region: 3, dso: 301), address: .yasno(region: 3, dso: 301, hasCities: true),
                 lookupPage: url("https://yasno.ua/grafiki-vidklyuchen")),
    OutageRegion(id: "dnipro-cek", name: loc("Dnipro region (CEK)"), operatorName: loc("CEK (YASNO)"),
                 schedule: .yasno(region: 3, dso: 303), address: .yasno(region: 3, dso: 303, hasCities: true),
                 lookupPage: url("https://www.cek.dp.ua")),
    OutageRegion(id: "odesa", name: loc("Odesa region"), operatorName: loc("DTEK Odesa Electric Networks"),
                 schedule: powerguard("odesa.json"), address: nil,
                 lookupPage: url("https://www.dtek-oem.com.ua/ua/shutdowns")),
    OutageRegion(id: "lviv", name: loc("Lviv region"), operatorName: loc("Lvivoblenergo"),
                 schedule: yaroslav("Lvivoblenerho.json"),
                 address: .poweron(base: url("https://power-api.loe.lviv.ua"), byAccounts: true),
                 lookupPage: url("https://poweron.loe.lviv.ua")),
    OutageRegion(id: "poltava", name: loc("Poltava region"), operatorName: loc("Poltavaoblenergo"),
                 schedule: .poltava, address: .poltava,
                 lookupPage: url("https://www.poe.pl.ua/disconnection/power-outages/")),
    OutageRegion(id: "mykolaiv", name: loc("Mykolaiv region"), operatorName: loc("Mykolaivoblenergo"),
                 schedule: .mykolaiv, address: .mykolaiv, lookupPage: url("https://off.energy.mk.ua")),
    OutageRegion(id: "ternopil", name: loc("Ternopil region"), operatorName: loc("Ternopiloblenergo"),
                 schedule: yaroslav("Ternopiloblenerho.json"),
                 address: .poweron(base: url("https://api-poweron.toe.com.ua"), byAccounts: false),
                 lookupPage: url("https://poweron.toe.com.ua")),
    OutageRegion(id: "zakarpattia", name: loc("Zakarpattia region"), operatorName: loc("Zakarpattiaoblenergo"),
                 schedule: yaroslav("Zakarpattiaoblenerho.json"),
                 address: .poweron(base: url("https://api-outage-zakarpat-energy.inneti.net"), byAccounts: false),
                 lookupPage: url("https://zakarpat.energy")),
    OutageRegion(id: "ivano-frankivsk", name: loc("Ivano-Frankivsk region"), operatorName: loc("Prykarpattiaoblenergo"),
                 schedule: yaroslav("Prykarpattiaoblenerho.json"), address: nil,
                 lookupPage: url("https://be-svitlo.oe.if.ua")),
    OutageRegion(id: "zhytomyr", name: loc("Zhytomyr region"), operatorName: loc("Zhytomyroblenergo"),
                 schedule: yaroslav("Zhytomyroblenergo.json"), address: nil,
                 lookupPage: url("https://www.ztoe.com.ua/unhooking-search.php")),
    OutageRegion(id: "khmelnytskyi", name: loc("Khmelnytskyi region"), operatorName: loc("Khmelnytskoblenergo"),
                 schedule: yaroslav("Khmelnytskoblenerho.json"), address: nil,
                 lookupPage: url("https://hoe.com.ua/page/pogodinni-vidkljuchennja")),
    OutageRegion(id: "rivne", name: loc("Rivne region"), operatorName: loc("Rivneoblenergo"),
                 schedule: yaroslav("Rivneoblenergo.json"), address: nil,
                 lookupPage: url("https://www.roe.vsei.ua/disconnections")),
    OutageRegion(id: "zaporizhzhia", name: loc("Zaporizhzhia region"), operatorName: loc("Zaporizhzhiaoblenergo"),
                 schedule: yaroslav("Zaporizhzhiaoblenergo.json"), address: nil,
                 lookupPage: url("https://www.zoe.com.ua/outage/")),
    OutageRegion(id: "kharkiv", name: loc("Kharkiv region"), operatorName: loc("Kharkivoblenergo"),
                 schedule: yaroslav("Kharkivoblenerho.json"), address: nil,
                 lookupPage: url("https://www.oblenergo.kharkov.ua")),
    OutageRegion(id: "chernihiv", name: loc("Chernihiv region"), operatorName: loc("Chernihivoblenergo"),
                 schedule: yaroslav("Chernihivoblenergo.json"), address: nil,
                 lookupPage: url("https://www.energy.cn.ua")),
    OutageRegion(id: "cherkasy", name: loc("Cherkasy region"), operatorName: loc("Cherkasyoblenergo"),
                 schedule: yaroslav("Cherkasyoblenergo.json"), address: nil,
                 lookupPage: url("https://www.cherkasyoblenergo.com")),
]

public func outageRegion(_ id: String) -> OutageRegion? {
    outageRegions.first { $0.id == id }
}

/// "1.2" before "10.1": numeric order of queue names.
public func sortQueues(_ names: some Sequence<String>) -> [String] {
    names.sorted { a, b in
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        return x.lexicographicallyPrecedes(y)
    }
}

/// Kyiv midnight of the day `date` falls in.
private func kyivDay(_ date: Date) -> Date { kyivCalendar.startOfDay(for: date) }

private func json(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }

// MARK: - DTEK format (GitHub mirrors)

/// Each hour's value covers two half hours.
private let dtekHalves: [String: (Slot, Slot)] = [
    "yes": (.on, .on), "no": (.off, .off), "first": (.off, .on), "second": (.on, .off),
    "maybe": (.maybe, .maybe), "mfirst": (.maybe, .on), "msecond": (.on, .maybe),
]

/// `{"fact":{"data":{"<unix day>":{"GPV1.1":{"1":"yes",…,"24":"no"}}}}, "attention":{"text":…}}`
public func parseDTEKSchedule(_ data: Data) -> ScheduleFetch? {
    guard let root = json(data) as? [String: Any], let fact = root["fact"] as? [String: Any] else { return nil }
    var days: [DaySchedule] = []
    for (key, value) in fact["data"] as? [String: Any] ?? [:] {
        guard let ts = Double(key), let groups = value as? [String: Any] else { continue }
        // Most files key days by Kyiv midnight, some by UTC midnight: both fall
        // in the right Kyiv day three hours later.
        let day = kyivDay(Date(timeIntervalSince1970: ts + 3 * 3600))
        var queues: [String: [Slot]] = [:]
        for (name, hours) in groups {
            guard name.hasPrefix("GPV"), let hours = hours as? [String: Any] else { continue }
            var slots: [Slot] = []
            for h in 1...24 {
                guard let v = hours[String(h)] as? String, let pair = dtekHalves[v] else { break }
                slots += [pair.0, pair.1]
            }
            if slots.count == 48 { queues[String(name.dropFirst(3))] = slots }
        }
        if !queues.isEmpty { days.append(DaySchedule(day: day, queues: queues)) }
    }
    let attention = (root["attention"] as? [String: Any])?["text"] as? String
    return ScheduleFetch(days: days.sorted { $0.day < $1.day }, emergency: attention.flatMap(emergencyNotice))
}

/// The notice, if it says the schedules are replaced by emergency outages.
public func emergencyNotice(_ text: String) -> String? {
    // Not just the words: the usual notice asks to save power "щоб уникнути
    // екстрених відключень" while the schedule applies.
    let t = text.lowercased()
    let patterns = [
        #"(застосов\w*|діють|діятимуть|запроваджен\w*|введен\w*)\s+(аварійн|екстрен)"#,
        #"(аварійн|екстрен)\w*\s+відключен\w*\s+(застосов|діють|запроваджен|введен)"#,
        #"графік\w*(\s+\S+){0,3}\s+(не діють|не застосов)"#,
    ]
    guard patterns.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) else { return nil }
    let clean = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.count > 240 ? String(clean.prefix(240)) + "…" : clean
}

// MARK: - YASNO

/// `{"1.1":{"today":{"slots":[{"start":0,"end":60,"type":"NotPlanned"},…],"date":"…+02:00","status":"ScheduleApplies"},"tomorrow":{…}}}`
public func parseYasnoSchedule(_ data: Data) -> ScheduleFetch? {
    guard let root = json(data) as? [String: Any], !root.isEmpty else { return nil }
    let iso = ISO8601DateFormatter()
    var byDay: [Date: [String: [Slot]]] = [:]
    var emergency = false
    for (queue, value) in root {
        guard let groups = value as? [String: Any] else { continue }
        for key in ["today", "tomorrow"] {
            guard let d = groups[key] as? [String: Any], let dateText = d["date"] as? String,
                  let date = iso.date(from: dateText) else { continue }
            let day = kyivDay(date)
            switch d["status"] as? String {
            case "EmergencyShutdowns":
                emergency = true
            case "NoOutages":
                byDay[day, default: [:]][queue] = Array(repeating: .on, count: 48)
            case "ScheduleApplies":
                let spans = (d["slots"] as? [[String: Any]] ?? []).compactMap { s -> (Int, Int, Slot)? in
                    guard let a = s["start"] as? Int, let b = s["end"] as? Int else { return nil }
                    switch s["type"] as? String {
                    case "Definite": return (a, b, .off)
                    case "Possible", "Probable": return (a, b, .maybe)
                    default: return (a, b, .on)
                    }
                }
                byDay[day, default: [:]][queue] = (0..<48).map { i in
                    let mid = i * 30 + 15
                    return spans.first { $0.0 <= mid && mid < $0.1 }?.2 ?? .on
                }
            default:
                continue // waiting for the schedule
            }
        }
    }
    let days = byDay.map { DaySchedule(day: $0.key, queues: $0.value) }.sorted { $0.day < $1.day }
    return ScheduleFetch(days: days, emergency: emergency
        ? loc("The operator has switched to emergency outages; the schedule does not apply.") : nil)
}

// MARK: - Mykolaivoblenergo

/// `active`: `[{"from":"…Z","series":[{"time_series_id":17,"outage_queue_id":26,"type":"OFF"}]}]`
/// (only the half hours that are not on); `queues`: `[{"id":14,"name":"1.1"}]`;
/// `series`: `[{"id":1,"start":"00:00:00"}]`.
public func parseMykolaivSchedule(active: Data, queues: Data, series: Data) -> ScheduleFetch? {
    guard let days = json(active) as? [[String: Any]],
          let qs = json(queues) as? [[String: Any]], let ts = json(series) as? [[String: Any]] else { return nil }
    var queueName: [Int: String] = [:]
    for q in qs { if let id = q["id"] as? Int, let name = q["name"] as? String { queueName[id] = name } }
    var slotIndex: [Int: Int] = [:]
    for t in ts {
        guard let id = t["id"] as? Int, let start = t["start"] as? String else { continue }
        let parts = start.split(separator: ":").compactMap { Int($0) }
        if parts.count >= 2 { slotIndex[id] = parts[0] * 2 + parts[1] / 30 }
    }
    let iso = ISO8601DateFormatter()
    var out: [DaySchedule] = []
    for d in days {
        // "2026-12-04T22:00:00.000000Z": six fractional digits, which the formatter does not take.
        guard let fromText = (d["from"] as? String)?
                .replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression),
              let from = iso.date(from: fromText) else { continue }
        var queues = Dictionary(uniqueKeysWithValues: queueName.values.map { ($0, Array(repeating: Slot.on, count: 48)) })
        for s in d["series"] as? [[String: Any]] ?? [] {
            guard let q = (s["outage_queue_id"] as? Int).flatMap({ queueName[$0] }),
                  let i = (s["time_series_id"] as? Int).flatMap({ slotIndex[$0] }), i < 48 else { continue }
            switch s["type"] as? String {
            case "OFF", "SURE_OFF": queues[q]?[i] = .off
            case "PROBABLY_OFF": queues[q]?[i] = .maybe
            default: break
            }
        }
        out.append(DaySchedule(day: kyivDay(from.addingTimeInterval(3 * 3600)), queues: queues))
    }
    return out.isEmpty ? nil : ScheduleFetch(days: out.sorted { $0.day < $1.day })
}

// MARK: - Poltavaoblenergo notices

/// `[{"unloaddata":"05-12-2026","unloadingtypename":"ГАВ","note":"з 00:00 по 23:59",…}]`:
/// emergency (ГАВ, СГАВ) entries for the day.
public func parsePoltavaEmergency(_ data: Data, day: Date) -> String? {
    guard let rows = json(data) as? [[String: Any]] else { return nil }
    let date = poltavaDateString(day)
    let hits = rows.filter { ($0["unloaddata"] as? String) == date && (($0["unloadingtypename"] as? String) ?? "").contains("ГАВ") }
    guard !hits.isEmpty else { return nil }
    return hits.map { r in
        [r["unloadingtypename"], r["note"], r["unloadingreasonname"]].compactMap { $0 as? String }.joined(separator: " ")
    }.joined(separator: "; ")
}
