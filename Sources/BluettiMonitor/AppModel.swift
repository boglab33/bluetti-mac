// App state: settings, the station monitor, the latest reading and the history.

import AppKit
import BluettiCore
import Combine
import Foundation
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // MARK: Settings (UserDefaults)

    @Published var deviceID: String { didSet { save("deviceID", deviceID); scheduleRestart() } }
    @Published var deviceModel: String { didSet { save("deviceModel", deviceModel); scheduleRestart() } }
    @Published var deviceName: String { didSet { save("deviceName", deviceName) } }
    /// Another brand's station, as JSON of `DetectedStation`; empty for Bluetti.
    @Published var deviceStation: String { didSet { save("deviceStation", deviceStation); scheduleRestart() } }
    /// Secrets other brands need, by `SecretKind` (EcoFlow user ID, DJI pair key, Jackery key).
    /// Kept in the app's settings, not the keychain: they only unlock a station within Bluetooth
    /// range, and a self-signed app would ask for keychain access after every update.
    @Published var secrets: [String: String] { didSet { save("secrets", secrets); scheduleRestart() } }
    @Published var interval: Double { didSet { save("interval", interval); scheduleRestart() } }
    @Published var keepConnected: Bool { didSet { save("keepConnected", keepConnected); scheduleRestart() } }
    @Published var showPower: Bool { didSet { save("showPower", showPower) } }
    @Published var showVoltage: Bool { didSet { save("showVoltage", showVoltage) } }
    @Published var downloadPhoto: Bool { didSet { save("downloadPhoto", downloadPhoto); loadPicture() } }
    @Published var customImage: String { didSet { save("customImage", customImage); loadPicture() } }
    @Published var chartRange: Double { didSet { save("chartRange", chartRange) } }
    /// Planned outage schedule: the region (see `outageRegions`) and the sub-queue to follow.
    @Published var outageEnabled: Bool { didSet { save("outageEnabled", outageEnabled); restartSchedule() } }
    @Published var outageRegionID: String {
        didSet {
            guard outageRegionID != oldValue else { return }
            save("outageRegion", outageRegionID)
            schedule = []
            scheduleUpdated = nil
            scheduleError = nil
            scheduleEmergency = nil
            loadSchedule()
            restartSchedule()
        }
    }
    @Published var outageQueue: String { didSet { save("outageQueue", outageQueue); updatePeriods() } }

    // MARK: State

    @Published private(set) var reading: Reading?
    @Published private(set) var connected = false
    @Published private(set) var error: String?
    @Published private(set) var starting = true
    @Published private(set) var history = History()
    @Published private(set) var picture: NSImage?
    @Published private(set) var busy = false
    /// Ticks every 5 s while the menu is open, so "updated N s ago" and
    /// staleness stay current. Nothing shows it while the menu is closed.
    @Published private(set) var now = Date()
    /// Downloaded days of the outage schedule (yesterday onwards).
    @Published private(set) var schedule: [DaySchedule] = []
    @Published private(set) var scheduleUpdated: Date?
    @Published private(set) var scheduleError: String?
    /// The operator's notice that emergency outages are in force (the schedule does not apply).
    @Published private(set) var scheduleEmergency: String?

    /// Set by the menu window. Not published: the menu reads it, it does not
    /// need to redraw for it.
    var menuVisible = false {
        didSet { if menuVisible && !oldValue { now = Date() } }
    }

    private var monitor: StationMonitor?
    private var restartTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var ticks = 0
    private var keepMonitor = false
    /// What `loadPicture` last loaded (custom file / photo setting / model),
    /// so readings do not reload or re-download it every few seconds.
    private var pictureKey: String?
    private var scheduleTask: Task<Void, Never>?
    /// Outages of the chosen sub-queue, from `schedule`.
    private var periods: [OffPeriod] = []

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["interval": 3.0, "keepConnected": true, "showPower": true,
                              "downloadPhoto": false, "chartRange": 3600.0, "outageEnabled": false,
                              "outageQueue": "1.1", "outageRegion": "poltava"])
        deviceID = d.string(forKey: "deviceID") ?? ""
        deviceModel = d.string(forKey: "deviceModel") ?? ""
        deviceName = d.string(forKey: "deviceName") ?? ""
        deviceStation = d.string(forKey: "deviceStation") ?? ""
        secrets = d.dictionary(forKey: "secrets") as? [String: String] ?? [:]
        interval = d.double(forKey: "interval")
        keepConnected = d.bool(forKey: "keepConnected")
        showPower = d.bool(forKey: "showPower")
        showVoltage = d.bool(forKey: "showVoltage")
        downloadPhoto = d.bool(forKey: "downloadPhoto")
        customImage = d.string(forKey: "customImage") ?? ""
        chartRange = d.double(forKey: "chartRange")
        outageEnabled = d.bool(forKey: "outageEnabled")
        outageQueue = d.string(forKey: "outageQueue") ?? "1.1"
        outageRegionID = d.string(forKey: "outageRegion") ?? "poltava"

        loadHistory()
        history.setDevice(deviceID)
        startMonitor()
        loadPicture()
        loadSchedule()
        restartSchedule()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
                guard let self else { return }
                if self.menuVisible { self.now = Date() }
                self.ticks += 1
                if self.ticks % 60 == 0 { self.saveHistory() } // every 5 minutes
            }
        }
    }

    private func save(_ key: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: Monitor

    private func startMonitor() {
        let monitor = StationMonitor(options: .init(
            deviceID: UUID(uuidString: deviceID),
            model: deviceModel.isEmpty ? nil : deviceModel,
            interval: interval,
            keepConnected: keepConnected,
            station: detected,
            secret: detected?.secret.flatMap { secrets[$0.rawValue] }))
        monitor.onReading = { [weak self, weak monitor] reading in
            guard let self, let monitor, monitor === self.monitor else { return }
            // Assign only what changed: every assignment to a @Published
            // property notifies the views, even with the same value.
            if self.starting { self.starting = false }
            if !self.connected { self.connected = true }
            if self.error != nil { self.error = nil }
            self.reading = reading
            if self.history.device != self.deviceID { self.history.setDevice(self.deviceID) }
            self.history.add(t: reading.updated.timeIntervalSince1970, input: reading.totalIn,
                             output: reading.totalOut, soc: reading.soc ?? 0)
            self.loadPicture() // no-op unless the model became known
        }
        monitor.onError = { [weak self, weak monitor] message in
            guard let self, let monitor, monitor === self.monitor else { return }
            if self.starting { self.starting = false }
            if self.connected { self.connected = false }
            if self.error != message { self.error = message }
        }
        // Remember the auto-detected station. The running monitor already
        // uses it, so this change does not restart it.
        monitor.onFound = { [weak self] station in
            guard let self else { return }
            self.keepMonitor = true
            self.remember(station)
            self.keepMonitor = false
            self.loadPicture()
        }
        self.monitor = monitor
        starting = true
        monitor.start()
    }

    /// Several settings usually change together (id + model), so debounce.
    private func scheduleRestart() {
        guard !keepMonitor else { return }
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.monitor?.stop()
            self.monitor = nil
            self.reading = nil
            self.connected = false
            self.error = nil
            self.startMonitor()
            self.loadPicture()
        }
    }

    func refresh() {
        monitor?.refresh()
    }

    func forgetStation() {
        deviceName = ""
        deviceModel = ""
        deviceStation = ""
        deviceID = ""
    }

    func use(_ station: FoundStation) {
        remember(station)
    }

    private func remember(_ station: FoundStation) {
        deviceName = station.name
        deviceModel = station.model
        deviceStation = station.detected.flatMap { try? JSONEncoder().encode($0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        deviceID = station.id.uuidString
    }

    /// The chosen station when it is not a Bluetti.
    var detected: DetectedStation? {
        deviceStation.isEmpty ? nil : try? JSONDecoder().decode(DetectedStation.self, from: Data(deviceStation.utf8))
    }

    var brand: Brand { detected?.brand ?? .bluetti }

    func secret(_ kind: SecretKind) -> String { secrets[kind.rawValue] ?? "" }

    func setSecret(_ kind: SecretKind, _ value: String) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secrets[kind.rawValue, default: ""] != v else { return }
        secrets[kind.rawValue] = v.isEmpty ? nil : v
    }

    func setOutput(_ output: Output, on: Bool) {
        guard let monitor, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let name = output == .ac ? String(localized: "AC") : String(localized: "DC / USB")
            do {
                let ok = try await monitor.setOutput(output, on: on)
                if !ok {
                    showAlert(on ? String(localized: "The power station did not confirm switching \(name) on.")
                                 : String(localized: "The power station did not confirm switching \(name) off."))
                }
            } catch {
                showAlert(String(localized: "Could not switch the \(name) output: \(error.localizedDescription)"))
            }
        }
    }

    private func showAlert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Bluetti Monitor"
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: Derived state

    var model: String { reading?.model ?? (deviceModel.isEmpty ? "" : deviceModel) }

    var isStale: Bool {
        guard let reading, connected else { return true }
        return now.timeIntervalSince(reading.updated) > max(30, interval * 5)
    }

    var status: String {
        if starting && reading == nil { return String(localized: "Connecting…") }
        let age = reading.map { formatAge(now.timeIntervalSince($0.updated)) }
        if !connected {
            let base = error ?? String(localized: "Not connected")
            return age.map { String(localized: "\(base) · last data \($0)") } ?? base
        }
        return String(localized: "Updated \(age ?? "—")")
    }

    private func formatAge(_ s: TimeInterval) -> String {
        if s < 60 { return String(localized: "\(max(0, Int(s.rounded()))) s ago") }
        if s < 3600 { return String(localized: "\(Int((s / 60).rounded())) min ago") }
        return String(localized: "\(Int((s / 3600).rounded())) h ago")
    }

    /// SF Symbol for the menu bar.
    var batterySymbol: String {
        guard let soc = reading?.soc else { return "battery.0percent" }
        if case .toFull = reading?.eta { return "battery.100percent.bolt" }
        switch soc {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    var menuBarText: String {
        guard let r = reading, let soc = r.soc else { return "—" }
        var text = "\(Int(soc))%"
        if showPower && (r.totalIn > 0 || r.totalOut > 0) {
            text += "  " + String(localized: "+\(Int(r.totalIn.rounded())) −\(Int(r.totalOut.rounded())) W")
        }
        // Only while the grid is there: "0 V" during an outage tells nothing the icon does not.
        if showVoltage, let v = r.gridVoltage, v >= 1 { text += "  \(formatVoltage(v))" }
        return text
    }

    // MARK: Outage schedule

    private func restartSchedule() {
        scheduleTask?.cancel()
        scheduleTask = nil
        guard outageEnabled else { return }
        scheduleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let ok = await self?.fetchSchedule() else { return }
                // Tomorrow's schedule usually appears in the evening, and changes
                // are announced at short notice: check every 15 minutes.
                try? await Task.sleep(for: .seconds(ok ? 15 * 60 : 3 * 60), tolerance: .seconds(30))
            }
        }
    }

    var region: OutageRegion {
        outageRegion(outageRegionID) ?? outageRegion("poltava")!
    }

    /// The sub-queues the operator publishes, or the usual 1.1–6.2 before anything is loaded.
    var queues: [String] {
        let names = Set(schedule.flatMap(\.queues.keys))
        return names.isEmpty ? outageQueues : sortQueues(names)
    }

    /// Today and (once published) tomorrow, Kyiv time. Keeps what it has when
    /// offline (an outage may take the internet down too).
    private func fetchSchedule() async -> Bool {
        let region = self.region
        let fetched: ScheduleFetch
        do {
            fetched = try await OutageFetcher.fetch(region)
        } catch {
            guard region.id == outageRegionID else { return true }
            if scheduleError != error.localizedDescription { scheduleError = error.localizedDescription }
            return false
        }
        // The region was changed while this was loading.
        guard region.id == outageRegionID else { return true }
        let cal = kyivCalendar
        let today = cal.startOfDay(for: Date())
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        let fresh = Set(fetched.days.map(\.day))
        var days = schedule.filter { $0.day >= yesterday && !fresh.contains($0.day) }
        days += fetched.days.filter { $0.day >= yesterday }
        days.sort { $0.day < $1.day }
        if scheduleEmergency != fetched.emergency { scheduleEmergency = fetched.emergency }
        if days != schedule {
            schedule = days
            saveSchedule()
        }
        scheduleUpdated = Date()
        if scheduleError != nil { scheduleError = nil }
        updatePeriods()
        return true
    }

    private func updatePeriods() {
        periods = offPeriods(schedule, queue: outageQueue)
        objectWillChange.send()
    }

    private var scheduleURL: URL {
        historyURL.deletingLastPathComponent().appendingPathComponent("schedule-\(outageRegionID).json")
    }

    private func loadSchedule() {
        guard let data = try? Data(contentsOf: scheduleURL),
              let days = try? JSONDecoder().decode([DaySchedule].self, from: data) else { updatePeriods(); return }
        schedule = days
        updatePeriods()
    }

    private func saveSchedule() {
        let url = scheduleURL
        guard let data = try? JSONEncoder().encode(schedule) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Whether the battery lasts through the current or next outage of the chosen sub-queue.
    var outageForecast: OutageForecast? {
        guard outageEnabled, !schedule.isEmpty, !isStale, let r = reading, let soc = r.soc,
              let cap = batteryCapacity(r.model) else { return nil }
        let date = Date()
        // Without a voltage reading, no AC input at all is taken as the grid being
        // off only while the schedule says it is.
        let gridOff: Bool
        if let v = r.gridVoltage {
            gridOff = v < 1
        } else {
            gridOff = (r.acIn ?? 0) < 1 && periods.contains { $0.start <= date && date < $0.latestEnd }
        }
        // The load changes a lot (a kettle, a fridge starting). During an outage
        // the last 10 minutes show what is running now; hours ahead of one, the
        // last hour says more than a recent spike.
        return BluettiCore.outageForecast(periods: periods, now: date, gridOff: gridOff, soc: soc, capacityWh: cap,
                                          outputW: averageOutput(r, minutes: gridOff ? 10 : 60), inputW: r.totalIn)
    }

    /// Colours the menu bar icon: during an outage, and in the last hour before
    /// one, when there is still time to charge or cut the load. Earlier, the
    /// forecast is only in the menu, so a charging battery does not look like a problem.
    var iconVerdict: OutageVerdict? {
        guard let f = outageForecast else { return nil }
        if f.phase == .next, let p = f.period, p.start.timeIntervalSinceNow > 60 * 60 { return nil }
        return f.verdict
    }

    private func averageOutput(_ r: Reading, minutes: Double) -> Double {
        let since = Date().timeIntervalSince1970 - minutes * 60
        var sum = 0.0, n = 0
        for p in history.raw.reversed() {
            if p.t < since { break }
            sum += p.output
            n += 1
        }
        return n > 0 ? sum / Double(n) : r.totalOut
    }

    /// The schedule card in the menu: the ring, what the schedule says and what it means for the battery.
    var outageInfo: OutageInfo? {
        guard outageEnabled else { return nil }
        let date = Date()
        let cal = kyivCalendar
        let today = cal.startOfDay(for: date)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today
        func slots(_ day: Date) -> [Slot]? {
            guard let d = schedule.first(where: { $0.day == day }) else { return nil }
            return d.queues.isEmpty ? Array(repeating: .on, count: 48) : d.queues[outageQueue]
        }
        var info = OutageInfo(title: String(localized: "Queue \(outageQueue)"), text: "", detail: nil, verdict: nil,
                              today: slots(today), tomorrow: slots(tomorrow), dayStart: today, now: date,
                              emergency: scheduleEmergency)
        guard !schedule.isEmpty else {
            info.text = scheduleError == nil ? String(localized: "Loading the schedule…") : String(localized: "No schedule")
            info.detail = scheduleError
            return info
        }
        guard let f = outageForecast else {
            let next = nextOffPeriod(periods, now: date)
            info.text = next.map { String(localized: "Next outage \(span($0))") } ?? String(localized: "No outages scheduled")
            if reading == nil || isStale { info.detail = String(localized: "No data from the station") }
            return info
        }
        switch f.phase {
        case .now: info.text = String(localized: "Grid off until \(f.period.map { range($0.end, $0.latestEnd) } ?? "?")")
        case .next: info.text = String(localized: "Next outage \(f.period.map(span) ?? "?")")
        case .unscheduled: info.text = String(localized: "Grid off, not on the schedule")
        }
        let battery: String
        if let m = f.runtime {
            // While the grid is off, a clock time compares directly with "until 14:00".
            battery = f.phase == .next
                ? String(localized: "From \(Int(f.startSoc.rounded())) % at \(f.period.map { clock($0.start) } ?? "?"): ~\(formatMinutes(m)) at \(formatPower(f.loadW))")
                : String(localized: "Battery until ~\(clock(date.addingTimeInterval(Double(m) * 60)))")
        } else {
            battery = String(localized: "Battery is not running down")
        }
        let verdict: String
        switch f.verdict {
        case .enough: verdict = f.phase == .unscheduled ? "" : " · " + String(localized: "enough")
        case .tight: verdict = " · " + (f.phase == .unscheduled ? String(localized: "unknown when the grid is back") : String(localized: "cutting it close"))
        case .short: verdict = " · " + String(localized: "not enough")
        }
        info.detail = battery + verdict
        info.verdict = f.verdict
        return info
    }

    /// "16:30–20:00", with "tomorrow" when it is not today.
    private func span(_ p: OffPeriod) -> String {
        let r = range(p.start, p.latestEnd)
        return kyivCalendar.isDate(p.start, inSameDayAs: Date()) ? r : String(localized: "tomorrow \(r)")
    }

    private func range(_ a: Date, _ b: Date) -> String {
        a == b ? clock(a) : "\(clock(a))–\(clock(b))"
    }

    private func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = kyivTimeZone
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    var scheduleStatus: String {
        if let scheduleError, scheduleUpdated == nil { return String(localized: "Could not load: \(scheduleError)") }
        guard let updated = scheduleUpdated else {
            return schedule.isEmpty ? String(localized: "Not loaded yet") : String(localized: "Saved earlier")
        }
        let cal = kyivCalendar
        let today = cal.startOfDay(for: Date())
        let hasTomorrow = schedule.contains { $0.day > today }
        var text = hasTomorrow ? String(localized: "Updated \(clock(updated)) · today and tomorrow")
                               : String(localized: "Updated \(clock(updated)) · tomorrow is not published yet")
        if let scheduleError { text += " · " + String(localized: "last try failed: \(scheduleError)") }
        return text
    }

    // MARK: Picture

    /// The user's own file, the official product photo (downloaded once,
    /// cached), or nil for the built-in symbol.
    func loadPicture() {
        let model = self.model
        // Called on every reading: do nothing unless something it depends on changed.
        let key = "\(customImage)|\(downloadPhoto)|\(model)"
        guard key != pictureKey else { return }
        pictureKey = key
        if !customImage.isEmpty, let image = NSImage(contentsOfFile: customImage) {
            picture = image
            return
        }
        if picture != nil { picture = nil }
        guard downloadPhoto, brand == .bluetti, !model.isEmpty, Photos.available(for: model) else { return }
        Task { @MainActor in
            let image = await Photos.photo(for: model)
            if self.model == model && self.downloadPhoto && self.customImage.isEmpty { picture = image }
        }
    }

    // MARK: History file

    private var historyURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BluettiMonitor/history.json")
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              var loaded = try? JSONDecoder().decode(History.self, from: data) else { return }
        loaded.trim(now: Date().timeIntervalSince1970)
        history = loaded
    }

    func saveHistory() {
        let url = historyURL
        guard let data = try? JSONEncoder().encode(history) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func saveHistoryNow() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: historyURL, options: .atomic)
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                showAlert(String(localized: "Could not change “Launch at login”: \(error.localizedDescription)"))
            }
            objectWillChange.send()
        }
    }
}
