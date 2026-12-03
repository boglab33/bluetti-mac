// The menu bar window: station header, power flow, history, outputs.

import AppKit
import BluettiCore
import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: model.batterySymbol)
            Text(model.menuBarText).monospacedDigit()
        }
    }
}

struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openSettings) private var openSettings
    /// The menu window stays alive while closed; animate only while it is open.
    @State private var visible = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            PowerFlowView(reading: model.reading, stale: model.isStale, animate: visible)
            HistoryChartView()
            if let mode = model.reading?.acMode {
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
        .windowVisible($visible)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let picture = model.picture {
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
                Text(model.model.isEmpty ? "Bluetti" : "Bluetti \(model.model)").font(.headline)
                Text(model.status).font(.caption).foregroundStyle(.secondary)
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
                if model.reading?.canSwitch.contains(output) ?? true {
                    // Label on the left, switch on the right edge, like the rows above.
                    HStack {
                        Text(output == .ac ? "AC output" : "DC / USB output")
                        Spacer()
                        Toggle(output == .ac ? "AC output" : "DC / USB output", isOn: binding(output))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(model.reading == nil || !model.connected || model.busy)
                    }
                }
            }
        }
    }

    private func binding(_ output: Output) -> Binding<Bool> {
        Binding(
            get: { model.reading?.isOn(output) ?? false },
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
        let now = formatPower(output == .ac ? model.reading?.acOut : model.reading?.dcOut)
        let alert = NSAlert()
        alert.messageText = "Turn off \(name) output?"
        alert.informativeText = "Everything plugged into the \(sockets) loses power (now \(now))."
        alert.addButton(withTitle: "Turn Off")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
