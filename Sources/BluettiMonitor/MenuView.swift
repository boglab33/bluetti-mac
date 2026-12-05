// The menu bar window: the station tab (power flow, history, outputs) and the
// outage schedule tab, with the connection status and actions at the bottom.
//
// MenuBarExtra keeps the menu window alive while it is closed, and every
// model change would rebuild and lay out the whole menu (chart included) for
// nobody. So MenuView only takes a snapshot of what the menu shows while the
// menu is open; MenuContent is Equatable and is rebuilt only when that
// snapshot changes. With the menu closed the snapshot stays frozen and the
// menu does no work at all.

import AppKit
import BluettiCore
import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        MenuBarLabelContent(symbol: model.batterySymbol, text: model.menuBarText,
                            verdict: model.iconVerdict).equatable()
    }
}

/// Redrawn only when the symbol, the text or the colour actually changes.
private struct MenuBarLabelContent: View, Equatable {
    let symbol: String
    let text: String
    /// Colours the battery while an outage is on or ahead; nil: the usual monochrome icon.
    let verdict: OutageVerdict?

    var body: some View {
        HStack(spacing: 4) {
            if let verdict, let image = coloredSymbol(symbol, verdict.nsColor) {
                Image(nsImage: image)
            } else {
                Image(systemName: symbol)
            }
            Text(text).monospacedDigit()
        }
    }

    /// The menu bar draws SwiftUI images as templates (one colour); a
    /// non-template NSImage keeps its colour.
    private func coloredSymbol(_ name: String, _ color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        image.isTemplate = false
        return image
    }
}

/// Everything the menu shows.
struct MenuState: Equatable {
    var title: String
    var status: String
    var reading: Reading?
    var stale: Bool
    var connected: Bool
    var busy: Bool
    var animate: Bool
    var chart: ChartData
    var outage: OutageInfo?
}

struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @State private var visible = false
    /// The last snapshot; not observed, so writing it from `body` is fine.
    @State private var cache = Cache()

    private final class Cache {
        var state: MenuState?
    }

    var body: some View {
        MenuContent(state: currentState(), model: model)
            .equatable()
            .fixedSize(horizontal: false, vertical: true)
            .fitsWindow()
            .windowVisible($visible)
            .onChange(of: visible, initial: true) { _, visible in
                model.menuVisible = visible
            }
    }

    private func currentState() -> MenuState {
        if visible || cache.state == nil {
            let state = makeState()
            cache.state = state
            return state
        }
        // Closed: keep showing the last snapshot, only stop the animation.
        var state = cache.state!
        state.animate = false
        return state
    }

    private func makeState() -> MenuState {
        let now = model.now.timeIntervalSince1970
        let end = max(now, model.reading?.updated.timeIntervalSince1970 ?? 0)
        return MenuState(
            title: model.model.isEmpty ? model.brand.displayName : "\(model.brand.displayName) \(model.model)",
            status: model.status,
            reading: model.reading,
            stale: model.isStale,
            connected: model.connected,
            busy: model.busy,
            animate: visible,
            chart: ChartData(points: model.history.points(range: model.chartRange, now: end),
                             end: end, range: model.chartRange),
            outage: model.outageInfo)
    }
}

private struct MenuContent: View, Equatable {
    let state: MenuState
    /// For actions only. A plain reference: changes in the model do not redraw
    /// this view, only a new `state` does.
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    static func == (a: MenuContent, b: MenuContent) -> Bool { a.state == b.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topBar
            Divider()
            // Both tabs are laid out and the hidden one is transparent, so the
            // menu keeps one height: the menu bar window grows with its content
            // but does not shrink back.
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) { stationTab }
                    .opacity(tab == .station ? 1 : 0)
                    .allowsHitTesting(tab == .station)
                    .accessibilityHidden(tab != .station)
                if let outage = state.outage {
                    ScheduleCard(info: outage)
                        .opacity(tab == .outages ? 1 : 0)
                        .allowsHitTesting(tab == .outages)
                        .accessibilityHidden(tab != .outages)
                }
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
        .onChange(of: state.outage == nil) { _, off in if off { tab = .station } }
    }

    private enum MenuTab { case station, outages }
    @State private var tab = MenuTab.station

    @ViewBuilder private var stationTab: some View {
        PowerFlowView(reading: state.reading, stale: state.stale, animate: state.animate && tab == .station)
        HistoryChartView(data: state.chart,
                         range: Binding(get: { state.chart.range }, set: { model.chartRange = $0 }))
        if let mode = state.reading?.acMode {
            row("AC mode", acModeNames[mode] ?? mode)
        }
        Divider()
        outputs
    }

    /// The station's name, and the Station / Outages switch when the schedule is on.
    private var topBar: some View {
        HStack {
            Text(state.title).font(.headline)
            Spacer()
            if state.outage != nil {
                Picker("View", selection: $tab) {
                    Text("Station").tag(MenuTab.station)
                    Text("Outages").tag(MenuTab.outages)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .frame(minHeight: 24)
    }

    /// Connection state and age of the data on the left, actions on the right.
    private var footer: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(!state.connected ? Color.secondary.opacity(0.5) : state.stale ? Color.flowOrange : Color.flowGreen)
                .frame(width: 7, height: 7)
            Text(state.status)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            iconButton("arrow.clockwise", help: "Refresh now") { model.refresh() }
            iconButton("gearshape", help: "Settings…") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            iconButton("power", help: "Quit Bluetti Monitor") { NSApp.terminate(nil) }
        }
    }

    private func iconButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.callout)
    }

    private var outputs: some View {
        VStack(spacing: 8) {
            ForEach([Output.ac, .dc], id: \.self) { output in
                if state.reading?.canSwitch.contains(output) ?? true {
                    // Label on the left, switch on the right edge, like the rows above.
                    HStack {
                        Text(output == .ac ? "AC output" : "DC / USB output")
                        Spacer()
                        Toggle(output == .ac ? "AC output" : "DC / USB output", isOn: binding(output))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(state.reading == nil || !state.connected || state.busy)
                    }
                }
            }
        }
    }

    private func binding(_ output: Output) -> Binding<Bool> {
        Binding(
            get: { state.reading?.isOn(output) ?? false },
            set: { on in
                // Turning an output off cuts power to whatever is plugged in
                // (maybe this Mac, or the Wi-Fi router), so ask first.
                if !on && !confirmOff(output) { return }
                model.setOutput(output, on: on)
            })
    }

    private func confirmOff(_ output: Output) -> Bool {
        let now = formatPower(output == .ac ? state.reading?.acOut : state.reading?.dcOut)
        let alert = NSAlert()
        if output == .ac {
            alert.messageText = String(localized: "Turn off AC output?")
            alert.informativeText = String(localized: "Everything plugged into the AC sockets loses power (now \(now)).")
        } else {
            alert.messageText = String(localized: "Turn off DC / USB output?")
            alert.informativeText = String(localized: "Everything plugged into the 12 V and USB ports loses power (now \(now)).")
        }
        alert.addButton(withTitle: String(localized: "Turn Off"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
