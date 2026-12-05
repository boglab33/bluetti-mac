// Downloads outage schedules and looks up a queue by address. The formats
// are parsed in BluettiCore (OutageSources.swift); this is the network side.

import BluettiCore
import Foundation

// MARK: - HTTP

private enum HTTP {
    static func get(_ url: URL, json: Bool = false) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 25)
        if json { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        return try await send(request)
    }

    static func post(_ url: URL, form: [String: String]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
        request.httpBody = Data(body.joined(separator: "&").utf8)
        return try await send(request)
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { throw LookupError.notFound }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func url(_ base: String, _ query: [String: String?]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
        return c.url!
    }

    static func json(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }
}

enum LookupError: LocalizedError {
    case notFound
    var errorDescription: String? { String(localized: "Not found") }
}

// MARK: - Schedules

enum OutageFetcher {
    static func fetch(_ region: OutageRegion) async throws -> ScheduleFetch {
        switch region.schedule {
        case .poltava:
            return try await poltava()
        case .mykolaiv:
            let base = "https://off.energy.mk.ua/api"
            async let active = HTTP.get(URL(string: "\(base)/v2/schedule/active")!)
            async let queues = HTTP.get(URL(string: "\(base)/outage-queue/by-type/3")!)
            async let series = HTTP.get(URL(string: "\(base)/schedule/time-series")!)
            guard let f = parseMykolaivSchedule(active: try await active, queues: try await queues,
                                                series: try await series) else { throw URLError(.cannotParseResponse) }
            return f
        case .yasno(let r, let d):
            let url = URL(string: "https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/\(r)/dsos/\(d)/planned-outages")!
            guard let f = parseYasnoSchedule(try await HTTP.get(url)) else { throw URLError(.cannotParseResponse) }
            return f
        case .dtekMirror(let url):
            guard let f = parseDTEKSchedule(try await HTTP.get(url)) else { throw URLError(.cannotParseResponse) }
            return f
        }
    }

    private static func poltava() async throws -> ScheduleFetch {
        let cal = kyivCalendar
        let today = cal.startOfDay(for: Date())
        var days: [DaySchedule] = []
        for day in [today, cal.date(byAdding: .day, value: 1, to: today)!] {
            let data = try await HTTP.post(URL(string: "https://www.poe.pl.ua/customs/newgpv-info.php")!,
                                           form: ["seldate": #"{"date_in":"\#(poltavaDateString(day))"}"#])
            if let queues = parsePoltavaSchedule(String(decoding: data, as: UTF8.self)) {
                days.append(DaySchedule(day: day, queues: queues))
            }
        }
        let notice = try? await HTTP.get(URL(string: "https://www.poe.pl.ua/customs/dynamic-unloading-info.php")!)
        return ScheduleFetch(days: days, emergency: notice.flatMap { parsePoltavaEmergency($0, day: today) })
    }
}

// MARK: - Address lookup

struct LookupItem: Identifiable, Hashable {
    let id: String
    let name: String
}

/// City → street → house (some operators add a district first) → queue.
@MainActor
protocol AddressLookup: AnyObject {
    /// Step names, shown translated in the address sheet (tools/check_strings.py reads these):
    /// loc("City") loc("Street") loc("House") loc("District") loc("Town") loc("Branch")
    var steps: [String] { get }
    /// Whether a step lists everything at once (filtered locally) rather than searching as you type.
    func listsAll(step: Int) -> Bool
    func options(step: Int, chosen: [LookupItem], query: String) async throws -> [LookupItem]
    /// The queue ("4.2"), or a message why there is none.
    func queue(_ chosen: [LookupItem]) async throws -> Result<String, LookupMessage>
}

struct LookupMessage: Error {
    let text: String
    init(_ text: String.LocalizationValue) { self.text = String(localized: text) }
    init(text: String) { self.text = text }
}

@MainActor
func makeLookup(_ source: AddressSource) -> AddressLookup {
    switch source {
    case .yasno(let r, let d, let cities): return YasnoLookup(region: r, dso: d, hasCities: cities)
    case .poweron(let base, let byAccounts): return PoweronLookup(base: base, byAccounts: byAccounts)
    case .mykolaiv: return MykolaivLookup()
    case .poltava: return PoltavaLookup()
    }
}

private func filter(_ items: [LookupItem], _ query: String) -> [LookupItem] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return items }
    return ranked(items.filter { $0.name.lowercased().contains(q) }, q)
}

