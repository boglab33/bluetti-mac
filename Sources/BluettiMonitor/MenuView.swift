// The menu bar window: station header, power flow, history, outputs.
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
        MenuBarLabelContent(symbol: model.batterySymbol, text: model.menuBarText).equatable()
    }
}

/// Redrawn only when the symbol or the text actually changes.
private struct MenuBarLabelContent: View, Equatable {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(text).monospacedDigit()
        }
    }
}

/// Everything the menu shows.
struct MenuState: Equatable {
    var title: String
    var status: String
    var picture: NSImage?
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
            title: model.model.isEmpty ? "Bluetti" : "Bluetti \(model.model)",
            status: model.status,
            picture: model.picture,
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
            header
            Divider()
            PowerFlowView(reading: state.reading, stale: state.stale, animate: state.animate)
            HistoryChartView(data: state.chart,
                             range: Binding(get: { state.chart.range }, set: { model.chartRange = $0 }))
            if let mode = state.reading?.acMode {
                row("AC mode", acModeNames[mode] ?? mode)
            }
            Divider()
            outputs
            Divider()
            HStack {
                Button("Refresh now") { model.refresh() }
                Spacer()
                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 380)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let picture = state.picture {
                    Image(nsImage: picture).resizable().scaledToFit()
                } else {
                    Image(systemName: "bolt.batteryblock.fill")
                        .resizable().scaledToFit()
                        .padding(10)
                        .foregroundStyle(Color.flowGreen)
                }
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.title).font(.headline)
                Text(state.status).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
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
        let name = output == .ac ? "AC" : "DC / USB"
        let sockets = output == .ac ? "AC sockets" : "12 V and USB ports"
        let now = formatPower(output == .ac ? state.reading?.acOut : state.reading?.dcOut)
        let alert = NSAlert()
        alert.messageText = "Turn off \(name) output?"
        alert.informativeText = "Everything plugged into the \(sockets) loses power (now \(now))."
        alert.addButton(withTitle: "Turn Off")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
