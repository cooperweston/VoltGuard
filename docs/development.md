# VoltGuard development

See also [Apple silicon compatibility and testing](apple-silicon-testing.md).

## Intel hardware notes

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
               │   Darwin notify (change signal)    │
               │   + Keep-alive Unix Socket +       │
               │     Foundation Codable (NDJSON)    │
               └──────────▶ /var/run/voltguard.sock ◀┘
                                       │
                        ┌──────────────▼──────────────┐
                        │      voltguardd (root)      │
                        │    (VoltGuardDaemonKit)     │
                        │  LaunchDaemon (adaptive     │
                        │  timer + IOPS plug events + │
                        │  PowerWatcher sleep/wake)   │
                        └──────────────┬──────────────┘
                                       │
                     ┌─────────────────▼─────────────────┐
                     │           VoltGuardCore           │
                     │  Battery/ (IORegistry + Reader)   │
                     │  ChargeControl/ (state + cal)     │
                     │  Hardware/ (SMC + PowerUI)        │
                     │  Scheduling/ (ScheduleEvaluator)  │
                     │  IPC/ (IPCProtocol + Codable)     │
                     │  Updates/ (UpdateChecker/Package) │
                     └─────────────────┬─────────────────┘
                                       │
             AppleSMC (BCLM, CH0J, TB0T-2, PDTR/PSTR/B0AP, BC1V-3)
                           + IOKit AppleSmartBattery
```

Safety and security checks:

- `SMCKeyData_t` in [`SMCProtocol.swift`](../Sources/VoltGuardCore/Hardware/SMCProtocol.swift) is checked at runtime (`precondition` in [`SMCClient.swift`](../Sources/VoltGuardCore/Hardware/SMCClient.swift)) and in tests to stay 80 bytes on `x86_64` macOS, and every `IOConnectCallStructMethod` call checks the output struct size.
- Every `BCLM` write and `CH0J` clear or reset is readback-verified against SMC hardware. `voltguardd` (`HardwareEnforcer` in `VoltGuardDaemonKit`) tracks observed adapter-cutoff state separately from write capability and recovers leftover or ambiguous cutoffs on startup and retries.
- `PowerWatcher` (`IORegisterForSystemPower` and `IOPSNotificationCreateRunLoopSource`) starts before `CH0J` is allowed. `CH0J` is cleared and verified before sleep, before stopping `PowerWatcher` on shutdown, on heat protection, and on low-battery calibration abort. `BCLM` is re-applied on wake, and config and runtime state flush synchronously before sleep.
- Missing or zero sensor readings never advance calibration, finish discharge, or release heat, pause, or Charge window holds. Heat protection requires a fresh valid temperature reading before resuming.
- `/var/run/voltguard.sock` uses newline-delimited `Foundation` `Codable` JSON (`VoltGuardCodec`) and restricts mutating commands via `getpeereid` to `root`, the active `/dev/console` user, or members of the `admin` group (`gid 80`).
- In-app updates (`UpdatePackage`, `UpdateInstaller`) require an exact single `<64-hex>  <filename>` entry in `SHA256SUMS.txt`, verify package signature status (and Team ID when the app is Developer ID–signed) via `pkgutil --check-signature` before prompting for admin credentials, quote shell parameters via `UpdateInstallCommandBuilder`, and re-verify inside a root-owned `0700` staging directory before invoking `installer`.

| Component | Path | Purpose |
|---|---|---|
| Daemon binary | `/usr/local/bin/voltguardd` | Root SMC controller and kqueue IPC server (backed by `VoltGuardDaemonKit`) |
| CLI binary | `/usr/local/bin/voltguard` | Terminal control and JSON telemetry client |
| Menu bar app | `/Applications/VoltGuard.app` | Native status bar UI and Settings window |
| LaunchDaemon | `/Library/LaunchDaemons/com.voltguard.daemon.plist` | Boot-time daemon lifecycle (`RunAtLoad`, `KeepAlive`) |
| LaunchAgent | `~/Library/LaunchAgents/com.voltguard.app.plist` | Login launch on fresh installs (migrates to `SMAppService` in Settings) |
| IPC socket | `/var/run/voltguard.sock` | Keep-alive Unix domain socket (`Codable` NDJSON) |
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

# Package native release artifacts (.tar.gz, .pkg, SHA256SUMS.txt) into dist/
./scripts/package-release.sh

# Regenerate Resources/VoltGuard.icns from vector source
swift scripts/generate-icon.swift Resources/VoltGuard.icns

# Convert a live Cmd+Shift+5 screen recording (.mov) into docs/media/demo.gif (requires ffmpeg)
./scripts/mov-to-gif.sh /path/to/recording.mov docs/media/demo.gif 420
```

Set `VOLTGUARD_CODESIGN_IDENTITY="Developer ID Application: ..."` and `VOLTGUARD_INSTALLER_IDENTITY="Developer ID Installer: ..."` to sign builds (`VoltGuard.app`, `voltguardd`, `voltguard`, and the `.pkg` installer) with your own certificates instead of ad-hoc signing. Pass `--notarize` to `scripts/package-release.sh` with either `APPLE_NOTARY_PROFILE` or `APPLE_NOTARY_KEY_PATH` + `APPLE_NOTARY_KEY_ID` + `APPLE_NOTARY_ISSUER_ID` to notarize, staple, validate, and signature-check the `.pkg` before generating `SHA256SUMS.txt`.

</details>

## Publishing a release

Bump `VoltGuardPaths.version` in [Models.swift](../Sources/VoltGuardCore/Models.swift) to a higher stable `X.Y.Z`, add a `## [X.Y.Z] - YYYY-MM-DD` entry in [CHANGELOG.md](../CHANGELOG.md), and open a pull request into `main`.

The [release workflow](../.github/workflows/release.yml) uses least-privilege jobs:

- **`validate` (`pull_request` / `workflow_dispatch`):** Runs read-only (`contents: read`, `persist-credentials: false`) and checks the version bump and `CHANGELOG.md` entry via `scripts/prepare-release.py <base> check`. It never commits or pushes to pull request branches.
- **`tag-release` (`push` to `main`):** Runs with `contents: write`, validates the version bump and changelog, and pushes the `vX.Y.Z` tag.
- **`build` (macOS Intel + Apple silicon):** Runs with `contents: read` and `persist-credentials: false`. When Developer ID and notarization secrets are configured in repository settings, it imports them into an ephemeral keychain (cleaned up in `if: always()`), signs all binaries and the `.pkg`, and runs `--notarize`. Otherwise, artifacts are ad-hoc signed / unsigned.
- **`publish` (`push`):** Runs with `always() && !cancelled()` when `build` succeeds for either a `main` version-bump release (with `tag-release` output set) or a manual `v*` tag push (where `tag-release` is skipped). Verifies merged checksums and publishes the GitHub Release with accurate signing/notarization status notes. Pull requests and manual workflow dispatches never publish.
