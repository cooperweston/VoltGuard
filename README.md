# VoltGuard

[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-0071E3?logo=apple&logoColor=white)](https://github.com/cooperweston/VoltGuard)
[![Architecture: Intel x86_64](https://img.shields.io/badge/Arch-Intel%20x86__64-555555)](https://github.com/cooperweston/VoltGuard)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-2ea44f)](LICENSE)

**VoltGuard** is a native macOS battery charge limiter, power flow monitor, and battery health manager built specifically for **Intel Macs** (including T2 models such as `MacBookPro16,1`). It combines a root `LaunchDaemon`, a scriptable CLI, and a native AppKit/SwiftUI menu bar app with zero third-party runtime dependencies.

> **Using Apple Silicon (M1–M4)?** VoltGuard controls charging through the Intel SMC `BCLM` hardware key. For Apple Silicon Macs, see [mhaeuser/Battery-Toolkit](https://github.com/mhaeuser/Battery-Toolkit).

---

## Installation

### Requirements
- Intel Mac (`x86_64`) running **macOS 14.0 (Sonoma)** or newer
- **Only when building from source:** Xcode Command Line Tools (`xcode-select --install`)

### One-Line Install (Recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash
```

The installer checks GitHub Releases for the latest prebuilt `x86_64` archive (`VoltGuard-<version>-x86_64.tar.gz`), verifies its SHA-256 checksum against `SHA256SUMS.txt`, and installs without compiling (falling back to cloning and building with Swift if no prebuilt release is published yet).

Optional flags:

```bash
# Install a specific release tag
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash -s -- --version v1.2.0

# Always clone and compile from source instead of downloading prebuilt binaries
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash -s -- --from-source
```

What gets installed:
1. `/usr/local/bin/voltguardd` — privileged background daemon (`root:wheel`, `0755`)
2. `/usr/local/bin/voltguard` — command-line interface (`root:wheel`, `0755`)
3. `/Applications/VoltGuard.app` — signed native menu bar application (`LSUIElement = true`)
4. `/Library/LaunchDaemons/com.voltguard.daemon.plist` — starts at boot (pre-login) and enforces your configured charge limit immediately (default: **80% UI / `BCLM = 77`**)
5. `~/Library/LaunchAgents/com.voltguard.app.plist` — launches the menu bar app at login on fresh installs (existing Login Item / `SMAppService` preferences are preserved on reinstall)

> **GitHub Release `.pkg` & `.tar.gz` downloads:** Tagged releases also publish a native macOS installer (`VoltGuard-<version>-x86_64.pkg`), tarball (`VoltGuard-<version>-x86_64.tar.gz`), and `SHA256SUMS.txt`. Because CI-built releases are ad-hoc signed unless built with an Apple Developer ID certificate, macOS Gatekeeper flags browser-downloaded `.pkg` installers under default settings (use the one-line installer above for quarantine-free setup, or allow the `.pkg` in **System Settings → Privacy & Security**).

> **Custom code signing:** Set `VOLTGUARD_CODESIGN_IDENTITY="Developer ID Application: ..."` (and `VOLTGUARD_INSTALLER_IDENTITY="Developer ID Installer: ..."` when packaging `.pkg` releases) to sign binaries and installers with your own certificate instead of ad-hoc signing (`-`).

### Updating

- **CLI:** Run `voltguard update` to install the latest verified GitHub Release in place (`voltguard update --check` checks without installing; `--from-source` and `--force` are also supported).
- **Menu Bar App:** VoltGuard checks GitHub Releases every 6 hours when **Automatically check for updates** is enabled in **Settings → General → Software Updates**, showing a dismissible banner in the popover and a **Check Now** control with links to the release page. No telemetry or device identifiers are sent.

### Build & Install from Source

```bash
git clone https://github.com/cooperweston/VoltGuard.git
cd VoltGuard
swift test
sudo ./scripts/install.sh
```

To reinstall after modifying binaries that are already built in `.build/release`:

```bash
sudo ./scripts/install.sh --skip-build
```

### Uninstall

Stops the app and daemon, unregisters Login Items, **restores and readback-verifies stock Apple SMC defaults (`BCLM = 100`, `CH0J = 0`)**, and removes all installed binaries, app bundle, and launchd plists:

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash
```

To also remove saved configuration, runtime state, and daemon logs (`/Library/Application Support/VoltGuard` and `/var/log/voltguardd.log`):

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash -s -- --purge-config
```

Local uninstaller equivalent: `sudo ./scripts/uninstall.sh [--purge-config]`.

---

## Features

### Native macOS Menu Bar & Settings App
- **Template Vector Menu Bar Icon:** Dynamically renders your battery charge level, charge-limit notch, and operating-mode badge cleanly in Light Mode, Dark Mode, and Increase Contrast — with optional monospaced percentage and live wattage (`Auto`, `Battery power`, `Adapter input`, or `System load`).
- **Control Center–Style Popover (Left-Click):** Compact Liquid Glass (`NSGlassEffectView` on macOS 26+) / vibrancy popover with live Adapter / System / Battery power flow, Charge Limit slider & presets, Pause / Top Up / Discharge quick actions, progressive disclosure controls for Charge Window and Heat Protection, and contextual calibration/thermal banners.
- **Inline SMC Diagnostics (`Option` + Left-Click):** Reveals live hardware telemetry (`BCLM` target vs. SMC readback, `CH0J` capability, thermistors, cell delta, daemon uptime/PID) directly inside the popover.
- **Quick Context Menu (Right-Click / `Ctrl`-Click):** Instant charge-limit presets, Pause/Resume, Top Up, Battery Details, Schedules, Settings, and Quit.
- **Dedicated Settings & Battery Details Window (`⌘,`):** Multi-pane native macOS settings window (`General`, `Charging`, `Schedules`, `Battery Details`, `Maintenance`, `Advanced`) with `SMAppService` Launch at Login, opt-in automatic GitHub Release update checks, and macOS User Notifications for calibration prompts, discharge completion, thermal protection, and Top Up completion.

### Battery & Power Management
| Feature | Description |
|---|---|
| **Hardware Charge Limiter + Intel T2 Offset** | Writes the charge cap (`20%–100%`) directly to the SMC `BCLM` key with readback verification and runs your Mac directly off wall power once the limit is reached. Default `-3%` offset maps `80%` macOS UI → `BCLM = 77` (configurable `0%–5%`). |
| **Wall-Power Bypass (Pause Charging)** | Immediately holds charging at your current battery level so your Mac runs purely on AC adapter power until resumed. |
| **Charge Window (Sailing Mode)** | Halts charging at the upper limit and lets charge drift down to a configurable resume threshold (`20%–95%` explicit resume level or `5%–80%` window width in `5%` increments) before recharging, avoiding continuous micro-cycles. Preserved across sleep/wake. |
| **Top Up to 100%** | One-click temporary full charge for travel; clears automatically when full and unplugged, after a configurable wall-power auto-revert timer (`0–720 min`, default `120 min`), or when canceled. |
| **Heat Protection** | Monitors SMC battery thermistors (`TB0T`, `TB1T`, `TB2T`) with configurable hysteresis (default: pause at `≥ 40°C`, resume at `≤ 36°C`). Preserves charge inhibition across sleep and transient sensor dropouts. |
| **6-Step Calibration Mode** | Guided `100% → Hold → 15% → Hold → 100% → Hold → Restore` workflow with configurable hold duration (`15`, `30`, or `60` min), pauseable hold timers across disconnects, unplug/reconnect alerts, and an `8%` emergency low-battery safety abort. |
| **Forced / Guided Discharge** | Probes `CH0J` (AC adapter cutoff) as `root` on startup. Uses hardware discharge if permitted by macOS, or guides you to unplug with completion notifications if `AppleSMC.kext` restricts `CH0J`. |
| **Weekly Schedules** | Weekday/time automation for **Set Charge Limit**, **Top Up to 100%**, **Start Calibration**, and **Enable/Disable Charge Window**, with per-schedule occurrence deduplication and safe wake catch-up (calibration is never retroactively started after sleep). |
| **Live Hardware Telemetry & Lifetime Stats** | Real-time Adapter / System / Battery wattage (`PDTR`, `PSTR`, `B0AP`), 3-cell voltages & pack imbalance delta (`BC1V`–`BC3V`), battery thermistors, health (`MaxCapacity / DesignCapacity`), cycle count, and cumulative estimated battery cycles saved / protected AC hours — with local IOKit read-only fallback if the daemon is stopped. |

---

## Architecture & Safety Design

```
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
             AppleSMC (BCLM, CH0J, TB0T–2, PDTR/PSTR/B0AP, BC1V–3)
                           + IOKit AppleSmartBattery
```

### Hardware Safety & Security Invariants
- **Strict SMC ABI & Output Validation:** `SMCKeyData_t` in [`SMCClient.swift`](Sources/VoltGuardCore/SMCClient.swift) is verified at runtime (`precondition`) and in unit tests to remain **exactly 80 bytes** on `x86_64` macOS, and every `IOConnectCallStructMethod` call validates the returned output struct size.
- **Readback Verification & `CH0J` Recovery:** Every `BCLM` write and `CH0J` clear/reset is verified against hardware SMC readback before reporting success. `voltguardd` tracks observed `CH0J` hardware state separately from write capability and automatically recovers leftover or ambiguous `CH0J` cutoffs on startup and during retries.
- **Sleep, Wake & Shutdown Safety:** `PowerWatcher` (`IORegisterForSystemPower` + `IOPSNotificationCreateRunLoopSource`) initializes before `CH0J` is ever permitted; `CH0J` is always cleared and verified before sleep, before stopping `PowerWatcher` during daemon shutdown, on heat protection, and on low-battery calibration abort. `BCLM` is re-asserted immediately on wake, and config/runtime state is flushed synchronously prior to sleep with failed snapshots retained for retry.
- **Invalid Telemetry & Thermal Guard:** Transient missing/zero sensor readings never advance calibration, finish discharge, or clear active heat/pause/sailing charge inhibition, and Heat Protection requires a fresh valid temperature reading before releasing.
- **IPC & Shared-Memory Hardening:** `/var/run/voltguard.shm` enforces single-writer daemon ownership via `flock(LOCK_EX | LOCK_NB)`, `FastJSON` rejects malformed UTF-8 and unescaped control characters, and `/var/run/voltguard.sock` restricts mutating commands via `getpeereid` to `root`, the active `/dev/console` desktop user, or members of the macOS `admin` group (`gid 80`).

---

## CLI Reference

```bash
voltguard status [--json]                             # Live telemetry, power flow, mode, and SMC keys (falls back locally if daemon is offline)
voltguard limit <20-100>                              # Set displayed charge limit (e.g. voltguard limit 80)
voltguard pause [on|off]                              # Pause charging now and run on wall power
voltguard topup [on|off]                              # Temporarily charge to 100%
voltguard sail [on|off] [--resume <20-95> | --diff <5-80>]
                                                      # Configure Charge Window (Sailing Mode) resume threshold or width
voltguard heat [on|off] [--max <C>] [--resume <C>]    # Configure Heat Protection thresholds
voltguard discharge <15-95 | off>                     # Set discharge target or stop discharging
voltguard calibrate start [--hold <sec>]              # Start 6-step calibration (default hold: 1800s)
voltguard calibrate stop                              # Stop active calibration and restore charge limit
voltguard update [--check] [--from-source] [--force]  # Check for or install the latest GitHub Release
voltguard probe                                       # Probe SMC hardware and CH0J capability
voltguard reset                                       # Restore and verify Apple SMC defaults (BCLM=100, CH0J=0)
voltguard version                                     # Print CLI version
voltguard help                                        # Print command usage
```

---

## Installed Paths & Configuration

| Component | Path | Purpose |
|---|---|---|
| Daemon binary | `/usr/local/bin/voltguardd` | Root SMC controller & kqueue IPC server |
| CLI binary | `/usr/local/bin/voltguard` | Terminal control & JSON telemetry client |
| Menu bar app | `/Applications/VoltGuard.app` | Native macOS status bar UI & Settings window |
| LaunchDaemon | `/Library/LaunchDaemons/com.voltguard.daemon.plist` | Boot-time daemon lifecycle (`RunAtLoad`, `KeepAlive`) |
| LaunchAgent | `~/Library/LaunchAgents/com.voltguard.app.plist` | Login launch on fresh installs (migrates cleanly to `SMAppService` when toggled in Settings) |
| IPC socket | `/var/run/voltguard.sock` | Keep-alive Unix domain socket |
| Shared memory snapshot | `/var/run/voltguard.shm` | Lock-free `mmap` SeqLock telemetry page |
| Configuration | `/Library/Application Support/VoltGuard/config.json` | Persisted user settings & schedules (corrupt files are backed up automatically) |
| Runtime state | `/Library/Application Support/VoltGuard/runtime-state.json` | Persisted sailing/heat latches, calibration outcome, and schedule deduplication state |
| Daemon log | `/var/log/voltguardd.log` | Daemon stdout/stderr logs |

---

## Troubleshooting & Hardware Notes

- **Disable macOS Optimized Battery Charging:** Turn off *Optimized Battery Charging* in **System Settings → Battery → Battery Health** so macOS does not conflict with VoltGuard's hardware `BCLM` limit.
- **Why does `80%` write `BCLM = 77`?** On Intel T2 MacBooks, macOS displays a smoothed UI battery percentage (`UISoc`) roughly 2–3% above the raw SMC gauge threshold. Adjust this offset (`0%–5%`) in **Settings → Advanced → Hardware Offset** if your model settles slightly above or below your target.
- **`CH0J Support: restrictedByOS`:** Modern macOS versions restrict `CH0J` (hardware AC cutoff) writes to Apple-private entitlements inside `AppleSMC.kext`. VoltGuard detects this cleanly — **Charge Limiting, Wall-Power Bypass, Pause Charging, Charge Window (Sailing), Heat Protection, Top Up, and Schedules all work natively via `BCLM`**, while Discharge and Calibration Step 3 prompt you to unplug and notify you when ready.
- **Heavy load on an under-wattage adapter:** Even while bypassed on wall power, if instantaneous system draw briefly exceeds the adapter's rated output, Apple power hardware will momentarily draw supplemental power from the battery.
- **Manual SMC reset (if daemon is stopped):** Run `sudo /usr/local/bin/voltguardd --reset` to restore and verify `BCLM = 100` and `CH0J = 0` directly.

---

## Development

```bash
# Run unit test suite (no sudo required)
swift test

# Build release binaries with Swift 6 strict concurrency
swift build -c release

# Package x86_64 release artifacts (.tar.gz, .pkg, SHA256SUMS.txt) into dist/
./scripts/package-release.sh

# Regenerate Resources/VoltGuard.icns from vector source
swift scripts/generate-icon.swift Resources/VoltGuard.icns
```

Pushing a version tag (`vX.Y.Z`) that matches `VoltGuardPaths.version` in [`Models.swift`](Sources/VoltGuardCore/Models.swift) triggers [`.github/workflows/release.yml`](.github/workflows/release.yml) on `macos-15-intel` to test, build, verify, and publish the GitHub Release automatically.

## License

Released under the [MIT License](LICENSE).
