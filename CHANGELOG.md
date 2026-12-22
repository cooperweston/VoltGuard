# Changelog

All notable changes to VoltGuard are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.0] - 2026-12-22

### Added
- **Zero-Syscall Shared Memory Snapshot (`mmap` SeqLock) & Darwin Push Notifications:** Added `CVoltGuardAtomics` and `SharedMemorySnapshot` (`/var/run/voltguard.shm`) so `voltguardd` publishes lock-free telemetry snapshots and posts deduplicated `com.voltguard.statusChanged` Darwin notifications on state transitions. `VoltGuardApp` seeds immediately from shared memory on launch and receives instant push updates without idle socket polling; `voltguard status` uses the same fast path when a fresh full-SMC snapshot is available.
- **Native macOS 26 Liquid Glass Popover:** Upgraded `AppearanceAwarePopoverContainer` to use `NSGlassEffectView` on macOS 26+ with automatic fallback to `NSVisualEffectView(.popover)` on macOS 14–15 and full Reduce Transparency support, paired with higher-contrast semantic label/badge tones (`VoltGuardColors.secondaryText`, `mutedText`, and tuned Light Mode amber/red).
- **Lifetime Battery Savings Tracking:** Added cumulative `estimatedCyclesSaved`, `protectedHoursOnAC`, and `savingsTrackingSince` tracking in `BatteryController` / `ControllerRuntimeState` (persisted across restarts and surfaced under **Settings → Advanced → About VoltGuard → Lifetime Stats**).
- **Full Zero-Reflection `FastJSON` Command Coverage:** Added hand-written `FastJSON` encoders and decoders for `patchConfig`, `upsertSchedule`, `toggleSchedule`, `deleteSchedule`, and standalone `DaemonStatus` payloads (including the new lifetime savings fields).

### Changed
- **Adaptive Event-Driven Daemon Control Loop:** Replaced the fixed 3-second daemon timer with an adaptive deadline timer (up to 30 s steady state, 60 s during sleep, 3 s during active calibration/discharge/heat/charging top-up, and exact wakeups at enabled schedule boundaries) while preserving instant `IOPSNotification` plug/unplug reactions.
- **Lower IOKit & SMC Overhead:** Cached `BatteryData` across unchanged lightweight control-loop ticks, skipped unneeded `TimeRemaining`/`CellVoltage`/`PowerTelemetryData` reads during background ticks, skipped SMC `PDTR` reads when unplugged, and gated background SMC thermistor polling on proximity to the heat threshold (within 4 °C), active heat pause, missing IOKit temperature, or 60-second BCLM verification ticks.
- **Faster Schedule Catch-Up & IPC Authorization:** Reduced wake schedule catch-up from minute-by-minute scanning to O(schedules) across spanned local calendar days, cached root/admin membership per IPC connection on accept, and coalesced config/runtime-state disk writes with a 50 ms debounce.
- **UI Rendering & Menu Bar Efficiency:** Isolated `HeaderDisplayModel` observers in `PopoverContentView` and `SettingsWindowView` so 0.1 W power ticks no longer re-evaluate control surfaces or `NavigationSplitView`, cached rendered menu bar template icons, diffed `NSStatusBarButton` updates, and replaced per-call ICU `MeasurementFormatter` allocations in `VoltGuardFormatters.temperature`.
- **Uninstaller Cleanup:** Updated `scripts/uninstall.sh` to remove `/var/run/voltguard.shm`.

### Fixed
- Fixed `SharedMemoryReader` to automatically remap `/var/run/voltguard.shm` onto a new inode after a clean daemon restart instead of staying pinned to the unlinked previous mapping.
- Hardened `/var/run/voltguard.shm` creation (`O_NOFOLLOW` + `fstat` ownership/link/mode checks) before modifying permissions or truncating.
- Fixed schedule wake catch-up across DST spring-forward and fall-back transitions (including repeated local-minute wakes).
- Preserved fresh SMC power, cell voltage, and time-remaining telemetry across periodic control-loop ticks rather than clearing client power caches prematurely.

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
