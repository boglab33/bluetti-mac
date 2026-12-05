// Settings window: power station, updates, menu bar, picture, login item.

import AppKit
import BluettiCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false
    @State private var found: [FoundStation] = []
    @State private var scanError: String?
    @State private var scanned = false

    var body: some View {
        Form {
            Section("Power station") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.deviceID.isEmpty ? "Automatic" : "Bluetti \(model.deviceModel)")
                        Text(model.deviceID.isEmpty ? "Uses the first supported power station found nearby"
                                                    : (model.deviceName.isEmpty ? model.deviceID : model.deviceName))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.deviceID.isEmpty {
                        Button("Forget") { model.forgetStation() }
                    }
                }
            }

            Section {
                if scanning {
                    HStack { ProgressView().controlSize(.small); Text("Scanning…") }
                } else if let scanError {
                    Text("Scan failed: \(scanError)").foregroundStyle(.red)
                } else if found.isEmpty {
                    Text(scanned ? "No Bluetti power stations found" : "Press Scan to look for power stations")
                        .foregroundStyle(.secondary)
                }
                ForEach(found) { station in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(station.name)
                            Text(station.encrypted == true ? "Signal \(station.rssi) dBm · encrypted, read-only"
                                                          : "Signal \(station.rssi) dBm")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use") { model.use(station) }
                            .disabled(station.id.uuidString == model.deviceID)
                    }
                }
            } header: {
                HStack {
                    Text("Nearby")
                    Spacer()
                    Button("Scan", action: scan).disabled(scanning)
                }
            } footer: {
                Text("The station accepts one Bluetooth connection at a time. Close the BLUETTI app before scanning.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Updates") {
                Stepper(value: $model.interval, in: 2...600, step: 1) {
                    Text("Update every \(Int(model.interval)) s")
                }
                Toggle(isOn: $model.keepConnected) {
                    Text("Stay connected")
                    Text("Faster and lighter. The BLUETTI phone app cannot connect while this is on.")
                }
            }

            Section("Menu bar") {
                Toggle(isOn: $model.showPower) {
                    Text("Show power")
                    Text("Total input and output next to the battery level, e.g. +1650 −450 W")
                }
                Toggle(isOn: $model.showVoltage) {
                    Text("Show grid voltage")
                    Text("e.g. 229 V, or 0 V while the grid is off. Not every model reports it.")
                }
            }

            Section("Picture in the menu") {
                Toggle(isOn: $model.downloadPhoto) {
                    Text("Official product photo")
                    Text("Downloaded once from BLUETTI’s web shop (bluettipower.com) and cached.")
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your own picture")
                        Text(model.customImage.isEmpty ? "A photo of your own station instead"
                                                       : URL(fileURLWithPath: model.customImage).lastPathComponent)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.customImage.isEmpty {
                        Button("Remove") { model.customImage = "" }
                    }
                    Button("Choose…", action: choosePicture)
                }
            }

            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin },
                                                        set: { model.launchAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 860)
    }

    private func scan() {
        scanning = true
        scanError = nil
        found = []
        Task { @MainActor in
            do {
                found = try await BLECentral.shared.scan(seconds: 8)
            } catch {
                scanError = error.localizedDescription
            }
            scanning = false
            scanned = true
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.customImage = url.path
        }
    }
}
