# Apple Silicon Testing Runbook

This runbook verifies VoltGuard's experimental Apple Silicon support before merging or publishing a release.

VoltGuard probes your Mac's firmware and OS at runtime and selects the first usable backend:

| Priority | Backend | Hardware / Firmware | Notes |
|---|---|---|---|
| 1 | `intelBCLM` | Intel / T2 Macs (`BCLM`) | Existing verified Intel backend |
| 2 | `appleSiliconFirmware` | Early macOS 27 / 15.8 firmware (`bfF0`, `bfD0`, `bfE0`) | Firmware-enforced hysteresis; strict LE `ui32` |
| 3 | `appleSiliconCH0B` | Pre-Tahoe Apple Silicon (`CH0B` + `CH0C`) | Software switch; inhibits charging pre-sleep |
| 4 | `appleSiliconCHTE` | macOS 26 Tahoe firmware (`CHTE`) | 4-byte software switch; inhibits charging pre-sleep |
| 5 | `appleSiliconPowerUI` | macOS 26.4+ / 27 gated firmware (`PowerUI.framework`) | Uses `PowerUISmartChargeClient` discrete limits; no `powerd` restart |
| 6 | `unsupported` | Gated or unknown Mac without usable PowerUI | Read-only telemetry and diagnostics |

---

## 1. Build (No System Changes Yet)

On the Apple Silicon Mac (with Xcode Command Line Tools installed):

```bash
swift test
swift build -c release
```

Verify the binaries are native `arm64`:

```bash
lipo -archs .build/release/voltguardd
```

---

## 2. Step 1 — Read-Only Hardware Probe

Run the read-only probe **before installing the daemon**:

```bash
sudo .build/release/voltguardd --probe-only
```

Save the full output (it contains no serial numbers) and check:

1. **Detected backend & adapter cutoff key** (`CH0I`, `CH0J`, or `CHIE`).
2. **SMC Key Matrix**: confirm whether `CH0B`/`CH0C`, `CHTE`, or `bfF0`/`bfD0`/`bfE0` report `OK`, `ZERO-SIZE PLACEHOLDER`, or `RESTRICTED BY OS (0xe00002c1)`.
3. **PowerUI.framework Probe**: check `Supported`, `enableMCL: present`, `Available Limits`, and current state.
4. **IORegistry Diagnostics**:
   - Check whether `LegacyBatteryInfo Cap` is `100` (percentage) while real mAh lives in `AppleRawMaxCapacity` or `BatteryData`.
   - Compare `Temperature Raw` (`dK->` vs `cC->`) against `TB0T`/`TB1T`/`TB2T` in the SMC matrix.
   - Note whether `PowerTelemetryData` is present (`true`/`false`) and whether `VD0R`/`ID0R` or `PDTR` report adapter wattage.

Also note your firmware version:

```bash
system_profiler SPHardwareDataType | grep -i "Model Identifier\|System Firmware Version"
```

---

## 3. Step 2 — Install & Verify Telemetry Sanity

> Disable macOS **Optimized Battery Charging** (and, when testing SMC backends, turn off macOS's built-in **Charge Limit**) in System Settings -> Battery so macOS does not fight VoltGuard.

Install locally:

```bash
sudo ./scripts/install.sh --skip-build
voltguard status
```

Confirm:

- **Battery Health %** matches System Settings (not `~1%` from dividing `100 / DesignCapacity`).
- **Capacities (mAh)** show realistic pack mAh values.
- **Temperature** matches `TB0T`–`TB2T` within ~1–2 °C.
- **Adapter / System / Battery watts** look sensible both on AC power and briefly unplugged on battery.
- **Advanced Settings** in the menu bar app hides the Intel T2 calibration offset section and displays the active Apple Silicon backend.

---

## 4. Step 3 — Controlled Charge-Limit Checks

Run these checks while watching `voltguard status` and `tail -f /var/log/voltguardd.log`:

1. **Limit below current SoC** (e.g. if at 75%, run `voltguard limit 60`):
   - Verify readback succeeds with no `lastHardwareError`.
   - Confirm charging stops (battery power drops to `~0 W` or drains slightly depending on firmware).
   - For `appleSiliconPowerUI`, confirm discrete snapping if only fixed percentages (e.g. `[80, 85, 90, 95, 100]`) are offered.
2. **Pause & resume**:
   - Run `voltguard pause on`, verify charging inhibits on AC.
   - Run `voltguard pause off`, verify normal behavior returns.
3. **Sailing / Charge Window** (SMC backends only):
   - Test `voltguard sail on --resume 70` with `voltguard limit 80`, observing latch/unlatch.
4. **Sleep / Wake safety**:
   - With `voltguard limit 80` while battery is below 80% on AC, sleep the Mac for 2–5 minutes and wake it.
   - On `CH0B`/`CH0C`/`CHTE`, confirm the log records pre-sleep charging inhibition and that the battery did not climb toward 100%.
   - If testing adapter cutoff (`CH0I`/`CHIE`), **do not test with lid closed (clamshell mode)** unless you expect immediate sleep.
5. **Reset check**:
   - Run `voltguard reset` and confirm hardware defaults are restored and verified.

---

## 5. Rollback / Uninstall

To remove VoltGuard and restore Apple default charging behavior:

```bash
sudo ./scripts/uninstall.sh
```