/// Exact and whole-word matches first: "Львів" before "Сороки-Львівські",
/// "м. Дніпро" before "Верхньодніпровськ", house "10" before "110".
private func ranked(_ items: [LookupItem], _ query: String) -> [LookupItem] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return items }
    func rank(_ name: String) -> Int {
        let n = name.lowercased()
        // The name without "м.", "вул." and the like, and without "(… громада)".
        let words = n.split(whereSeparator: { " ,()".contains($0) }).map(String.init)
        if n == q || words.contains(q) { return 0 }
        if n.hasPrefix(q) || words.contains(where: { $0.hasPrefix(q) }) { return 1 }
        return 2
    }
    return items.enumerated().sorted { a, b in
        let ra = rank(a.element.name), rb = rank(b.element.name)
        return ra != rb ? ra < rb : a.offset < b.offset
    }.map(\.element)
}

private func string(_ v: Any?) -> String? {
    if let s = v as? String { return s }
    if let n = v as? Int { return String(n) }
    return nil
}

/// Plain arrays, or API Platform's `hydra:member`.
private func rows(_ data: Data) -> [[String: Any]] {
    let j = HTTP.json(data)
    return j as? [[String: Any]] ?? (j as? [String: Any])?["hydra:member"] as? [[String: Any]] ?? []
}

private func items(_ data: Data, id: String, name: String) -> [LookupItem] {
    rows(data).compactMap { r in
        guard let i = string(r[id]), let n = string(r[name]) else { return nil }
        return LookupItem(id: i, name: n)
    }
}

/// YASNO (Kyiv, Dnipro): search as you type at every step.
@MainActor
private final class YasnoLookup: AddressLookup {
    let region: Int, dso: Int, hasCities: Bool
    init(region: Int, dso: Int, hasCities: Bool) { self.region = region; self.dso = dso; self.hasCities = hasCities }

    var steps: [String] { hasCities ? ["City", "Street", "House"] : ["Street", "House"] }
    func listsAll(step: Int) -> Bool { false }

    private let base = "https://app.yasno.ua/api/blackout-service/public/shutdowns/addresses/v2"

    private func params(_ chosen: [LookupItem]) -> [String: String?] {
        var p: [String: String?] = ["regionId": String(region), "dsoId": String(dso)]
        let offset = hasCities ? 1 : 0
        if hasCities, let city = chosen.first { p["cityId"] = city.id }
        if chosen.count > offset { p["streetId"] = chosen[offset].id }
        if chosen.count > offset + 1 { p["houseId"] = chosen[offset + 1].id }
        return p
    }

    func options(step: Int, chosen: [LookupItem], query: String) async throws -> [LookupItem] {
        guard !query.isEmpty else { return [] }
        let kind = steps[step] == "City" ? "cities" : steps[step] == "Street" ? "streets" : "houses"
        var p = params(chosen)
        p["query"] = query
        return ranked(items(try await HTTP.get(HTTP.url("\(base)/\(kind)", p)), id: "id", name: "value"), query)
    }

    func queue(_ chosen: [LookupItem]) async throws -> Result<String, LookupMessage> {
        do {
            let data = try await HTTP.get(HTTP.url("\(base)/group", params(chosen)))
            guard let j = HTTP.json(data) as? [String: Any], let g = string(j["group"]) else {
                return .failure(LookupMessage("No queue for this address"))
            }
            return .success("\(g).\(string(j["subgroup"]) ?? "1")")
        } catch LookupError.notFound {
            return .failure(LookupMessage("This address is not in the operator's list"))
        }
    }
}

/// Lviv, Ternopil, Zakarpattia: one API platform. Lviv answers per building
/// (one row per consumer), the others per street (buildings listed in a row).
@MainActor
private final class PoweronLookup: AddressLookup {
    let base: URL, byAccounts: Bool
    private var streetRows: [[String: Any]] = []
    init(base: URL, byAccounts: Bool) { self.base = base; self.byAccounts = byAccounts }

    var steps: [String] { ["City", "Street", "House"] }
    func listsAll(step: Int) -> Bool { step == 2 && !byAccounts }

    private func api(_ path: String, _ q: [String: String?]) -> URL {
        HTTP.url(base.appendingPathComponent("api/\(path)").absoluteString, q)
    }

