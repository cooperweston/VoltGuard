<div align="center">
  <img src="docs/media/icon.png" width="128" height="128" alt="VoltGuard app icon">
  <h1>VoltGuard</h1>
  <p>Hardware battery charge limiter for Intel Macs.</p>
  <p>
    <a href="https://github.com/cooperweston/VoltGuard/releases/latest"><img src="https://img.shields.io/badge/macOS-14.0%2B-0071E3?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+"></a>
    <img src="https://img.shields.io/badge/Arch-Intel%20x86__64-555555?style=flat-square" alt="Intel x86_64">
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-2ea44f?style=flat-square" alt="MIT License"></a>
  </p>
</div>

<div align="center">
  <img src="docs/media/demo.gif" width="400" alt="VoltGuard menu bar popover demo">
</div>

<br>

VoltGuard stops your Intel MacBook from sitting at 100% battery when plugged in. It writes a charge cap directly to the Intel SMC `BCLM` key (default 80%). Once the battery hits that limit, your Mac runs on wall power while the battery rests at 0.0 W.

It ships as a native AppKit and SwiftUI menu bar app, a root `LaunchDaemon` that keeps enforcing your limit before login and after quitting the app, and a `voltguard` CLI with zero third-party runtime dependencies. Tested on Intel T2 models including `MacBookPro16,1`.

