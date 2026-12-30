// Settings window, in tabs: the power station (and its picture) and general
// options (menu bar, language, login item).

import AppKit
import BluettiCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            StationSettings()
                .tabItem { Label("Station", systemImage: "bolt.batteryblock") }
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 480)
    }
}

private struct StationSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false
    @State private var found: [FoundStation] = []
    @State private var scanError: String?
    @State private var scanned = false
    @State private var signingIn = false

    var body: some View {
        Form {
            Section("Power station") {
                HStack(spacing: 12) {
                    Group {
                        if let picture = model.picture {
                            Image(nsImage: picture).resizable().scaledToFit()
                        } else {
                            Image(systemName: "bolt.batteryblock.fill")
                                .resizable().scaledToFit()
                                .padding(8)
                                .foregroundStyle(Color.flowGreen)
                        }
                    }
                    .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.deviceID.isEmpty ? String(localized: "Automatic") : "\(model.brand.displayName) \(model.deviceModel)")
                        Text(model.deviceID.isEmpty ? String(localized: "Uses the first supported power station found nearby")
                                                    : (model.deviceName.isEmpty ? model.deviceID : model.deviceName))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.deviceID.isEmpty {
                        Button("Forget") { model.forgetStation() }
                    }
                }
                if let kind = model.detected?.secret {
                    SecretField(kind: kind)
                    if kind == .ecoflowUserID {
                        HStack {
                            Text("Don't know it? Sign in once and the app finds it. The password is not kept.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Sign in to EcoFlow…") { signingIn = true }
                        }
                    }
                }
            }
            .sheet(isPresented: $signingIn) {
                EcoFlowSignIn { model.setSecret(.ecoflowUserID, $0) }
            }

            Section {
                if scanning {
                    HStack { ProgressView().controlSize(.small); Text("Scanning…") }
                } else if let scanError {
                    Text("Scan failed: \(scanError)").foregroundStyle(.red)
                } else if found.isEmpty {
                    Text(scanned ? "No supported power stations found" : "Press Scan to look for power stations")
                        .foregroundStyle(.secondary)
                }
                ForEach(found) { station in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(station.name)
                            Text(stationDetails(station))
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
                Text("The station accepts one Bluetooth connection at a time. Close its phone app before scanning.")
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

            Section("Picture") {
                Toggle(isOn: $model.downloadPhoto) {
                    Text("Official product photo")
                    Text("Downloaded once from BLUETTI’s web shop (bluettipower.com) and cached.")
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your own picture")
                        Text(model.customImage.isEmpty ? String(localized: "A photo of your own station instead")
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
        }
        .formStyle(.grouped)
        .frame(height: 640)
    }

    private func stationDetails(_ s: FoundStation) -> String {
        var parts = ["\(s.brand.displayName) \(s.model)", String(localized: "signal \(s.rssi) dBm")]
        if s.encrypted == true { parts.append(String(localized: "encrypted, read-only")) }
        if let kind = s.detected?.secret, kind.isRequired { parts.append(String(localized: "needs the \(kind.label)")) }
        return parts.joined(separator: " · ")
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.customImage = url.path
        }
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
}

private struct SecretField: View {
    @EnvironmentObject var model: AppModel
    let kind: SecretKind
    @State private var text = ""

    var body: some View {
        TextField(kind.label, text: $text, prompt: Text(prompt))
            .onAppear { text = model.secret(kind) }
            .onChange(of: model.secrets) { text = model.secret(kind) }
            .onSubmit { model.setSecret(kind, text) }
            .onDisappear { model.setSecret(kind, text) }
    }

    private var prompt: LocalizedStringKey {
        switch kind {
        case .ecoflowUserID: "Your EcoFlow account's user ID"
        case .djiPairKey: "32 characters, from the DJI Home app"
        case .jackeryKey: "Optional: most stations work without it"
        }
    }
}

/// One-time EcoFlow sign-in that returns the account's user ID.
private struct EcoFlowSignIn: View {
    let onUserID: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var login = ""
    @State private var password = ""
    @State private var region = EcoFlowAccount.Region.global
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to EcoFlow").font(.headline)
            Text("Only to find your user ID, which the station asks for on every connection. The password is sent once to EcoFlow and not saved.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Email", text: $login)
                SecureField("Password", text: $password)
                Picker("Region", selection: $region) {
                    ForEach(EcoFlowAccount.Region.allCases) { Text($0.name).tag($0) }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign in", action: signIn).keyboardShortcut(.defaultAction)
                    .disabled(working || login.isEmpty || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func signIn() {
        working = true
        error = nil
        Task { @MainActor in
            do {
                let id = try await EcoFlowAccount.userID(login: login, password: password, region: region)
                password = ""
                onUserID(id)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Icon style", selection: $model.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Toggle(isOn: $model.showPower) {
                    Text("Show power")
                    if model.menuBarStyle != .classic {
                        Text("Input while charging, output otherwise, e.g. 450 W")
                    } else {
                        Text("Total input and output next to the battery level, e.g. +1650 −450 W")
                    }
                }
                Toggle(isOn: $model.showVoltage) {
                    Text("Show grid voltage")
                    Text("e.g. 229 V, while the grid is on. Not every model reports it.")
                }
            }

            Section {
                LanguagePicker()
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin },
                                                        set: { model.launchAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
        .frame(height: 340)
    }
}

private struct LanguagePicker: View {
    /// The language the app runs in now; another choice needs a restart.
    @State private var running = AppLanguage.chosen
    @State private var chosen = AppLanguage.chosen

    var body: some View {
        Picker("Language", selection: $chosen) {
            Text("Same as macOS").tag(String?.none)
            Divider()
            ForEach(AppLanguage.available, id: \.self) { code in
                Text(verbatim: AppLanguage.name(code)).tag(Optional(code))
            }
        }
        .onChange(of: chosen) { AppLanguage.chosen = chosen }
        if chosen != running {
            HStack {
                Text("The new language shows after a restart.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Restart Now") { AppLanguage.relaunch() }
            }
        }
    }
}
