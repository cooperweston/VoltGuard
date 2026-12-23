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

- `SMCKeyData_t` in [`SMCClient.swift`](../Sources/VoltGuardCore/SMCClient.swift) is checked at runtime (`precondition`) and in tests to stay 80 bytes on `x86_64` macOS, and every `IOConnectCallStructMethod` call checks the output struct size.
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

# Package native release artifacts (.tar.gz, .pkg, SHA256SUMS.txt) into dist/
./scripts/package-release.sh

# Regenerate Resources/VoltGuard.icns from vector source
swift scripts/generate-icon.swift Resources/VoltGuard.icns

# Convert a live Cmd+Shift+5 screen recording (.mov) into docs/media/demo.gif (requires ffmpeg)
./scripts/mov-to-gif.sh /path/to/recording.mov docs/media/demo.gif 420
```

Set `VOLTGUARD_CODESIGN_IDENTITY="Developer ID Application: ..."` and `VOLTGUARD_INSTALLER_IDENTITY="Developer ID Installer: ..."` to sign builds with your own certificates instead of ad-hoc signing.

</details>

## Publishing a release

Bump `VoltGuardPaths.version` in [Models.swift](../Sources/VoltGuardCore/Models.swift) to a higher stable `X.Y.Z` and open a pull request into `main`. Include a `## [X.Y.Z] - YYYY-MM-DD` entry in [CHANGELOG.md](../CHANGELOG.md) for curated notes. Otherwise the [release workflow](../.github/workflows/release.yml) lists non-merge commit titles since the previous stable tag.

The workflow commits missing entries to same-repository pull request branches. Fork contributors must include their own entry. After merge, the workflow tags the merged commit, builds and tests both architectures from that tag, then publishes after checksum verification. If a build fails, rerun the workflow for that push. Manual tag pushes still trigger releases. Pull requests and manual workflow dispatches never publish.
