# Changelog

All notable changes to VoltGuard are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.3.1] - 2026-12-23

### Added
- Added verified `.pkg` updates from the update banner, **Settings → General → Software Updates**, and `voltguard update`.
- Added automated release validation and tagging via `scripts/prepare-release.py` in `.github/workflows/release.yml`.
- Added [SECURITY.md](SECURITY.md) along with hardware compatibility and measured performance sections in `README.md`.
- Expanded tests into modular core, daemon, IPC, migration, fixture, and benchmark suites.

### Changed
- Simplified the menu bar popover around daily controls (charge limit slider, presets, Pause, and Top Up) and moved **Schedules**, **Battery Calibration**, and **Forced Discharge** under **Settings → Advanced**.
- Replaced the custom `FastJSON` codec, `CVoltGuardAtomics`, and `/var/run/voltguard.shm` shared-memory snapshot layer with `Foundation` `Codable` over the keep-alive Unix domain socket.
- Split `VoltGuardCore`, `voltguardd`, and `VoltGuardApp` into smaller modules.

### Removed
- Removed the unvalidated lifetime battery savings model and custom ASCII/calendar date helpers.

### Fixed
- Handled macOS `pkgutil --check-signature` exit code `1` for valid unsigned release `.pkg` installers when unpinned, while continuing to reject corrupt, invalid, expired, or mismatched packages.
- Fixed manual `v*` tag pushes in `.github/workflows/release.yml` so `publish` runs on both `main` version bumps and manual tag pushes.
- Updated `voltguard update` to install verified `.pkg` releases by default, clone exact release tags instead of `main` for `--from-source`, and fail cleanly when GitHub Releases is unreachable.

### Security
- Verified update `.pkg` files against `SHA256SUMS.txt`, checked package signatures via `pkgutil --check-signature` (enforcing pinned Developer ID Team IDs when signed), and re-verified inside a root-owned staging directory before running `installer`.
- Hardened CI permissions (`contents: read` on pull requests, `persist-credentials: false`), release download URL validation, and installer staging scripts.

## [1.3.0] - 2026-12-23

### Added
- Added beta support for Apple silicon MacBooks.
- Added separate native installers for Apple silicon (`VoltGuard-Apple-Silicon.pkg`) and Intel (`VoltGuard-Intel.pkg`). Both require macOS 14 or later.
- Expanded tests for battery safety thresholds and telemetry failures.

### Fixed
- Fixed a daemon crash that could occur when processing another request after draining the IPC receive buffer.

## [1.2.0] - 2026-12-23

### Added
- **Prebuilt `x86_64` GitHub Release Packaging & CI (`.github/workflows/release.yml`, `scripts/package-release.sh`):** Builds, tests, verifies, and publishes `VoltGuard-<version>-x86_64.tar.gz`, `VoltGuard-<version>-x86_64.pkg` (enforcing `x86_64` and macOS `14.0+`), and `SHA256SUMS.txt` on `macos-15-intel` whenever a matching `v*` tag is pushed, with strict SemVer and tag-vs-binary version parity checks.
- **Prebuilt Verified Remote Installer (`scripts/remote-install.sh`):** Queries GitHub Releases JSON directly, downloads the exact `x86_64` release archive, strictly verifies `SHA256SUMS.txt`, supports `--version <vX.Y.Z>` and `--from-source`, and falls back automatically to building from source if no release is published yet.
- **In-App & CLI Update Workflow (`UpdateChecker`, `voltguard update`):** Added SemVer 2.0.0 release checking against GitHub Releases, an automatic update-check toggle with **Check Now** in **Settings → General → Software Updates**, a dismissible popover update banner that opens the GitHub Release page, and `voltguard update [--check] [--from-source] [--force]` in the CLI.
- **Zero-Syscall Shared Memory Snapshot (`mmap` SeqLock) & Darwin Push Notifications:** Added `CVoltGuardAtomics` and `SharedMemorySnapshot` (`/var/run/voltguard.shm`) so `voltguardd` publishes lock-free telemetry snapshots and posts deduplicated `com.voltguard.statusChanged` Darwin notifications on state transitions. `VoltGuardApp` seeds immediately from shared memory on launch and receives instant push updates without idle socket polling; `voltguard status` uses the same fast path when a fresh full-SMC snapshot is available.
- **Native macOS 26 Liquid Glass Popover:** Upgraded `AppearanceAwarePopoverContainer` to use `NSGlassEffectView` on macOS 26+ with automatic fallback to `NSVisualEffectView(.popover)` on macOS 14–15 and full Reduce Transparency support, paired with higher-contrast semantic label/badge tones (`VoltGuardColors.secondaryText`, `mutedText`, and tuned Light Mode amber/red).
- **Lifetime Battery Savings Tracking:** Added cumulative `estimatedCyclesSaved`, `protectedHoursOnAC`, and `savingsTrackingSince` tracking in `BatteryController` / `ControllerRuntimeState` (persisted across restarts and surfaced under **Settings → Advanced → About VoltGuard → Lifetime Stats**).
- **Full Zero-Reflection `FastJSON` Command Coverage:** Added hand-written `FastJSON` encoders and decoders for `patchConfig`, `upsertSchedule`, `toggleSchedule`, `deleteSchedule`, and standalone `DaemonStatus` payloads (including the new lifetime savings fields).

