# Bluetti Monitor for macOS

See your Bluetti power station from the Mac menu bar: how full the battery is, how much power
comes in (grid, solar) and goes out (AC sockets, DC/USB), how long until it is full or empty, and
switch the outputs on or off. The app talks to the station directly over Bluetooth LE, like the
BLUETTI phone app does. No cloud, no account, no extra services. The macOS sibling of the
[GNOME Shell extension](https://github.com/boglab33/bluetti-gnome).

**[Download the latest release](https://github.com/boglab33/bluetti-mac/releases/latest)** ·
[Install](#install)

🇺🇦 **[Українською](README.uk.md)**: this is the `ukraine` branch. It adds the planned outage
schedule of Ukrainian grid operators; download it from the
[Ukrainian release](https://github.com/boglab33/bluetti-mac/releases/tag/v1.3.1-ua).

<p align="center">
  <img src="docs/screenshots/outages-ring.png" width="380" alt="Outages tab: 24-hour ring for queue 6.2, 2 h 25 min until the outage, next outage 16:30–20:00 and whether the battery lasts">
  <br>
  <em>The Outages tab of the Ukrainian build</em>
</p>

<p align="center">
  <img src="docs/screenshots/outage.webp" width="450" alt="Menu during a power outage: grid off, 91 %, 4 h 45 min left, AC sockets running from the battery">
  <br>
  <em>During a power outage: the grid is off, the battery runs the AC sockets, 4 h 45 min left</em>
</p>

<p align="center">
  <img src="docs/screenshots/menu-bar.png" width="181" alt="Menu bar item: battery icon, 100 %, +382 W in, −388 W out"><br>
  <em>In the menu bar: battery level, total power in and out</em>
</p>

<p align="center">
  <img src="docs/screenshots/menu.png" width="380" alt="Menu: power-flow diagram with grid input, AC and DC/USB output around the battery ring at 69 %, 24-hour history chart, AC mode and output switches">
  &nbsp;&nbsp;
  <img src="docs/screenshots/settings.png" width="380" alt="Settings, Station tab: selected power station with its photo, Bluetooth scan, update interval, stay connected, picture">
  <br>
  <em>Left: click the menu bar item. Here the station charges from the grid and passes it through
  to the AC sockets at the same time. Right: settings.</em>
</p>

## What it does

- **Menu bar**: battery icon, `90%  +1797 −546 W` (total input / total output).
- **Menu**: an animated power-flow diagram (solar/DC and grid in, the battery ring with time to
  full/empty, DC/USB and AC out; dots run faster with more power), a history chart of input,
  output and battery level (15 min / 1 h / 24 h, hover for values), AC mode, and AC and DC/USB
  output switches. USB ports follow DC. Turning an output off asks for confirmation first.
- **Grid voltage**: shown under the grid input (`Grid · 229 V`, or `Grid off` during an outage),
  and optionally in the menu bar while the grid is on. Models whose register map has no grid voltage (e.g. Elite 200 V2)
  just show `Grid`.
- **Outage schedule** (off by default): follows your sub-queue of the hourly outage schedule (ГПВ)
  in the *Outages* tab of the menu: a 24-hour ring or half-hour strips for today and tomorrow, the day's outages, and a
  warning when the operator announces emergency outages (the schedule does not apply then). During
  an outage it shows when the grid is due back and when the battery runs out at the load of the last
  10 minutes; while the grid is on, the next outage and whether the battery covers it. The battery
  icon turns green if it lasts until the grid is back (with half an hour to spare), yellow if it is
  close or the outage is not on the schedule, red if it runs out first. The schedule is checked every
  15 minutes and kept on disk, so it still works when an outage takes the internet down.

  | Region | Source | Find queue by address |
  |---|---|---|
  | Kyiv, Dnipro region (DTEK and CEK) | YASNO | yes |
  | Poltava region | poe.pl.ua | yes |
  | Mykolaiv region | off.energy.mk.ua | yes |
  | Lviv, Ternopil, Zakarpattia regions | OE_OUTAGE_DATA¹ | yes, from the operator's site |
  | Ivano-Frankivsk, Zhytomyr, Khmelnytskyi, Rivne, Zaporizhzhia, Kharkiv, Chernihiv, Cherkasy regions | OE_OUTAGE_DATA¹ | no (link to the operator's site) |
  | Kyiv region, Odesa region | outage-data-ua² | no (link to the operator's site) |

  Not supported: Chernivtsi, Sumy, Volyn, Vinnytsia and Kirovohrad regions (their sites publish the
  schedule as pictures or behind a login, or the only copy has no licence), and regions with no
  published schedule.

  ¹ [OE_OUTAGE_DATA](https://github.com/yaroslav2901/OE_OUTAGE_DATA), collected from the operators'
  sites; errors in the schedule can be reported in [t.me/OUTAGE_CHAT](https://t.me/OUTAGE_CHAT).
  ² [outage-data-ua](https://github.com/uapowerguardkit/outage-data-ua) (MIT), collected from the DTEK sites.
- **Other brands** (experimental, not yet tried on real stations): the same menu for stations of
  other makers, over Bluetooth directly, no cloud while running.

  | Brand | Models | You provide |
  |---|---|---|
  | EcoFlow | River 2 / 2 Max / 2 Pro, River 3 / 3 Plus / 3 UPS, Delta 2 / 2 Max, Delta 3 family, Delta Pro, Delta Pro 3 | your EcoFlow account's user ID (or sign in once in settings to find it; the password is not kept) |
  | Anker SOLIX | C300 (DC), C800, C1000, C1000 Gen 2, F2000, F2600, F3800, 757, F1200 | nothing; newer units may ask for a button press on the station |
  | FOSSiBOT / SYDPOWER / AFERIY | F2400, F3600 Pro, F1800, N052, N066, P210, P310 | nothing |
  | ALLPOWERS | R600, VOLIX P1800 (others read-only) | nothing |
  | DJI Power | 1000, 1000 V2, 1000 Mini, 2000 | the 32-character pair key from DJI Home |
  | Jackery | Explorer models by model code | usually nothing; some need their Bluetooth key |

  Close the maker's phone app first: every station accepts one Bluetooth connection at a time.
  Reports from owners (works / doesn't, with the model) are very welcome.
- **Settings**: pick the station from a Bluetooth scan (otherwise the first one found is used),
  update interval (default 3 s), stay connected or connect per reading, power and grid voltage in the menu bar, outage region and sub-queue (pick it or find it by address),
  the station's picture (built-in symbol, the official product photo, or your own), launch at login.
- **Languages**: English, Ukrainian, German, French, Spanish, Italian, Polish, Portuguese (Brazil),
  Russian, Japanese and Chinese (Simplified), following the language set in macOS or the one picked in
  Settings → General. The outage schedule is in English, Ukrainian and Russian. Translations live in
  `Resources/Localization`; `tools/check_strings.py` lists what is missing after a change.
- **History**: every reading for the last hour and one-minute averages for 24 hours, kept in
  `~/Library/Application Support/BluettiMonitor/history.json`.

Works fully with Bluetti models without BLE encryption (AC200PL, AC200M, AC300, AC500, EB3A, EP500
and others; register maps for all 29 models in [bluetti-bt-lib](https://pypi.org/project/bluetti-bt-lib/)
are included). Stations whose newer firmware encrypts Bluetooth (e.g. AC180, AC70, Elite 200 V2)
are read-only: the app shows their readings but has no output switches for them. The Elite 200 V2
(Bluetooth name `PR200V2…` or `E200V2…`) comes from unmerged bluetti-bt-lib pull requests and was
tested by a contributor on a real unit.
Unofficial, not affiliated with BLUETTI.

Requires macOS 14 (Sonoma) or later.

Development notes, protocol details, test checklist and current status: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Install

1. Download `BluettiMonitor-<version>.zip` from the
   [latest release](https://github.com/boglab33/bluetti-mac/releases/latest) and unzip it.
   The app runs on Apple silicon and Intel Macs.
2. Move **Bluetti Monitor.app** to `/Applications`.
3. Open it. The release is not signed with an Apple Developer ID yet, so macOS refuses to open
   it the first time ("Apple could not verify…"). Click *Done*, then open
   **System Settings → Privacy & Security**, scroll down to *"Bluetti Monitor" was blocked* and
   click **Open Anyway**. Or, in Terminal:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Bluetti Monitor.app"
   ```

4. Allow Bluetooth access when macOS asks. The app has no Dock icon, only the menu bar item.
   Turn on *Launch at login* in its settings if you want it to start with the Mac.

Close the BLUETTI phone app first: the station accepts only one Bluetooth connection at a time.

## Build and run

You need Xcode or the Command Line Tools (`xcode-select --install`).

```bash
scripts/build-app.sh
open "build/Bluetti Monitor.app"
```

On first start macOS asks for Bluetooth access; allow it. The app has no Dock icon, only the
menu bar item. Move the app to `/Applications` and turn on *Launch at login* in its settings.

The ad-hoc signed build runs on the Mac that built it. A build downloaded from elsewhere is
blocked by Gatekeeper unless it is signed with a Developer ID and notarized:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=notary scripts/build-app.sh
```

(`NOTARY_PROFILE` is a keychain profile created with `xcrun notarytool store-credentials`.)
For an unsigned build see step 3 of [Install](#install) (on macOS 15 and later, right-click →
*Open* no longer bypasses Gatekeeper). `UNIVERSAL=1` builds for Apple silicon and Intel; release
zips are built that way.

## How it works

```
Sources/BluettiCore/          Foundation only (except BluettiCrypto.swift); builds and tests on Linux too
  Protocol.swift              Modbus framing (CRC16), register grouping, field parsing
  Devices.swift               register maps, generated from bluetti-bt-lib (tools/gen_devices.py)
  ExtraDevices.swift          hand-written maps not yet in bluetti-bt-lib (Elite 200 V2)
  Encryption.swift            BLE key exchange and AES framing, ported from bluetti-bt-lib
  AESCBC.swift                AES-CBC in plain Swift
  BluettiCrypto.swift         MD5, ECDH and ECDSA P-256 (CryptoKit on macOS, swift-crypto on Linux)
  Station.swift               reading, time-to-full/empty estimate, formatting
  History.swift               history store for the chart
  Brands.swift                interface for other brands' drivers (StationDriver) and the registry
  EcoFlow*.swift, Anker*.swift, Fossibot*.swift, Allpowers*.swift, DJI*.swift, Jackery*.swift
                              other brands' protocols, each a state machine without I/O
  Secp160r1.swift             ECDH on secp160r1 (EcoFlow), not in CryptoKit
  Outages.swift               outage schedule: half-hour slots, outage periods, battery forecast
  OutageSources.swift         supported regions, schedule formats (YASNO, DTEK, Poltava, Mykolaiv)
Sources/BluettiMonitor/       the macOS app
  Bluetooth.swift             CoreBluetooth: scan, connect, GATT notify/write
  DriverLink.swift            GATT link for other brands, driven by their StationDriver
  EcoFlowAccount.swift        one-time EcoFlow sign-in to find the user ID
  StationMonitor.swift        polling loop, output switching
  AppModel.swift              settings, state, history file, login item
  MenuView.swift              menu bar window
  PowerFlowView.swift         animated power-flow diagram (Canvas)
  HistoryChartView.swift      history chart (Swift Charts)
  SettingsView.swift          settings window, EcoFlow sign-in and address lookup sheets
  ScheduleView.swift          outage tab: 24-hour ring or day strips and the day's outages
  OutageSchedule.swift        schedule downloads and queue lookup by address
  Photos.swift                optional product photo download
```

Each reading is three Modbus "read registers" requests over the station's GATT service `FF00`.
Encrypted stations first exchange keys with the app; after that every request and response is
AES-encrypted.
The station accepts **one BLE connection at a time**. With *Stay connected* on (the default), the
BLUETTI phone app cannot connect. Turn it off, or raise the interval, if you need the app.

macOS does not show Bluetooth MAC addresses to apps; the station is remembered by the identifier
CoreBluetooth assigns to it on this Mac.

Tests (protocol, parsing, estimate, history), on macOS or Linux:

```bash
swift test
```

Regenerate the register maps after upgrading bluetti-bt-lib:

```bash
python3 -m venv .venv && .venv/bin/pip install bluetti-bt-lib
.venv/bin/python tools/gen_devices.py
```

## License

GPL-2.0-or-later. The register maps come from bluetti-bt-lib (MIT, notice in `Devices.swift`).
The BLE encryption is ported from bluetti-bt-lib and bluetti_mqtt (both MIT, notices in
`Encryption.swift`).

Other brands' protocols are ported from reverse-engineering work by others (notices in each file):
EcoFlow from [ha-ef-ble](https://github.com/rabits/ha-ef-ble) (Apache-2.0) and
[ecoflow-bluetooth](https://github.com/arselzer/ecoflow-bluetooth) (MIT); Anker from
[SolixBLE](https://github.com/flip-dots/SolixBLE) and [anker-solix-ble](https://github.com/northmendo/anker-solix-ble) (MIT);
FOSSiBOT from [brightems_ble](https://github.com/aogden24-byte/brightems_ble) (MIT), checked against
[ESP-FBot](https://github.com/Ylianst/ESP-FBot); ALLPOWERS from
[home-assistant-allpowers-ble](https://github.com/dedalodaelus/home-assistant-allpowers-ble) and
[allpowers-ble](https://github.com/madninjaskillz/allpowers-ble) (MIT); DJI from
[ha-dji-power-ble](https://github.com/zuyan9/ha-dji-power-ble) (0BSD); Jackery from
[jackerymon](https://github.com/charlieh0tel/jackerymon) (MIT or Apache-2.0) and
[private_jack](https://github.com/porcupin26/private_jack) (MIT). Outage schedules: see the table above.
