# VoltGuard

Native macOS battery charge limiter and power manager built specifically for **Intel Macs** (including T2 models such as `MacBookPro16,1`), with built-in Pro features, a root `LaunchDaemon`, a CLI, and a native SwiftUI menu bar app.

> **Looking for Apple Silicon (M1–M4)?** VoltGuard targets Intel Macs via the hardware `BCLM` SMC key. For Apple Silicon Macs, check out [mhaeuser/Battery-Toolkit](https://github.com/mhaeuser/Battery-Toolkit).

---

## One-Line Install

Requires an Intel Mac (`x86_64`), macOS 14.0+, and Xcode Command Line Tools (`xcode-select --install`).

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash
```

What the installer does:
1. Clones VoltGuard into a temporary directory and builds release binaries (`swift build -c release`).
2. Installs `/usr/local/bin/voltguardd` (daemon) and `/usr/local/bin/voltguard` (CLI).
3. Bundles and ad-hoc signs `/Applications/VoltGuard.app` (menu bar app).
4. Installs and starts `/Library/LaunchDaemons/com.voltguard.daemon.plist` (runs at boot, enforces your **80% / `BCLM = 77`** limit immediately).
5. Installs and starts `~/Library/LaunchAgents/com.voltguard.app.plist` (auto-launches VoltGuard in your menu bar at login).

### One-Line Uninstall

Stops the daemon and menu bar app, **restores stock Apple SMC defaults (`BCLM = 100`, `CH0J = 0`)**, and removes installed binaries, app bundle, and plists:

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash
```

To also delete saved configuration (`/Library/Application Support/VoltGuard`):

```bash
curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-uninstall.sh | bash -s -- --purge-config
```

---

## Features

| Feature | Description |
|---|---|
| **Charge Limiter + Intel T2 Offset** | Caps battery charging (`20%–100%`) directly in the SMC (`BCLM`) and runs your Mac off wall power once the limit is reached. Default `-3%` offset maps `80%` macOS UI → `BCLM = 77` (configurable `0–5%`). |
| **Wall-Power Bypass (Pause Now)** | One-click pause at your current battery percentage so your Mac runs purely off the power adapter without charging the battery until you resume. |
| **Sailing Mode** | Stops charging at the upper cap and lets charge drift across a configurable window (default `5%`, e.g. `75%–80%`) on wall power before recharging — preventing continuous micro-cycles. |
| **Top Up (100%)** | One-click temporary full charge for travel; automatically clears once full and unplugged (or canceled). |
| **Heat Protection** | Monitors live SMC battery thermistors (`TB0T`, `TB1T`, `TB2T`) with hysteresis: pauses charging at `≥ 40°C` and resumes at `≤ 36°C` (both configurable). |
| **6-Step Calibration Mode** | Guided `100% → Hold → 15% → Hold → 100% → Hold → Restore` calibration workflow with progress tracking and configurable hold duration. |
| **Forced Discharge** | Probes `CH0J` (Intel T2 AC-cutoff) as root on startup. Uses hardware discharge if permitted by macOS, or cleanly prompts to unplug if `AppleSMC` restricts `CH0J`. |
| **Schedules** | Weekday/time automation rules for **Set Charge Limit**, **Top Up**, **Start Calibration**, and **Enable/Disable Sailing Mode**. |
| **Live Hardware Telemetry** | Real-time Adapter / System / Battery wattage (`PDTR`, `PSTR`, `B0AP`), 3-cell voltages & imbalance delta (`BC1V`–`BC3V`), thermistors, battery health (`MaxCapacity / DesignCapacity`), and cycle count. |
| **Sleep/Wake & Crash Safety** | Hooks `IORegisterForSystemPower` to clear `CH0J` before sleep/shutdown and immediately re-assert `BCLM` on wake (preventing Power Nap drift). |

---

## Architecture

```
┌───────────────────────────┐      ┌───────────────────────────┐
│   VoltGuardApp (SwiftUI)  │      │     voltguard (CLI)       │
│  /Applications/VoltGuard  │      │  /usr/local/bin/voltguard │
└─────────────┬─────────────┘      └─────────────┬─────────────┘
              │   Unix Socket (JSON)             │
              └──────────────▶ /var/run/voltguard.sock ◀────────┘
                                         │
                             ┌───────────▼───────────┐
                             │  voltguardd (root)    │
                             │  LaunchDaemon (3s)    │
                             │  Sleep/Wake Watcher   │
                             └───────────┬───────────┘
                                         │
                        ┌────────────────▼────────────────┐
                        │         VoltGuardCore           │
                        │  SMCClient (80B x86_64 struct)  │
                        │  BatteryReader (IOKit + SMC)    │
                        │  BatteryController (state loop) │
                        └────────────────┬────────────────┘
                                         │
                        AppleSMC (BCLM, TB0T–2, PSTR/PDTR/B0AP, BC1V–3)
                        + IOKit AppleSmartBattery
```

---

## CLI Reference

```bash
voltguard status                      # Live telemetry, power flow, mode, and SMC keys
voltguard status --json               # Machine-readable JSON status
voltguard limit <20-100>              # Set displayed charge limit (e.g. voltguard limit 80)
voltguard pause [on|off]              # Pause charging now and run on wall power
voltguard topup [on|off]              # Temporarily charge to 100%
voltguard sail [on|off] [--diff 5]    # Configure Sailing Mode window (2–40%)
voltguard heat [on|off] [--max 40] [--resume 36]
voltguard discharge <15-95|off>       # Set discharge target or stop discharging
voltguard calibrate start [--hold 3600]
voltguard calibrate stop
voltguard probe                       # Re-probe SMC hardware & CH0J capability
voltguard reset                       # Restore stock Apple SMC defaults (BCLM = 100)
```

---

## Configuration & Logs

- **Config file:** `/Library/Application Support/VoltGuard/config.json` (managed automatically by `voltguardd`; editable via Menu Bar App or CLI)
- **Daemon log:** `/var/log/voltguardd.log`
- **LaunchDaemon:** `/Library/LaunchDaemons/com.voltguard.daemon.plist` (starts at system boot before login)
- **LaunchAgent:** `~/Library/LaunchAgents/com.voltguard.app.plist` (starts menu bar app at user login)

### Local Build & Install (From Source)

```bash
git clone https://github.com/cooperweston/VoltGuard.git
cd VoltGuard
swift test
sudo ./scripts/install.sh
```

---

## Notes & Troubleshooting

- **Disable macOS Optimized Battery Charging:** Go to **System Settings → Battery → Battery Health** and turn off *Optimized Battery Charging* so macOS does not compete with VoltGuard's hardware limit.
- **Why does `80%` write `BCLM = 77`?** On Intel T2 MacBooks, macOS displays a smoothed UI percentage (`UISoc`) roughly 2–3% higher than the raw SMC gauge threshold. You can adjust this offset (`0–5%`) in **VoltGuard → Settings → Hardware Offset**.
- **`CH0J Support: restrictedByOS`:** Recent macOS releases (macOS 15+/26+) restrict the `CH0J` AC-cutoff SMC key to Apple-private entitlements inside `AppleSMC.kext`. VoltGuard detects this cleanly at startup — **Charge Limiting, Wall-Power Bypass, Pause Charging, Sailing Mode, Heat Protection, Top Up, and Schedules all work natively via `BCLM`**, while Discharge and Calibration Step 3 will prompt you to unplug the charger.
- **Under-wattage charger under heavy load:** Even when bypassed on wall power, if total system load briefly exceeds the adapter's rating (e.g., >94W on a 96W USB-C adapter), macOS hardware will momentarily supplement power from the battery.

## License

[MIT](LICENSE)
