# Development notes and handoff

Everything needed to continue work on Bluetti Monitor for macOS: what is done and verified, what
is not, how the station protocol works, what went wrong in the GNOME version and how it was
fixed, where the macOS code is most likely to need fixes, and how to test and release.

Read this together with the [README](../README.md).

## 1. Status

| Part | State |
|---|---|
| `BluettiCore` (protocol, register maps, reading, ETA, history, BLE encryption) | Builds and passes 15 test cases on Linux (Swift 6.2, Docker `swift:6.2-noble`) and on macOS (Swift 6.3.2). Expected values come from the GNOME extension, which works against a real AC200PL, and for the encryption from bluetti-bt-lib's own code. |
| Encrypted stations (read-only) | The key exchange and AES framing are verified only by unit tests and a simulated station, not on a real encrypted unit. The Elite 200 V2 register map (`ExtraDevices.swift`) is unverified too. |
| `BluettiMonitor` (macOS app: CoreBluetooth, SwiftUI, Charts) | Builds on macOS (Xcode, Swift 6.3.2) with no errors or warnings. `Bluetooth.swift` routes encrypted stations through `EncryptedSession`, and the app hides the output switches for them (section 3). |
| `scripts/build-app.sh` | Works, including `UNIVERSAL=1` (arm64 + x86_64). v1.0 to v1.0.3 were released from it (ad-hoc signed, not notarized). |
| CI workflow (`.github/workflows/build.yml`) | Not in the repository yet: the GitHub token used for the first push lacked the `workflow` scope. Content is in section 9. |
| Real-device test on macOS | Partly done with an AC200PL: auto-detect, Bluetooth permission, menu bar text, power-flow diagram, history chart and AC mode work. The rest of the checklist in section 7 (output switching, out-of-range recovery, *Stay connected* off, launch at login, dark mode) is not checked yet. |

**Next:** go through the rest of the checklist in section 7, add the CI workflow, then consider
a Developer ID signature (section 8).

## 2. Related project

