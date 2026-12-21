# Changelog

All notable changes to VoltGuard are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.0] - 2026-12-21

### Added
- **Native AppKit Menu Bar & Floating Popover Architecture:** Replaced `MenuBarExtra` with a native `NSStatusItem` + borderless vibrancy popover (`VoltGuardPanel`), dynamic content sizing, single-instance reopen guard, `Option + Left-Click` inline SMC diagnostics, and a right-click quick-action `NSMenu`.
- **Dedicated macOS Settings & Battery Details Window (`⌘,`):** Multi-pane native `NavigationSplitView` (`General`, `Charging`, `Schedules`, `Battery Details`, `Maintenance`, `Advanced`) using grouped `Form` and `LabeledContent`.
- **Custom Vector App Icon (`Resources/VoltGuard.icns`):** Added `scripts/generate-icon.swift` to generate an Apple HIG–aligned squircle icon with an 80% limit indicator, automatically bundled by `scripts/install.sh`.
- **macOS User Notifications (`NotificationManager`):** Actionable notifications for discharge completion, manual unplug/reconnect prompts, calibration completion/abort, heat protection pause/resume, and Top Up completion (safely gated for `.app` bundle execution).
- **Explicit Charge Window (Sailing) Resume Threshold:** Support for setting an explicit resume-charging percentage (`20%–95%`) via the UI or `voltguard sail --resume <20-95>` in addition to `--diff <5-80>`.
- **Top Up Auto-Revert Timer:** Configurable wall-power timeout (`0–720 min`, default `120 min`) to automatically restore your normal charge limit after sitting at 100%, with automatic sleep-assertion release when full or unplugged.
- **Zero-Reflection `FastJSON` IPC Codec (`VoltGuardCodec`):** High-performance UTF-8 JSON encoder/decoder with pre-encoded static command frames, fast ISO-8601 UTC date handling, and Foundation `JSONDecoder` fallback.
- **Non-Blocking Keep-Alive IPC Server & Peer Authorization:** Rebuilt `IPCServer` on kqueue `DispatchSourceRead`/`DispatchSourceWrite` with persistent client connections (`VoltGuardIPCConnection`), atomic `ConfigPatch` + schedule CRUD commands, and `getpeereid` authorization (`root`, active `/dev/console` user, or `admin` group) for mutating commands.
- **Runtime State Persistence & Hardware Verification:** Persisted `runtime-state.json` (sailing/heat latches, calibration outcome, schedule deduplication) and added mandatory SMC readback verification for `BCLM` writes, `CH0J` clears, and `--reset`.
- **Login Item Support (`SMAppService`):** Native Login Items management in General Settings with automatic migration from legacy LaunchAgents and `--unregister-login-item` cleanup in `scripts/uninstall.sh`.
- **Expanded Unit Test Suite:** Grew `VoltGuardCoreTests` to 28 tests covering `FastJSON`, invalid telemetry guards, sleep inhibition, Top Up auto-revert, calibration hold pausing & emergency abort, schedule wake catch-up, and sailing resume stepping.

### Changed
- **Adaptive Power-Efficient Polling & IOKit Wakeups:** Added `IOPSNotificationCreateRunLoopSource` instant plug/unplug events in both `voltguardd` and `VoltGuardApp`, SMC key metadata caching, selective CoreFoundation property extraction in `BatteryReader`, lightweight `.getMenuBarStatus` / `.getMenuBarPowerStatus` polls, and split observable view models to minimize idle CPU/energy usage.
- **Calibration Safety & UX:** Added pauseable hold accumulation across disconnects, reconnect prompts (`needsManualPlugIn`), emergency low-battery abort (`≤ 8%` unplugged), and confirmation dialogs before cancelling active calibration.
- **Schedule Engine Reliability:** Added per-schedule occurrence deduplication, 24-hour wake catch-up (excluding calibration and capping Top Up catch-up to 2 hours), and automatic sailing unlatch when a schedule raises the charge limit.
- **Installer & Uninstaller Hardening:** `scripts/install.sh` embeds dynamic version/build metadata and icon resources, preserves existing Login Item opt-outs on reinstall, and honors `VOLTGUARD_CODESIGN_IDENTITY`; `scripts/uninstall.sh` verifies SMC reset readback and retains `voltguardd` if hardware reset cannot be confirmed.

### Fixed
- Fixed IPC socket file descriptor leaks and kqueue EOF busy-loop / write-source teardown races on client disconnect.
- Fixed false `CH0J` reset failures when `AppleSMC.kext` permits `GetKeyInfo` / readback `0` while restricting `CH0J` writes (`notPrivileged`).
- Fixed unsigned 64-bit two's-complement `Amperage` decoding in `BatteryReader` so negative discharge current never reads as `0 mA`.
- Fixed periodic `.controlLoop` ticks overwriting SMC power telemetry without invalidating power/full cache TTLs.
- Fixed sleep and invalid-telemetry paths to preserve active Sailing Mode lower-bound `BCLM` inhibition and flush runtime state synchronously before sleep.
- Fixed `VoltGuardViewModel` polling task retain cycle, rapid Heat Protection stepper revision conflicts, synchronous `launchctl` blocking on `@MainActor`, unauthorized notification errors, Top Up 99%↔100% notification oscillation, and Light Mode contrast on active green controls.

## [1.0.0] - 2026-12-21

### Added
- Initial public release of VoltGuard for Intel Macs (`x86_64`, macOS 14.0+): `VoltGuardCore`, `voltguardd` LaunchDaemon, `voltguard` CLI, SwiftUI menu bar app, one-line remote installer/uninstaller, Charge Limiter (`BCLM`) with Intel T2 offset, Pause Charging, Sailing Mode, Top Up, Heat Protection, 6-step Calibration, Forced Discharge (`CH0J` probe), Schedules, and live SMC/IOKit telemetry.
