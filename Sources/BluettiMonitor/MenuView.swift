// The menu bar window: power flow, history and outputs, with the connection
// status and actions at the bottom.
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
        switch model.menuBarStyle {
        case .stack, .ring:
            if let style = model.menuBarStyle.iconStyle, let state = model.batteryIconState {
                // These styles have no room for the voltage, so it stays text when enabled.
                MenuBarLabelContent(icon: .rendered(state, style), text: model.menuBarVoltage ?? "").equatable()
            } else {
                // No reading yet: an empty battery rather than a made-up level.
                MenuBarLabelContent(icon: .drawn(soc: nil, state: .idle, power: nil, voltage: nil), text: "")
                    .equatable()
            }
        case .compact:
            MenuBarLabelContent(icon: .drawn(soc: model.menuBarSoc, state: model.batteryState,
                                             power: model.menuBarPower, voltage: model.menuBarVoltage),
                                text: "").equatable()
        case .classic:
            MenuBarLabelContent(icon: .symbol(model.batterySymbol), text: model.menuBarText).equatable()
        }
    }
}

/// Redrawn only when the icon or the text actually changes.
private struct MenuBarLabelContent: View, Equatable {
    enum Icon: Equatable {
        case drawn(soc: Int?, state: BatteryState, power: String?, voltage: String?)
        case rendered(BatteryIconState, BatteryIconStyle)
        case symbol(String)
    }

    let icon: Icon
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            switch icon {
            case let .drawn(soc, state, power, voltage):
                Image(nsImage: BatteryIcon.image(soc: soc, state: state, power: power, voltage: voltage))
            case let .rendered(state, style):
                Image(nsImage: BatteryIconRenderer.image(for: state, style: style))
                    .accessibilityLabel(BatteryIconRenderer.accessibilityLabel(for: state))
            case let .symbol(name): Image(systemName: name)
            }
            if !text.isEmpty {
                Text(text).monospacedDigit()
            }
        }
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
                             end: end, range: model.chartRange))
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
            stationTab
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
    }

    @ViewBuilder private var stationTab: some View {
        PowerFlowView(reading: state.reading, stale: state.stale, animate: state.animate)
        HistoryChartView(data: state.chart,
                         range: Binding(get: { state.chart.range }, set: { model.chartRange = $0 }))
        if let mode = state.reading?.acMode {
            row("AC mode", acModeNames[mode] ?? mode)
        }
        Divider()
        outputs
    }

    private var topBar: some View {
        Text(state.title).font(.headline)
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
                openSettings()
                bringSettingsToFront()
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

/// A menu bar app (LSUIElement) is not active when its menu is clicked, so
/// `openSettings()` alone opens the window behind the frontmost app. Activate
/// once the window exists and raise it explicitly; it can appear a run loop
/// later, hence the retries.
@MainActor
func bringSettingsToFront(attempt: Int = 0) {
    let window = NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true && $0.isVisible }
    guard let window else {
        if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { bringSettingsToFront(attempt: attempt + 1) }
        }
        return
    }
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
}