### Changed
- **Hardened Per-User LaunchAgent Handling (`scripts/install.sh`, `scripts/remote-install.sh`, `scripts/package-release.sh`, `scripts/uninstall.sh`):** All `~/Library/LaunchAgents` checks, writes, and removals execute as the target desktop user via `sudo -u` rather than writing or `chown`-ing files inside the user's home directory as `root`.
- **Developer ID Code Signing Parity (`scripts/install.sh`):** When `VOLTGUARD_CODESIGN_IDENTITY` is set to a non-ad-hoc certificate, `install.sh` now signs `/Applications/VoltGuard.app`, `/usr/local/bin/voltguardd`, and `/usr/local/bin/voltguard` with `--options runtime --timestamp`, matching `scripts/package-release.sh`.
- **Adaptive Event-Driven Daemon Control Loop:** Replaced the fixed 3-second daemon timer with an adaptive deadline timer (up to 30 s steady state, 60 s during sleep, 3 s during active calibration/discharge/heat/charging top-up, and exact wakeups at enabled schedule boundaries) while preserving instant `IOPSNotification` plug/unplug reactions.
- **Lower IOKit & SMC Overhead:** Cached `BatteryData` across unchanged lightweight control-loop ticks, skipped unneeded `TimeRemaining`/`CellVoltage`/`PowerTelemetryData` reads during background ticks, skipped SMC `PDTR` reads when unplugged, and gated background SMC thermistor polling on proximity to the heat threshold (within 4 °C), active heat pause, missing IOKit temperature, or 60-second BCLM verification ticks.
- **Faster Schedule Catch-Up & IPC Authorization:** Reduced wake schedule catch-up from minute-by-minute scanning to O(schedules) across spanned local calendar days, cached root/admin membership per IPC connection on accept, and coalesced config/runtime-state disk writes with a 50 ms debounce.
- **UI Rendering & Menu Bar Efficiency:** Isolated `HeaderDisplayModel` observers in `PopoverContentView` and `SettingsWindowView` so 0.1 W power ticks no longer re-evaluate control surfaces or `NavigationSplitView`, cached rendered menu bar template icons, diffed `NSStatusBarButton` updates, and replaced per-call ICU `MeasurementFormatter` allocations in `VoltGuardFormatters.temperature`.
- **Uninstaller Cleanup:** Updated `scripts/uninstall.sh` to remove `/var/run/voltguard.shm`.
- **Expanded Regression Suite:** Grew `VoltGuardCoreTests` to 39 unit tests covering SemVer comparison, `CH0J` recovery, thermal-release freshness, savings gating, and `FastJSON` UTF-8/control-character rejection.

### Fixed
- **Hardware `CH0J` Safety & Daemon Shutdown:** Separated observed `CH0J` hardware state from write capability, added readback-verified recovery and retry for active or ambiguous `CH0J` states, serialized `CH0J` cleanup before stopping `PowerWatcher` on shutdown, validated SMC output struct sizes, required fresh temperature readings before releasing Heat Protection, gated lifetime savings stats on verified `BCLM` writes, and retained failed config/runtime persistence snapshots and sleep assertion IDs for retry.
- **Shared-Memory & `FastJSON` Integrity:** Enforced single-writer ownership of `/var/run/voltguard.shm` via `flock(LOCK_EX | LOCK_NB)` and rejected malformed UTF-8 sequences and unescaped control characters in `FastJSON`.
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

[1.3.1]: https://github.com/cooperweston/VoltGuard/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/cooperweston/VoltGuard/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/cooperweston/VoltGuard/releases/tag/v1.2.0