The GNOME Shell extension [boglab33/bluetti-gnome](https://github.com/boglab33/bluetti-gnome)
(also on extensions.gnome.org as *Bluetti Monitor*) is the reference implementation. This app
is a port of it; when in doubt, its behaviour is the specification:

| GNOME (`extension/<uuid>/`) | macOS (`Sources/`) |
|---|---|
| `lib/protocol.js` | `BluettiCore/Protocol.swift` |
| `lib/devices.js` | `BluettiCore/Devices.swift` |
| none | `BluettiCore/ExtraDevices.swift` (hand-written maps, see section 11) |
| none | `BluettiCore/Encryption.swift`, `AESCBC.swift`, `BluettiCrypto.swift` (BLE encryption) |
| `lib/station.js` (`computeEta`, `StationMonitor`) | `BluettiCore/Station.swift`, `BluettiMonitor/StationMonitor.swift` |
| `lib/history.js` | `BluettiCore/History.swift` |
| `lib/bluez.js` (BlueZ D-Bus) | `BluettiMonitor/Bluetooth.swift` (CoreBluetooth) |
| `lib/flow.js` (Cairo) | `BluettiMonitor/PowerFlowView.swift` (Canvas) |
| `lib/chart.js` (Cairo) | `BluettiMonitor/HistoryChartView.swift` (Swift Charts) |
| `lib/photos.js` | `BluettiMonitor/Photos.swift` |
| `extension.js` | `BluettiMonitor/MenuView.swift`, `AppModel.swift` |
| `prefs.js` + GSettings schema | `BluettiMonitor/SettingsView.swift` + `UserDefaults` |

Both use the same register maps (generated from bluetti-bt-lib 0.1.8), colours, layout numbers,
thresholds and texts.

## 3. Bluetti BLE protocol

Unencrypted Bluetti stations speak **Modbus RTU over a GATT service**:

- Service `0000FF00-0000-1000-8000-00805F9B34FB` (`FF00`)
- Notify characteristic `FF01`: responses arrive here, possibly split over several notifications
- Write characteristic `FF02`: requests go here

Frames (`Command` in `Protocol.swift`):

```
Request:  01 fn addrHi addrLo valHi valLo crcLo crcHi
  fn 03 = read `val` registers starting at `addr`
  fn 06 = write `val` to register `addr`
Response: read  -> 01 03 byteCount data... crcLo crcHi      (2*count + 5 bytes)
          write -> echo of the request                       (8 bytes)
          error -> 01 (fn|80) code crcLo crcHi               (5 bytes)
CRC: CRC-16/MODBUS (init 0xFFFF, poly 0xA001 reflected), little endian
```

Known-good frames (tested in `ProtocolTests`):

| Command | Bytes |
|---|---|
| read 36, count 8 | `01 03 00 24 00 08 04 07` |
| read 3007, count 2 | `01 03 0B BF 00 02 F7 CB` |
| write 3008 = 1 (DC on) | `01 06 0B C0 00 01 4A 12` |

Registers are 16-bit big endian. AC200PL (protocol V1) fields the app uses:

| Register | Field | Meaning |
|---|---|---|
| 36 | `dc_input_power` | solar / car input, W |
| 37 | `ac_input_power` | grid input, W |
| 38 | `ac_output_power` | W |
| 39 | `dc_output_power` | 12 V + USB, W |
| 43 | `total_battery_percent` | 0–100 |
| 70 | `ac_output_mode` | enum `OutputMode`: STOP, INVERTER_OUTPUT, BYPASS_OUTPUT_C/D (grid passthrough), LOAD_MATCHING |
| 3007 | `ctrl_ac` | AC output on/off (read and write, 0/1) |
| 3008 | `ctrl_dc` | DC output on/off (read and write, 0/1). **USB follows DC; there is no separate USB switch.** |

`planReads` merges these into three requests: `[36, 8]`, `[70, 1]`, `[3007, 2]`. V2 models use
other addresses (e.g. AC180: `[102, 1]`, `[140, 7]`, `[2011, 2]`); `Devices.swift` has all 29.

**One connection at a time.** The station accepts a single BLE central. While the app (or the
GNOME extension on another computer, or the BLUETTI phone app) is connected, nothing else can
connect. *Stay connected* (default on) keeps the link between readings; off, it connects for each
reading.

**Encryption.** Some newer V2 firmware encrypts the BLE traffic (handshake + AES), ported from
bluetti-bt-lib in `Encryption.swift` (`EncryptedSession`, a pure state machine; `BLELink` feeds it
notifications and writes what it returns). Key-exchange messages are
`2a 2a | type, length, data | 2-byte byte sum`:

1. The station sends a plain challenge (type 1, 4 bytes). IV = MD5(challenge reversed), temporary
   AES-128 key = IV XOR a static local key. We answer with type 2 (IV bytes 8–11); the station
   confirms with type 3.
2. Inside the temporary channel (AES-CBC with that key and IV, header = 2-byte length) the station
   sends its P-256 public key, signed with its key and verified with the static public key "K2"
   (type 4). We send our own new P-256 key, signed with the static private key "L1" (type 5).
   The station accepts it (type 6, code 0).
3. The secure key is the ECDH P-256 shared secret. From then on every frame is
   `BE16 length | 4-byte seed | AES-256-CBC(zero-padded Modbus frame)` with IV = MD5(seed).

Detection: the station advertises it in its manufacturer data: `"BLUETTI"` = plain, `"BLUETTE"` /
`"BLUETTF"` = encrypted. CoreBluetooth puts the 2-byte company id in front of that data, so
`isEncrypted(manufacturerData:)` searches for the marker instead of checking a prefix. With the
marker, `BLELink` waits for the handshake (15 s) before the first request. Without it (unknown
marker, or a station opened by its saved identifier), the station's challenge starts the session
(`EncryptedSession.isChallenge`: exactly `2a 2a 01 04`, 4 bytes and a valid byte sum). A plain
Modbus reply can span several notifications and its register data can start with `2a 2a`, so
detection is skipped while a plain reply is half assembled, and when the marker says plain. A
plain request already in flight is sent again, encrypted. Encrypted stations are read-only for
now: writes are refused, the menu hides the switches. Before switching an output on a freshly
opened link, the app reads the station once, so a plain write never goes out before an
encrypted station has been detected. The three static keys were extracted from
BLUETTI firmware/apps by bluetti_mqtt and bluetti-bt-lib; BLUETTI may change them in new
firmware, and a station that needs BLUETTI's per-device authorisation fails with "Encryption
handshake failed" or "Encryption handshake did not finish".

**Names.** BLE names are model + serial, e.g. `AC200PL2425000061395`; `modelFromName` uses the
regex from bluetti-bt-lib. macOS never exposes the BLE MAC address, so the selected station is
stored as the `CBPeripheral.identifier` UUID, which is specific to this Mac.

## 4. Runtime design (macOS)

- Everything that touches CoreBluetooth or UI state is `@MainActor`. `CBCentralManager` is created
  with `queue: .main`, delegate methods are `nonisolated` and hop in with
  `MainActor.assumeIsolated`.
- `BLECentral.shared` owns the one `CBCentralManager`: `ready()` (waits for powered-on, explains
  off/unauthorized), `scan(seconds:stop:)` (several scans may run at once, they share one
  CoreBluetooth scan), `knownPeripheral(_:)` (`retrievePeripherals`, no scan needed), `connect`,
  `disconnect`.
- `BLELink` is one GATT session: connect → discover `FF00` → discover `FF01`/`FF02` → enable
  notify → ready. `request(_:)` writes one command (with response if the characteristic supports
  it), collects notifications until `Command.expectedSize` bytes are in, then validates with
  `Command.payload(of:)`. One request at a time; 5 s timeout.
- `Waiter<T>` wraps a checked continuation with a timeout; late callbacks after a timeout are
  ignored.
- `StationMonitor` runs the polling loop: fixed period (`interval`, default 3 s, measured from the
  start of each poll), exponential-ish backoff on failures (interval × min(1 + failures, 6)),
  `refresh()` wakes it early. Polls and output switches share a `SerialQueue`, so a switch never
  interleaves with a read.
- Auto-detect: with no saved station, the first station found in a scan is used and reported via
  `onFound`; `AppModel` stores it **without** restarting the monitor (`keepMonitor` flag).
  Changing station, model, interval or *Stay connected* restarts the monitor (debounced 300 ms).
- `AppModel` publishes `reading`, `connected`, `error`, `history`, `picture`, `now` (ticks every
  5 s for "updated N s ago"). History is saved every 5 minutes and on quit.
- Output switch: write `ctrl_ac`/`ctrl_dc`, wait 1 s, read again, report whether the station
  confirms. Turning an output **off** always asks first (NSAlert).

## 5. Lessons from the GNOME version (do not reintroduce)

1. **A stopped monitor must not keep or cut the link.** In GNOME, restarting after auto-detect
   let the old monitor's late `Disconnect` cut the new monitor's connection ("Connection lost").
   Here: `poll()` drops the link if the monitor was stopped while connecting, and auto-detect does
   not restart the monitor at all.
2. **One request at a time, and wait for the previous write.** BlueZ failed with `InProgress`
   when the next write started before the previous `WriteValue` returned. CoreBluetooth queues
   writes, but `BLELink` still allows only one request in flight.
3. **Fixed polling period**, not "sleep N seconds after each poll", otherwise the effective
   interval is N + read time (~1 s per reading).
4. **ETA thresholds.** Without them the estimate showed "341 h" at 100 % during grid
   passthrough. Rules (`Reading.eta`): `charged` if SoC ≥ 100 and input > 0; to full only if net
   power > +30 W; to empty only if net < −30 W; nothing above 99 h.
5. **History gaps.** When the station was out of range, a straight line across the gap looked
   like real data. `historyRuns` splits at gaps larger than max(90 s, 3 × median spacing).
6. **Switch feedback loops.** In GNOME, setting a switch from code fired the "toggled" handler
   and could send a write. The SwiftUI `Binding` setter only runs on user action, but keep it
   that way (do not write to the station from `onChange`).
7. **Error text.** Show short messages (e.g. "Not Connected"), keep details in the log.
8. **Photos.** Two shop photos (AC500, AC60P) are JPEGs on white; `clearBackground` flood-fills
   the white from the borders. The download is **off by default** (it contacts bluettipower.com);
   the fallback is an SF Symbol.

## 6. Where compile or runtime fixes are most likely

Written without a Mac, so check these first:

- **Concurrency diagnostics** (depends on Xcode version): `nonisolated` delegate methods +
  `MainActor.assumeIsolated` in `Bluetooth.swift`; `Waiter` continuation; `SerialQueue`;
  `AppModel.shared` / `@StateObject`. The package uses Swift tools 5.9 (Swift 5 language mode), so
  most issues should be warnings. Fix real errors, do not switch to Swift 6 mode now.
- **Swift Charts** in `HistoryChartView.swift`: `AreaMark(x:y:series:stacking:)` with
  `.unstacked` (areas must not stack), `AxisMarks(values:)` with `[Double]`, `chartOverlay` +
  `proxy.plotFrame` (macOS 14) for hover.
- **Canvas** in `PowerFlowView.swift`: arc direction (`addArc(... clockwise: false)` should draw
  the ring clockwise through the top, with the gap at the bottom; flip if it is upside down),
  `context.resolve(Image(systemName:))` sizing, text anchors.
- **SF Symbol names**: `sun.max.fill`, `powerplug.fill`, `cable.connector`,
  `poweroutlet.type.f.fill`, `bolt.batteryblock.fill`, `battery.0percent` … `battery.100percent`,
  `battery.100percent.bolt`. A wrong name silently draws nothing; swap for an existing one.
- **MenuBarExtra (.window)**: label with `HStack { Image; Text }`; `openSettings()` from the menu
  window in an `LSUIElement` app (the settings window may open behind other windows; we call
  `NSApp.activate` first); NSAlert from the menu window (the menu window may close when the alert
  opens; the switch must then still show the real state after the next reading).
- **Bluetooth permission (TCC)**: needs `NSBluetoothAlwaysUsageDescription` in Info.plist, which
  only exists in the `.app` bundle. Running the bare executable from `swift run` will crash or be
  denied; always test the bundle from `scripts/build-app.sh`. Ad-hoc re-signing can make macOS ask
  again.
- **SMAppService** (*Launch at login*) works best when the app is in `/Applications`.
- **`scripts/build-app.sh`** uses `sips`, `iconutil`, `codesign`, `ditto`, `defaults` (all
  built into macOS). `UNIVERSAL=1` needs full Xcode.

## 7. Test checklist (real station)

Close the BLUETTI phone app and make sure no other computer holds the connection (the GNOME
extension keeps it while *Stay connected* is on).

1. `swift test` passes.
2. `scripts/build-app.sh` builds; `open "build/Bluetti Monitor.app"`; macOS asks for Bluetooth;
   allow.
3. Menu bar shows the battery symbol and `NN%  +in −out W` within ~15 s. Compare with the BLUETTI
   app or the station's display.
4. Menu: model name, "Updated N s ago" counting, diagram values match the station; dots move on
   active lines; inactive nodes grey; ring colour and percentage; time to full/empty or "Full".
5. Chart fills over a few minutes; hover shows values; 15 min / 1 h / 24 h switch and are
   remembered after restart.
6. Settings: Scan lists the station with signal strength; Use / Forget work; with nothing selected
   the first station is picked automatically and remembered.
7. Interval change takes effect; *Stay connected* off → the BLUETTI app can connect between
   readings.
8. Walk out of range or switch the station off: status shows the error and "last data …", the
   diagram dims, the chart shows a gap; coming back reconnects by itself.
9. Output switches: turning **on** works without a prompt; turning **off** asks first; after
   Cancel the switch shows the real state. Only test with outputs where losing power is harmless.
10. Quit and reopen: history is still there. *Launch at login* survives a re-login.
11. Light and dark mode both readable.
12. Encrypted station (e.g. Elite 200 V2, `PR200V2…`): Settings shows "encrypted, read-only" and
    Use works; the log shows "station uses BLE encryption, starting key exchange" (Console.app,
    filter "Bluetti Monitor"); readings appear and match the BLUETTI app; the menu has no output
    switches. Note any "Encryption handshake …" error.

## 8. Releasing

- **GitHub release**: build with `scripts/build-app.sh`, attach `build/BluettiMonitor-<version>.zip`
  (`gh release create v1.0 build/BluettiMonitor-1.0.zip`).
- Unsigned or ad-hoc builds are blocked by Gatekeeper on other Macs (right-click → Open, or
  `xattr -dr com.apple.quarantine`). For a smooth install: Apple Developer Program ($99/year),
  *Developer ID Application* certificate, then
  `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… scripts/build-app.sh`
  (hardened runtime is on; no extra entitlements needed outside the sandbox).
- Version: `CFBundleShortVersionString` / `CFBundleVersion` in `Resources/Info.plist`.
- Optional later: a Homebrew cask pointing at the release zip.

## 9. CI workflow (to add)

Pushing workflow files needs a token with the `workflow` scope
(`gh auth refresh -h github.com -s workflow`). Then add `.github/workflows/build.yml`:

```yaml
name: Build

on:
  push:
  pull_request:
  workflow_dispatch:

jobs:
  core-linux:
    runs-on: ubuntu-latest
    container: swift:6.2-noble
    steps:
      - uses: actions/checkout@v4
      - run: swift test

  app-macos:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
      - run: swift test
      - run: UNIVERSAL=1 scripts/build-app.sh
      - uses: actions/upload-artifact@v4
        with:
          name: BluettiMonitor
          path: build/BluettiMonitor-*.zip
```

## 10. Backlog

- Output switching on encrypted stations (bluetti-bt-lib PR #59 is a reference).
- Verify the PR200V2/E200V2 register maps and capacity on a real Elite 200 V2; move them to the
  generator (and out of `ExtraDevices.swift`) once bluetti-bt-lib has them.
- EcoFlow stations (different protocol; would need its own core module).
- Low-battery / input-lost notifications (UserNotifications).
- A desktop / Notification Center widget (WidgetKit; needs an app group to share state).
- Localisation (Ukrainian first).

## 11. Conventions

- License GPL-2.0-or-later; keep the bluetti-bt-lib MIT notice in `Devices.swift` (the generator
  adds it).
- Regenerate register maps only with `tools/gen_devices.py`, never edit `Devices.swift` by hand.
  The one exception is `ExtraDevices.swift`: hand-written maps for models bluetti-bt-lib does not
  have yet (Elite 200 V2 from its open PRs #116 / #49). Generated entries win on a name clash, and
  a unit test fails once `Devices.swift` has the same model, as a reminder to delete the entry.
- Keep `BluettiCore` free of Apple-only frameworks so it keeps building and testing on Linux.
  The one exception is the crypto shim `BluettiCrypto.swift`: it imports CryptoKit on macOS and
  swift-crypto (`Crypto`, same API, a Linux-only dependency in `Package.swift`) elsewhere. Keep
  all crypto imports in that file.
- Keep behaviour and texts in step with the GNOME extension where it makes sense.