    func options(step: Int, chosen: [LookupItem], query: String) async throws -> [LookupItem] {
        switch step {
        case 0:
            guard query.count >= 2 else { return [] }
            let data = try await HTTP.get(api("pw_cities", ["pagination": "false", "name": query]), json: true)
            let found: [LookupItem] = rows(data).compactMap { r in
                guard let id = string(r["id"]), let name = string(r["name"]) else { return nil }
                let otg = (r["otg"] as? [String: Any]).flatMap { string($0["name"]) }
                return LookupItem(id: id, name: otg.map { "\(name) (\($0) громада)" } ?? name)
            }
            return ranked(found, query)
        case 1:
            guard query.count >= 2 else { return [] }
            return ranked(items(try await HTTP.get(api("pw_streets", ["pagination": "false", "city.id": chosen[0].id, "name": query]),
                                                   json: true), id: "id", name: "name"), query)
        default:
            if byAccounts {
                // Any house number: checked when asking for the queue.
                let q = query.trimmingCharacters(in: .whitespaces)
                return q.isEmpty ? [] : [LookupItem(id: q, name: q)]
            }
            if streetRows.isEmpty || string(streetRows.first.flatMap { ($0["street"] as? [String: Any])?["id"] }) != chosen[1].id {
                streetRows = rows(try await HTTP.get(api("pw_address_queues", ["city.id": chosen[0].id, "street.id": chosen[1].id]),
                                                     json: true))
            }
            let houses = streetRows.flatMap { r in
                (string(r["buildingNames"]) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }.filter { !$0.isEmpty }
            return filter(Array(Set(houses)).map { LookupItem(id: $0, name: $0) }, query)
        }
    }

    func queue(_ chosen: [LookupItem]) async throws -> Result<String, LookupMessage> {
        let house = chosen[2].id
        var queues: [String] = []
        if byAccounts {
            let data = try await HTTP.get(api("pw_accounts", ["pagination": "false", "city.id": chosen[0].id,
                                                              "street.id": chosen[1].id, "buildingName": house]), json: true)
            let found = rows(data)
            if found.isEmpty { return .failure(LookupMessage("No house \(house) on this street in the operator's list")) }
            queues = found.compactMap { string($0["chergGpv"]) }
        } else {
            queues = streetRows.filter { r in
                (string(r["buildingNames"]) ?? "").split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == house }
            }.compactMap { string($0["chergGpv"]) }
        }
        let valid = queues.filter { $0.range(of: #"^\d+\.\d+$"#, options: .regularExpression) != nil }
        guard !valid.isEmpty else { return .failure(LookupMessage("No queue for this building")) }
        // A building with several consumers: the most common queue.
        let counts = Dictionary(valid.map { ($0, 1) }, uniquingKeysWith: +)
        let best = counts.max { $0.value < $1.value }!.key
        if counts.count > 1 {
            return .failure(LookupMessage("Different queues in this building (\(sortQueues(counts.keys).joined(separator: ", "))); most use \(best). Check yours by personal account."))
        }
        return .success(best)
    }
}

/// Mykolaivoblenergo: district → town → street → house, each a full list.
@MainActor
private final class MykolaivLookup: AddressLookup {
    private let base = "https://off.energy.mk.ua/api/addr"
    private var cache: [String: [LookupItem]] = [:]

    var steps: [String] { ["District", "Town", "Street", "House"] }
    func listsAll(step: Int) -> Bool { true }

    func options(step: Int, chosen: [LookupItem], query: String) async throws -> [LookupItem] {
        let (path, id, name): (String, String, String)
        switch step {
        case 0: (path, id, name) = ("filii", "idfilial", "fullname")
        case 1: (path, id, name) = ("filii/\(chosen[0].id)/ns", "idnaspunkt", "naznaspunkt")
        case 2: (path, id, name) = ("ns/\(chosen[1].id)/street", "idstreet", "nazstreet")
        default: (path, id, name) = ("street/\(chosen[2].id)/dom", "iddom", "nazdom")
        }
        if cache[path] == nil {
            cache[path] = items(try await HTTP.get(URL(string: "\(base)/\(path)")!), id: id, name: name)
        }
        return filter(cache[path]!, query)
    }

    func queue(_ chosen: [LookupItem]) async throws -> Result<String, LookupMessage> {
        let data = try await HTTP.get(URL(string: "\(base)/dom/\(chosen[3].id)/outage-queue")!)
        for r in rows(data) {
            let type = (r["outageType"] as? [String: Any]).flatMap { string($0["name"]) }
            if type == "ГПВ", let q = (r["outage"] as? [String: Any]).flatMap({ string($0["name"]) }) {
                return .success(q)
            }
        }
        return .failure(LookupMessage("This house is not in the hourly schedule"))
    }
}

/// Poltavaoblenergo: branch → town → street → house, each a full list.
@MainActor
private final class PoltavaLookup: AddressLookup {
    private let base = "https://www.poe.pl.ua/customs"
    private var cache: [String: [LookupItem]] = [:]
    private static let branches = [
        ("102", "Великокохнівська дільниця"), ("103", "Гадяцька дільниця"), ("104", "Глобинська дільниця"),
        ("112", "Горішньоплавнівська дільниця"), ("105", "Гребінківська дільниця"), ("106", "Диканська дільниця"),
        ("108", "Зінківська дільниця"), ("109", "Карлівська дільниця"), ("110", "Кобеляцька дільниця"),
        ("111", "Козельщинська дільниця"), ("113", "Котелевська дільниця"), ("114", "Красногорівська дільниця"),
        ("115", "Кременчуцька об'єднана філія"), ("116", "Лохвицька дільниця"), ("117", "Лубенська об'єднана філія"),
        ("118", "Машівська дільниця"), ("119", "Миргородська об'єднана філія"), ("120", "Новосанжарська дільниця"),
        ("121", "Оржицька дільниця"), ("122", "Пирятинська дільниця"),
        ("131", "Полтавська дільниця районних електромереж"), ("123", "Полтавська об'єднана філія"),
        ("124", "Решетилівська дільниця"), ("125", "Семенівська дільниця"), ("126", "Хорольська дільниця"),
        ("127", "Чорнухинська дільниця"), ("128", "Чутівська дільниця"), ("129", "Шишацька дільниця"),
    ]

    var steps: [String] { ["Branch", "Town", "Street", "House"] }
    func listsAll(step: Int) -> Bool { true }

    func options(step: Int, chosen: [LookupItem], query: String) async throws -> [LookupItem] {
        let key = "\(step)|" + chosen.prefix(step).map(\.id).joined(separator: "|")
        if cache[key] == nil { cache[key] = try await load(step: step, chosen: chosen) }
        return filter(cache[key]!, query)
    }

    private func load(step: Int, chosen: [LookupItem]) async throws -> [LookupItem] {
        if step == 0 {
            // The branches are only in the form on the site's home page, which
            // URLSession cannot read (its headers): a copy from December 2026.
            return Self.branches.map { LookupItem(id: $0.0, name: $0.1) }
        }
        let type = ["", "city", "street", "building"][step]
        let request: [String: String] = ["operation_type": type, "filial_id": chosen[0].id,
                                         "city_id": step >= 2 ? chosen[1].id : "", "street_id": step >= 3 ? chosen[2].id : ""]
        let body = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data = try await HTTP.post(URL(string: "\(base)/search-disconnection-cabinet.php")!, form: ["disconn": body])
        // Houses come with running numbers as ids; the name is what the result needs.
        return items(data, id: step == 3 ? "instance_name" : "instance_id", name: "instance_name")
    }

    func queue(_ chosen: [LookupItem]) async throws -> Result<String, LookupMessage> {
        let request = ["cityid": chosen[1].id, "streerid": chosen[2].id, "house": chosen[3].name]
        let body = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data = try await HTTP.post(URL(string: "\(base)/disconnectinforesult-cabinet.php")!, form: ["disconn": body])
        guard let r = rows(data).first else { return .failure(LookupMessage("Nothing found for this address")) }
        if let a = string(r["gp_qnum_1"]), let b = string(r["gp_qnum_2"]), !a.isEmpty, !b.isEmpty {
            return .success("\(a).\(b)")
        }
        let text = (string(r["fn_accident_message"]) ?? "")
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("декілька підключень") {
            return .failure(LookupMessage("This address has several connections with different queues. Check yours by personal account on poe.pl.ua."))
        }
        return .failure(text.isEmpty ? LookupMessage("No queue for this address") : LookupMessage(text: text))
    }
}