> **Apple Silicon (M1 to M4):** VoltGuard controls charging through the Intel SMC `BCLM` key. On Apple Silicon Macs, use [mhaeuser/Battery-Toolkit](https://github.com/mhaeuser/Battery-Toolkit).

## Install

Requires an Intel Mac (`x86_64`) on macOS 14.0 (Sonoma) or newer. Xcode Command Line Tools (`xcode-select --install`) are only needed when building from source.

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash
```

The installer downloads the latest prebuilt `VoltGuard-<version>-x86_64.tar.gz` from GitHub Releases, verifies its SHA-256 checksum against `SHA256SUMS.txt`, and installs `/usr/local/bin/voltguardd`, `/usr/local/bin/voltguard`, `/Applications/VoltGuard.app`, and the launchd plists. If no release archive is available yet, it clones and builds with Swift.

- Install a specific tag: `curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash -s -- --version v1.2.0`
- Always build from source: `curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash -s -- --from-source`
- Releases also include a `.pkg` installer. Because CI builds are ad-hoc signed, Gatekeeper flags browser-downloaded `.pkg` files by default. Use the command above or allow the `.pkg` in **System Settings -> Privacy & Security**.

Turn off **Optimized Battery Charging** in **System Settings -> Battery -> Battery Health** so macOS does not fight `BCLM`.

### Update and uninstall

Run `voltguard update` to install the latest verified release in place (`--check`, `--from-source`, and `--force` are also supported). The menu bar app can also check GitHub Releases every 6 hours under **Settings -> General -> Software Updates** with no telemetry sent.

Uninstall restores and readback-verifies Apple SMC defaults (`BCLM = 100`, `CH0J = 0`) and removes all binaries, the app bundle, Login Items, and launchd plists:

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash
```

Add `--purge-config` after `bash -s --` to also delete `/Library/Application Support/VoltGuard` and `/var/log/voltguardd.log`. Local equivalent: `sudo ./scripts/uninstall.sh [--purge-config]`.

## Features

- **Hardware charge limit (`20%` to `100%`):** Writes to SMC `BCLM` with readback verification and runs on AC power once reached. Applies a default `-3%` Intel T2 offset (`80%` UI maps to `BCLM = 77`, configurable `0%` to `5%`).
- **Pause and Top Up:** **Pause** holds charging at the current level on wall power. **Top Up** temporarily charges to 100% and reverts automatically when unplugged or after a timer (`0` to `720` min, default `120` min).
- **Charge window (Sailing Mode):** Stops at the upper limit and resumes at `20%` to `95%` (or a `5%` to `80%` width in `5%` steps) to avoid micro-cycles. Persists across sleep and wake.
- **Heat protection:** Reads SMC thermistors (`TB0T`, `TB1T`, `TB2T`). Defaults to pausing at `40 °C` or higher and resuming at `36 °C` or lower.
- **Weekly schedules:** Automate charge limits, Top Up, Charge window toggles, and calibration runs by weekday and time. Deduplicates runs and catches up on wake for limit and Charge window changes without starting calibration retroactively.
- **Calibration and discharge:** 6-step calibration (`100% -> Hold -> 15% -> Hold -> 100% -> Hold -> Restore`) with `15`, `30`, or `60` minute holds and an `8%` emergency abort. Discharge probes `CH0J` at startup and falls back to guided unplug prompts when macOS restricts `CH0J`.
- **Native menu bar and telemetry:** Mode-aware template icon with optional monospaced percentage and wattage (`Auto`, `Battery power`, `Adapter input`, or `System load`). Left-click opens the popover, Option + left-click shows inline SMC diagnostics, and right-click opens quick presets. Reports `PDTR`, `PSTR`, `B0AP`, `BC1V` to `BC3V`, health, cycles, and estimated cycles saved, with read-only IOKit fallback if the daemon is offline.

## Screenshots

<p align="center">
  <img src="docs/media/battery-details.png" width="420" alt="VoltGuard Battery Details window">
  <img src="docs/media/schedules.png" width="420" alt="VoltGuard Schedules window">
</p>

## CLI

```bash
voltguard status [--json]                             # Live telemetry, mode, and SMC keys (falls back locally if offline)
voltguard limit <20-100>                              # Set displayed charge limit (for example: voltguard limit 80)
voltguard pause [on|off]                              # Hold charging on wall power
voltguard topup [on|off]                              # Temporarily charge to 100%
voltguard sail [on|off] [--resume <20-95> | --diff <5-80>]
                                                      # Configure Charge window threshold or width
voltguard heat [on|off] [--max <C>] [--resume <C>]    # Configure Heat protection thresholds
voltguard discharge <15-95 | off>                     # Set discharge target or stop discharging
voltguard calibrate start [--hold <sec>]              # Start 6-step calibration (default hold: 1800s)
voltguard calibrate stop                              # Stop calibration and restore limit
voltguard update [--check] [--from-source] [--force]  # Check for or install the latest release
voltguard probe                                       # Probe SMC hardware and CH0J capability
voltguard reset                                       # Restore and verify Apple defaults (BCLM=100, CH0J=0)
voltguard version                                     # Print CLI version
```

<details>
<summary>Example <code>voltguard status</code> output</summary>

```text
VoltGuard Status (v1.2.0)
============================================================
  Daemon         : Online (PID 4120, uptime 5h 7m)
  Operating Mode : Running on Power Adapter
  Status Note    : Holding at 80% on wall power (BCLM 77).
------------------------------------------------------------
  Charge         : UI 80% | Raw 77% (6051 / 7858 mAh)
  Power Source   : AC Adapter, Not Charging (Wall Power)
  Power Flow     : Adapter 34.2W / 94W rated (96W USB-C Power Adapter)
                   System 34.2W | Battery +0.0W (12.18V, +0mA)
  Temperature    : 32.8 °C
  Cell Voltages  : [4061mV, 4059mV, 4062mV] (delta 3mV)
  Battery Health : 89.4% (7858 / 8790 mAh design) | Cycles: 214 / 1000
------------------------------------------------------------
  Charge Limit   : 80% (offset -3 -> target BCLM 77, SMC BCLM 77)
  CH0J Support   : restrictedByOS | State: Off
  Features       : Sailing (resume 75%, armed) | Heat Protection (>=40°C / resume <=36°C, armed) | Schedules (3/3 enabled)
```

</details>

## Hardware notes

- **Why `80%` writes `BCLM = 77`:** Intel T2 MacBooks display a smoothed UI percentage roughly 2% to 3% higher than the raw SMC gauge. Adjust the offset (`0%` to `5%`) in **Settings -> Advanced -> Hardware offset** if your battery settles above or below your target.
- **`CH0J Support: restrictedByOS`:** Recent macOS releases restrict `CH0J` (hardware AC cutoff) writes to Apple-private entitlements. Charge limiting, wall-power bypass, Pause, Charge window, Heat protection, Top Up, and Schedules all work via `BCLM`. Discharge and calibration step 3 prompt you to unplug and notify you at target.
- **Manual reset:** If `voltguardd` is stopped, run `sudo /usr/local/bin/voltguardd --reset` to restore and verify `BCLM = 100` and `CH0J = 0`. Heavy loads that exceed your adapter wattage can still draw brief supplemental power from the battery while holding.

<details>
<summary>Architecture, safety invariants, and installed paths</summary>

```text
┌─────────────────────────────┐      ┌──────────────────────────────┐
│    VoltGuardApp (AppKit +   │      │       voltguard (CLI)        │
│    SwiftUI)                 │      │   /usr/local/bin/voltguard   │
│  /Applications/VoltGuard.app│      └──────────────┬───────────────┘
└──────────────┬──────────────┘                     │
               │   mmap SeqLock (/var/run/voltguard.shm) + Darwin notify
               │   + Persistent Unix Socket + FastJSON (kqueue, getpeereid)
               └──────────▶ /var/run/voltguard.sock ◀┘
                                       │
                        ┌──────────────▼──────────────┐
                        │      voltguardd (root)      │
                        │  LaunchDaemon (adaptive     │
                        │  timer + IOPS plug events + │
                        │  PowerWatcher sleep/wake)   │
                        └──────────────┬──────────────┘
                                       │
                     ┌─────────────────▼─────────────────┐
                     │           VoltGuardCore           │
                     │  SMCClient (80B x86_64 struct)    │
                     │  BatteryReader (IOKit + SMC)      │
                     │  BatteryController (state loop)   │
                     │  VoltGuardCodec (FastJSON)        │
                     └─────────────────┬─────────────────┘
                                       │
             AppleSMC (BCLM, CH0J, TB0T-2, PDTR/PSTR/B0AP, BC1V-3)
                           + IOKit AppleSmartBattery
```

Safety and security checks:

- `SMCKeyData_t` in [`SMCClient.swift`](Sources/VoltGuardCore/SMCClient.swift) is checked at runtime (`precondition`) and in tests to stay 80 bytes on `x86_64` macOS, and every `IOConnectCallStructMethod` call checks the output struct size.
- Every `BCLM` write and `CH0J` clear or reset is readback-verified against SMC hardware. `voltguardd` tracks observed `CH0J` state separately from write capability and recovers leftover or ambiguous cutoffs on startup and retries.
- `PowerWatcher` (`IORegisterForSystemPower` and `IOPSNotificationCreateRunLoopSource`) starts before `CH0J` is allowed. `CH0J` is cleared and verified before sleep, before stopping `PowerWatcher` on shutdown, on heat protection, and on low-battery calibration abort. `BCLM` is re-applied on wake, and config and runtime state flush synchronously before sleep.
- Missing or zero sensor readings never advance calibration, finish discharge, or release heat, pause, or Charge window holds. Heat protection requires a fresh valid temperature reading before resuming.
- `/var/run/voltguard.shm` enforces single-writer ownership via `flock(LOCK_EX | LOCK_NB)`. `FastJSON` rejects malformed UTF-8 and unescaped control characters. `/var/run/voltguard.sock` restricts mutating commands via `getpeereid` to `root`, the active `/dev/console` user, or members of the `admin` group (`gid 80`).

| Component | Path | Purpose |
|---|---|---|
| Daemon binary | `/usr/local/bin/voltguardd` | Root SMC controller and kqueue IPC server |
| CLI binary | `/usr/local/bin/voltguard` | Terminal control and JSON telemetry client |
| Menu bar app | `/Applications/VoltGuard.app` | Native status bar UI and Settings window |
| LaunchDaemon | `/Library/LaunchDaemons/com.voltguard.daemon.plist` | Boot-time daemon lifecycle (`RunAtLoad`, `KeepAlive`) |
| LaunchAgent | `~/Library/LaunchAgents/com.voltguard.app.plist` | Login launch on fresh installs (migrates to `SMAppService` in Settings) |
| IPC socket | `/var/run/voltguard.sock` | Keep-alive Unix domain socket |
| Shared memory snapshot | `/var/run/voltguard.shm` | Lock-free `mmap` SeqLock telemetry page |
| Configuration | `/Library/Application Support/VoltGuard/config.json` | Saved settings and schedules (corrupt files back up automatically) |
| Runtime state | `/Library/Application Support/VoltGuard/runtime-state.json` | Saved latches, calibration outcome, and schedule deduplication |
| Daemon log | `/var/log/voltguardd.log` | Daemon stdout and stderr logs |

</details>

<details>
<summary>Build from source and development</summary>

```bash
git clone https://github.com/cooperweston/VoltGuard.git
cd VoltGuard
swift test
sudo ./scripts/install.sh

# Reinstall already-built .build/release binaries
sudo ./scripts/install.sh --skip-build

# Build release binaries with Swift 6 strict concurrency
swift build -c release

# Package x86_64 release artifacts (.tar.gz, .pkg, SHA256SUMS.txt) into dist/
./scripts/package-release.sh

# Regenerate Resources/VoltGuard.icns from vector source
swift scripts/generate-icon.swift Resources/VoltGuard.icns

# Convert a live Cmd+Shift+5 screen recording (.mov) into docs/media/demo.gif (requires ffmpeg)
./scripts/mov-to-gif.sh /path/to/recording.mov docs/media/demo.gif 420
```

Set `VOLTGUARD_CODESIGN_IDENTITY="Developer ID Application: ..."` and `VOLTGUARD_INSTALLER_IDENTITY="Developer ID Installer: ..."` to sign builds with your own certificates instead of ad-hoc signing. Pushing a version tag (`vX.Y.Z`) matching `VoltGuardPaths.version` in [`Models.swift`](Sources/VoltGuardCore/Models.swift) triggers [`.github/workflows/release.yml`](.github/workflows/release.yml) on `macos-15-intel`.

</details>

## License

[MIT](LICENSE)
