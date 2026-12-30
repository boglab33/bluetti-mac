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
    @Published var menuBarStyle: MenuBarStyle { didSet { save("menuBarStyle", menuBarStyle.rawValue) } }
    @Published var showPower: Bool { didSet { save("showPower", showPower) } }
    @Published var showVoltage: Bool { didSet { save("showVoltage", showVoltage) } }
    @Published var downloadPhoto: Bool { didSet { save("downloadPhoto", downloadPhoto); loadPicture() } }
    @Published var customImage: String { didSet { save("customImage", customImage); loadPicture() } }
    @Published var chartRange: Double { didSet { save("chartRange", chartRange) } }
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
    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["interval": 3.0, "keepConnected": true, "menuBarStyle": MenuBarStyle.compact.rawValue, "showPower": false,
                              "downloadPhoto": false, "chartRange": 3600.0])
        deviceID = d.string(forKey: "deviceID") ?? ""
        deviceModel = d.string(forKey: "deviceModel") ?? ""
        deviceName = d.string(forKey: "deviceName") ?? ""
        deviceStation = d.string(forKey: "deviceStation") ?? ""
        secrets = d.dictionary(forKey: "secrets") as? [String: String] ?? [:]
        interval = d.double(forKey: "interval")
        keepConnected = d.bool(forKey: "keepConnected")
        menuBarStyle = d.string(forKey: "menuBarStyle").flatMap(MenuBarStyle.init(rawValue:)) ?? .compact
        showPower = d.bool(forKey: "showPower")
        showVoltage = d.bool(forKey: "showVoltage")
        downloadPhoto = d.bool(forKey: "downloadPhoto")
        customImage = d.string(forKey: "customImage") ?? ""
        chartRange = d.double(forKey: "chartRange")

        loadHistory()
        history.setDevice(deviceID)
        startMonitor()
        loadPicture()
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

    /// What the battery is doing, for the menu bar icon. Same 30 W dead band as
    /// the ETA: smaller differences are noise or passthrough.
    var batteryState: BatteryState {
        guard let r = reading else { return .idle }
        if case .toFull = r.eta { return .charging }
        let net = r.totalIn - r.totalOut
        if net > 30 && (r.soc ?? 0) < 100 { return .charging }
        if net < -30 { return .discharging }
        return r.totalIn > 0 ? .onGrid : .idle
    }

    var menuBarSoc: Int? { reading?.soc.map { Int($0.rounded()) } }

    /// SF Symbol for the classic menu bar icon.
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

    /// Text after the classic menu bar icon: the battery level, then total
    /// input and output. The drawn styles put their figures into the icon.
    var menuBarText: String {
        guard menuBarStyle == .classic else { return "" }
        guard let r = reading, let soc = r.soc else { return "—" }
        var text = "\(Int(soc))%"
        if showPower && (r.totalIn > 0 || r.totalOut > 0) {
            text += "  " + String(localized: "+\(Int(r.totalIn.rounded())) −\(Int(r.totalOut.rounded())) W")
        }
        // Only while the grid is there: "0 V" during an outage tells nothing the icon does not.
        if showVoltage, let v = r.gridVoltage, v >= 1 { text += "  \(formatVoltage(v))" }
        return text
    }

    /// Power figure in the compact icon: what comes in while charging, what goes out otherwise.
    var menuBarPower: String? {
        guard showPower, let r = reading else { return nil }
        let watts = batteryState == .charging ? r.totalIn : r.totalOut
        return watts > 0 ? formatPower(watts) : nil
    }

    /// What the Stack and Ring icons show, or nil before the first reading. No station
    /// reports a charge limit, so the limit notches stay off.
    var batteryIconState: BatteryIconState? {
        guard let soc = menuBarSoc, let r = reading else { return nil }
        let direction: BatteryIconState.Direction = switch batteryState {
        case .charging: .charging
        case .discharging: .discharging
        case .onGrid: .holding
        // No input and a load under the noise band: still losing charge, slowly.
        case .idle: r.totalOut > 0 ? .discharging : .holding
        }
        let watts = showPower ? (batteryState == .charging ? r.totalIn : r.totalOut) : 0
        return BatteryIconState(level: soc, limit: nil, direction: direction, watts: watts > 0 ? watts : nil)
    }

    /// Grid voltage in the compact icon, only while the grid is there.
    var menuBarVoltage: String? {
        guard showVoltage, let v = reading?.gridVoltage, v >= 1 else { return nil }
        return formatVoltage(v)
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
