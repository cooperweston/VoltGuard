<div align="center">
  <img src="docs/media/icon.png" width="128" height="128" alt="VoltGuard app icon">
  <h1>VoltGuard</h1>
  <p>Set a charge limit for your MacBook from the menu bar.</p>
  <p>
    <a href="https://github.com/cooperweston/VoltGuard/releases/latest"><img src="https://img.shields.io/badge/macOS-14.0%2B-0071E3?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+"></a>
    <img src="https://img.shields.io/badge/Mac-Apple%20silicon%20%2B%20Intel-555555?style=flat-square" alt="Apple silicon and Intel">
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-2ea44f?style=flat-square" alt="MIT License"></a>
  </p>
</div>

## Download

Open ** → About This Mac** and choose the installer that matches your MacBook. Requires macOS 14 Sonoma or later.

| About This Mac | Installer | Support |
| --- | --- | --- |
| **Chip** · Apple M-series | [Download for Apple silicon](https://github.com/cooperweston/VoltGuard/releases/latest/download/VoltGuard-Apple-Silicon.pkg) | Beta |
| **Processor** · Intel | [Download for Intel](https://github.com/cooperweston/VoltGuard/releases/latest/download/VoltGuard-Intel.pkg) | Stable |

These installers ship with **v1.3.1**. Releases follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html). See [CHANGELOG.md](CHANGELOG.md) and [all releases](https://github.com/cooperweston/VoltGuard/releases). The packages are unsigned, so macOS may require approval under **System Settings → Privacy & Security**.

<div align="center">
  <img src="docs/media/demo.gif" width="400" alt="VoltGuard menu bar popover demo">
</div>

## Features

- Set a daily charge limit or top up to 100% before a trip.
- Choose when charging resumes with Sailing Mode and pause charging when the battery gets warm.
- Manage **Schedules**, **Battery Calibration**, and **Forced Discharge** under **Settings → Advanced**.
- Check power use, battery health, and cycle count from the menu bar.

The menu bar popover stays focused on daily controls (charge limit slider, presets, **Pause**, and **Top Up**). Option-click the menu bar icon for inline hardware diagnostics. A background service keeps your limit active after you quit the app. On Intel, VoltGuard uses the SMC charge limit. On Apple silicon, available limits, discharge, and sleep behavior depend on firmware and macOS. Unsupported models provide read-only telemetry. See [Apple silicon compatibility and testing](docs/apple-silicon-testing.md) and [SECURITY.md](SECURITY.md).

## Hardware compatibility

| Platform / Model | Backend | Adapter Cutoff | Status |
| --- | --- | --- | --- |
| `MacBookPro16,1` (`x86_64`), macOS `26.6.2` (Build `25G83`) | `intelBCLM` (`BCLM`) | `CH0J` (`restrictedByOS`, manual unplug prompt) | Verified on hardware |
| Apple silicon (`arm64`, macOS 14–15) | `appleSiliconCH0B` (`CH0B`/`CH0C`) | `CH0I` / `CH0J` (firmware-dependent) | Beta (untested on hardware) |
| Apple silicon (`arm64`, macOS 26+) | `appleSiliconFirmware` (`bfF0`/`bfD0`/`bfE0`), `appleSiliconCHTE` (`CHTE`), or `appleSiliconPowerUI` (`PowerUI.framework`) | `CHIE` / `CH0I` / `CH0J` (firmware-dependent) | Beta (untested on hardware) |
| Unsupported Macs | `unsupported` | None | Read-only telemetry |

## Measured performance

Measured on `MacBookPro16,1` (`x86_64`, macOS `26.6.2`, Build `25G83`, Swift `6.3.2`, release builds):

- **Live `voltguardd` daemon** (34 min uptime): `0.0%` CPU, `5,068 KB` RSS (`2,280 KB` memory footprint), `46` idle wakeups.
- **IPC round-trip** (`2,000` iterations, `200` warmup, `2,111`-byte payload): `149.14 µs` mean (`134.26 µs` p50, `227.92 µs` p95, `387.36 µs` p99) over keep-alive Unix domain socket with `Foundation` `Codable`.

## Install from Terminal

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash
```

The script downloads the native release archive, verifies its SHA-256 checksum, and falls back to building from source if no archive is available. Pass `bash -s -- --version v1.3.1` to install a specific tag, or `bash -s -- --from-source` to build locally.

On Intel, turn off **Optimized Battery Charging** in **System Settings → Battery → Battery Health** so macOS does not override `BCLM`.

### Update and uninstall

Update from the menu bar banner, **Settings → General → Software Updates**, or `voltguard update`. Updates verify `SHA256SUMS.txt` and package signatures before installing. See [SECURITY.md](SECURITY.md) for verification details.

Uninstall restores charging defaults and removes the app, CLI, daemon, and launchd plists:

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash
```

Pass `bash -s -- --purge-config` to also remove `/Library/Application Support/VoltGuard` and `/var/log/voltguardd.log`. Local equivalent: `sudo ./scripts/uninstall.sh [--purge-config]`.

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
voltguard probe                                       # Show hardware capabilities
voltguard reset                                       # Restore charging defaults
voltguard version                                     # Print CLI version
```

<details>
<summary>Example <code>voltguard status</code> output on Intel</summary>

```text
VoltGuard Status (v1.3.1)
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

## FAQ

**Does the limit still work if I quit the menu bar app?**

Yes. The background service starts before login and continues running until you uninstall VoltGuard.

**Why is a control unavailable on my Mac?**

VoltGuard checks which controls your firmware and macOS allow. Run `voltguard probe` to see the available controls. If hardware discharge is unavailable, VoltGuard asks you to unplug instead.

## Developer guides

- [Intel hardware, architecture, and release builds](docs/development.md)
- [Apple silicon compatibility and testing](docs/apple-silicon-testing.md)
- [Security policy and vulnerability reporting](SECURITY.md)
- [Changelog](CHANGELOG.md)

## License

[MIT](LICENSE)
