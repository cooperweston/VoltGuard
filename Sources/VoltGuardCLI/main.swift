import Foundation
import VoltGuardCore

private struct OfflineStatusPayload: Codable {
    let daemonOnline: Bool
    let error: String
    let telemetry: BatteryTelemetry
}

private func printHelp() {
    print("""
    voltguard v\(VoltGuardPaths.version) — macOS Battery Charge Limiter & Telemetry CLI

    Usage:
      voltguard status [--json]                        Show live battery status & power flow
      voltguard limit <20-100>                         Set battery charge limit (%)
      voltguard topup [on|off]                         Temporarily charge to 100%
      voltguard pause [on|off]                         Pause charging now and run on wall power
      voltguard sail [on|off] [--resume <20-95> | --diff <5-80>]
                                                       Configure Charge Window (Sailing Mode) resume threshold
      voltguard heat [on|off] [--max <C>] [--resume <C>]
                                                       Configure Heat Protection thresholds
      voltguard discharge <15-95 | off>                Force discharge to target SoC (or stop)
      voltguard calibrate <start [--hold <sec>] | stop>
                                                       Start or stop battery calibration cycle
      voltguard update [--check] [--from-source] [--force]
                                                       Check for or install the latest VoltGuard release
      voltguard reset                                  Reset SMC to Apple defaults (BCLM=100, CH0J=0)
      voltguard probe                                  Probe SMC BCLM and CH0J hardware capability
      voltguard help                                   Show this help message
    """)
}

private func formatUptime(_ seconds: Int) -> String {
    let days = seconds / 86400
    let hours = (seconds % 86400) / 3600
    let mins = (seconds % 3600) / 60
    let secs = seconds % 60
    if days > 0 {
        return "\(days)d \(hours)h \(mins)m"
    } else if hours > 0 {
        return "\(hours)h \(mins)m \(secs)s"
    } else if mins > 0 {
        return "\(mins)m \(secs)s"
    } else {
        return "\(secs)s"
    }
}

private func formatTimeRemaining(_ minutes: Int?) -> String {
    guard let minutes, minutes > 0 else { return "Calculating / N/A" }
    let h = minutes / 60
    let m = minutes % 60
    if h > 0 {
        return "\(h)h \(m)m"
    }
    return "\(m)m"
}

private func printTelemetrySection(_ t: BatteryTelemetry) {
    if t.hasSocReading {
        print("  Charge         : UI \(t.uiSoc)% | Raw \(t.rawSoc)% (\(t.currentCapacityMah) / \(t.maxCapacityMah) mAh)")
    } else {
        print("  Charge         : Unavailable")
    }
    let powerSource = t.externalConnected ? "AC Adapter" : "Battery"
    let chargeState: String
    if t.fullyCharged {
        chargeState = "Fully Charged"
    } else if t.isCharging {
        chargeState = "Charging"
    } else if t.externalConnected {
        chargeState = "Not Charging (Wall Power)"
    } else {
        chargeState = "Discharging"
    }
    print("  Power Source   : \(powerSource) — \(chargeState)")

    let adapterDetail: String
    if t.externalConnected {
        let rated = t.adapterRatedWatts > 0 ? " / \(t.adapterRatedWatts)W rated" : ""
        let name = t.adapterName.isEmpty || t.adapterName == "None" ? "" : " (\(t.adapterName))"
        adapterDetail = String(format: "%.1fW%@%@", t.adapterPowerWatts, rated, name)
    } else {
        adapterDetail = "Disconnected"
    }
    print("  Power Flow     : Adapter \(adapterDetail)")
    print(String(format: "                   System %.1fW | Battery %+.1fW (%.2fV, %+dmA)",
                 t.systemPowerWatts, t.batteryPowerWatts, Double(t.voltageMv) / 1000.0, t.amperageMa))

    if t.hasTemperatureReading {
        print(String(format: "  Temperature    : %.1f °C", t.temperatureC))
    } else {
        print("  Temperature    : Unavailable")
    }
    if !t.cellVoltagesMv.isEmpty {
        let cells = t.cellVoltagesMv.map { "\($0)mV" }.joined(separator: ", ")
        print("  Cell Voltages  : [\(cells)] (delta \(t.cellDeltaMv)mV)")
    }
    print(String(format: "  Battery Health : %.1f%% (%d / %d mAh design) | Cycles: %d / %d",
                 t.healthPercent, t.maxCapacityMah, t.designCapacityMah, t.cycleCount, t.designCycleCount))
    if let rem = t.timeRemainingMin, rem > 0 {
        print("  Time Remaining : \(formatTimeRemaining(rem))")
    }
}

private func printDaemonStatus(_ status: DaemonStatus) {
    let t = status.telemetry
    let c = status.config

    print("VoltGuard Status (v\(status.daemonVersion))")
    print("============================================================")
    print("  Daemon         : Online (PID \(status.daemonPid), uptime \(formatUptime(status.uptimeSeconds)))")
    print("  Operating Mode : \(status.mode.displayTitle)")
    if !status.statusNote.isEmpty {
        print("  Status Note    : \(status.statusNote)")
    }
    if let hwErr = status.lastHardwareError {
        print("  Hardware Error : \(hwErr)")
    }
    if let persistErr = status.lastPersistenceError {
        print("  Persist Error  : \(persistErr)")
    }
    print("------------------------------------------------------------")
    printTelemetrySection(t)
    print("------------------------------------------------------------")
    print("  Control Backend: \(status.chargeControlBackend.displayName)")
    if status.chargeControlBackend.isIntelBCLM {
        let bclmNow = t.smcBclm.map(String.init) ?? "N/A"
        print("  Charge Limit   : \(c.enabled ? "\(c.chargeLimitUI)%" : "Disabled") (offset -\(c.hardwareOffset) -> target BCLM \(status.targetBclm), SMC BCLM \(bclmNow))")
    } else if status.chargeControlBackend == .appleSiliconFirmware {
        let fwRange: String
        if let lo = t.smcFirmwareLower, let hi = t.smcFirmwareUpper {
            fwRange = "\(lo)%–\(hi)%"
        } else {
            fwRange = "n/a"
        }
        print("  Charge Limit   : \(c.enabled ? "\(c.chargeLimitUI)%" : "Disabled") (firmware window \(fwRange))")
    } else if status.chargeControlBackend.usesSoftwareChargingSwitch {
        let switchState = t.smcChargingInhibited.map { $0 ? "Inhibited (Hold)" : "Allowed (Charge)" } ?? "n/a"
        print("  Charge Limit   : \(c.enabled ? "\(c.chargeLimitUI)%" : "Disabled") (\(status.chargeControlBackend.shortBadgeLabel): \(switchState))")
    } else if status.chargeControlBackend == .appleSiliconPowerUI {
        let discrete = status.supportedNativeLimits.isEmpty ? "default" : status.supportedNativeLimits.map(String.init).joined(separator: ",")
        let effectiveLimit = c.enabled
            ? (status.lastAppliedBclm ?? PowerUIClient.snapLimit(c.chargeLimitUI, to: status.supportedNativeLimits))
            : 100
        let limitDesc: String
        if !c.enabled {
            limitDesc = "Disabled"
        } else if effectiveLimit != c.chargeLimitUI {
            limitDesc = "\(effectiveLimit)% (requested \(c.chargeLimitUI)%)"
        } else {
            limitDesc = "\(effectiveLimit)%"
        }
        print("  Charge Limit   : \(limitDesc) (PowerUI limits: [\(discrete)])")
    } else {
        print("  Charge Limit   : Read-only (no writable charge-control backend detected)")
    }
    let cutoffLabel = status.adapterCutoffKey?.rawValue ?? "AC Cutoff"
    let ch0jState = status.ch0jActive ? "ACTIVE (Adapter Inhibited)" : "Off"
    print("  \(cutoffLabel) Support   : \(status.ch0jCapability.rawValue) | State: \(ch0jState)")

    var features: [String] = []
    if c.sailingModeEnabled {
        let sailState = status.sailingHolding ? "HOLDING" : "ready"
        features.append("Sailing (resume \(c.sailingLowerBound())%, \(sailState))")
    }
    if c.heatProtectionEnabled {
        let heatState = status.heatPaused ? "PAUSED" : "armed"
        features.append(String(format: "Heat Protection (>=%.0f°C / resume <=%.0f°C, %@)",
                               c.heatProtectionMaxTempC, c.heatProtectionResumeTempC, heatState))
    }
    if c.topUpActive {
        features.append("Top Up to 100%")
    }
    if c.pauseChargingActive {
        features.append("Pause Charging")
    }
    if let target = c.dischargeTargetUI {
        features.append("Discharge -> \(target)%")
    }
    if c.calibration.isActive {
        features.append("Calibration (\(c.calibration.phase.displayName))")
    }
    if !c.schedules.isEmpty {
        let enabledCount = c.schedules.filter(\.enabled).count
        features.append("Schedules (\(enabledCount)/\(c.schedules.count) enabled)")
    }

    print("  Features       : \(features.isEmpty ? "None" : features.joined(separator: " | "))")
}

private func printJSON<T: Encodable>(_ value: T) {
    let encoder = VoltGuardCodec.makeEncoder(prettyPrinted: true)
    if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
        print(text)
    } else {
        fputs("Error: failed to encode JSON output\n", stderr)
        exit(1)
    }
}

private func parseBoolToggle(_ raw: String) -> Bool? {
    switch raw.lowercased() {
    case "on", "true", "1", "enable", "enabled", "yes":
        return true
    case "off", "false", "0", "disable", "disabled", "no":
        return false
    default:
        return nil
    }
}

private func sendOrFail(_ command: IPCCommand) -> IPCResponse {
    do {
        let response = try VoltGuardIPCClient().send(command)
        if !response.ok {
            fputs("Error: \(response.error ?? "Daemon rejected command")\n", stderr)
            exit(1)
        }
        return response
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        fputs("Hint: Make sure voltguardd is installed and running (sudo ./scripts/install.sh).\n", stderr)
        exit(1)
    }
}

private func runStatus(args: [String]) -> Int32 {
    let jsonOutput = args.contains("--json")
    let client = VoltGuardIPCClient()

    do {
        let response = try client.send(.getStatus)
        if response.ok, let status = response.status {
            if jsonOutput {
                printJSON(status)
            } else {
                printDaemonStatus(status)
            }
            return 0
        } else {
            fputs("Error: \(response.error ?? "Invalid response from daemon")\n", stderr)
            return 1
        }
    } catch {
        // Fallback: read local read-only telemetry even when voltguardd is offline.
        let smc = try? SMCClient()
        let cap: CH0JCapability = smc?.probeCH0J() ?? .unknown
        let telemetry = BatteryReader().readTelemetry(smc: smc, ch0jCapability: cap)

        if jsonOutput {
            printJSON(OfflineStatusPayload(
                daemonOnline: false,
                error: error.localizedDescription,
                telemetry: telemetry
            ))
            return 0
        }

        print("VoltGuard Status (v\(VoltGuardPaths.version)) — LOCAL READ-ONLY FALLBACK")
        print("============================================================")
        print("  Daemon         : OFFLINE (\(error.localizedDescription))")
        print("  Note           : Install/start daemon with: sudo ./scripts/install.sh")
        print("------------------------------------------------------------")
        printTelemetrySection(telemetry)
        print("------------------------------------------------------------")
        let bclmStr = telemetry.smcBclm.map(String.init) ?? "N/A"
        print("  SMC BCLM       : \(bclmStr) | CH0J Capability: \(cap.rawValue)")
        return 0
    }
}

private func runLimit(args: [String]) -> Int32 {
    guard let raw = args.first, let value = Int(raw), (20...100).contains(value) else {
        fputs("Usage: voltguard limit <20-100>\n", stderr)
        return 2
    }
    let resp = sendOrFail(.setChargeLimit(value))
    print(resp.message ?? "Charge limit updated to \(value)%.")
    if let status = resp.status {
        if status.chargeControlBackend == .appleSiliconPowerUI {
            let applied = status.lastAppliedBclm ?? PowerUIClient.snapLimit(status.config.chargeLimitUI, to: status.supportedNativeLimits)
            print("Mode: \(status.mode.displayTitle) | Native Limit: \(applied)% | UI SoC: \(status.telemetry.uiSoc)%")
        } else {
            print("Mode: \(status.mode.displayTitle) | Target BCLM: \(status.targetBclm) | UI SoC: \(status.telemetry.uiSoc)%")
        }
    }
    return 0
}

private func runTopUp(args: [String]) -> Int32 {
    let enable: Bool
    if let first = args.first {
        guard let parsed = parseBoolToggle(first) else {
            fputs("Usage: voltguard topup [on|off]\n", stderr)
            return 2
        }
        enable = parsed
    } else {
        enable = true
    }
    let resp = sendOrFail(.setTopUp(enable))
    print(resp.message ?? "Top Up \(enable ? "enabled" : "disabled").")
    if let status = resp.status {
        print("Mode: \(status.mode.displayTitle) | Target BCLM: \(status.targetBclm)")
    }
    return 0
}

private func runPause(args: [String]) -> Int32 {
    let enable: Bool
    if let first = args.first {
        guard let parsed = parseBoolToggle(first) else {
            fputs("Usage: voltguard pause [on|off]\n", stderr)
            return 2
        }
        enable = parsed
    } else {
        enable = true
    }
    let resp = sendOrFail(.setPauseCharging(enable))
    print(resp.message ?? "Pause Charging \(enable ? "enabled" : "disabled").")
    if let status = resp.status {
        print("Mode: \(status.mode.displayTitle) | Target BCLM: \(status.targetBclm)")
    }
    return 0
}

private func runSail(args: [String]) -> Int32 {
    var toggle: Bool?
    var diff: Int?
    var resumeAt: Int?
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg == "--resume" {
            guard i + 1 < args.count,
                  let val = Int(args[i + 1]),
                  VoltGuardConfig.Limits.sailingLowerBoundRange.contains(val) else {
                fputs("Error: --resume requires an integer between \(VoltGuardConfig.Limits.sailingLowerBoundRange.lowerBound) and \(VoltGuardConfig.Limits.sailingLowerBoundRange.upperBound).\n", stderr)
                return 2
            }
            resumeAt = val
            i += 2
        } else if arg == "--diff" {
            guard i + 1 < args.count,
                  let val = Int(args[i + 1]),
                  VoltGuardConfig.Limits.sailingDifferenceRange.contains(val) else {
                fputs("Error: --diff requires an integer between \(VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound) and \(VoltGuardConfig.Limits.sailingDifferenceRange.upperBound).\n", stderr)
                return 2
            }
            diff = val
            i += 2
        } else if let parsed = parseBoolToggle(arg) {
            toggle = parsed
            i += 1
        } else {
            fputs("Usage: voltguard sail [on|off] [--resume <\(VoltGuardConfig.Limits.sailingLowerBoundRange.lowerBound)-\(VoltGuardConfig.Limits.sailingLowerBoundRange.upperBound)> | --diff <\(VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound)-\(VoltGuardConfig.Limits.sailingDifferenceRange.upperBound)>]\n", stderr)
            return 2
        }
    }

    if resumeAt != nil && diff != nil {
        fputs("Error: specify either --resume or --diff, not both.\n", stderr)
        return 2
    }

    let patch = ConfigPatch(
        sailingModeEnabled: toggle ?? ((diff == nil && resumeAt == nil) ? true : nil),
        sailingDifference: diff,
        sailingLowerBoundUI: resumeAt
    )
    let resp = sendOrFail(.patchConfig(patch))
    if let updated = resp.status?.config {
        print("Sailing Mode: \(updated.sailingModeEnabled ? "ON" : "OFF") (resumes charging at \(updated.sailingLowerBound())%)")
    } else {
        print("Sailing Mode updated.")
    }
    return 0
}

private func runHeat(args: [String]) -> Int32 {
    var toggle: Bool?
    var maxTemp: Double?
    var resumeTemp: Double?
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg == "--max" {
            guard i + 1 < args.count, let val = Double(args[i + 1]), val.isFinite else {
                fputs("Error: --max requires a finite temperature in °C.\n", stderr)
                return 2
            }
            maxTemp = val
            i += 2
        } else if arg == "--resume" {
            guard i + 1 < args.count, let val = Double(args[i + 1]), val.isFinite else {
                fputs("Error: --resume requires a finite temperature in °C.\n", stderr)
                return 2
            }
            resumeTemp = val
            i += 2
        } else if let parsed = parseBoolToggle(arg) {
            toggle = parsed
            i += 1
        } else {
            fputs("Usage: voltguard heat [on|off] [--max <C>] [--resume <C>]\n", stderr)
            return 2
        }
    }

    let patch = ConfigPatch(
        heatProtectionEnabled: toggle ?? ((maxTemp == nil && resumeTemp == nil) ? true : nil),
        heatProtectionMaxTempC: maxTemp,
        heatProtectionResumeTempC: resumeTemp
    )
    let resp = sendOrFail(.patchConfig(patch))
    if let updated = resp.status?.config {
        print(String(format: "Heat Protection: %@ (max %.1f°C, resume %.1f°C)",
                     updated.heatProtectionEnabled ? "ON" : "OFF",
                     updated.heatProtectionMaxTempC,
                     updated.heatProtectionResumeTempC))
    } else {
        print("Heat Protection updated.")
    }
    return 0
}

private func runDischarge(args: [String]) -> Int32 {
    guard let first = args.first else {
        fputs("Usage: voltguard discharge <15-95 | off>\n", stderr)
        return 2
    }

    let lower = first.lowercased()
    if lower == "off" || lower == "stop" || lower == "cancel" {
        let resp = sendOrFail(.stopDischarge)
        print(resp.message ?? "Discharge stopped.")
        return 0
    }

    guard let target = Int(first), (15...95).contains(target) else {
        fputs("Usage: voltguard discharge <15-95 | off>\n", stderr)
        return 2
    }

    let resp = sendOrFail(.startDischarge(target))
    print(resp.message ?? "Discharge started to \(target)%.")
    if let status = resp.status, status.mode == .dischargingManualNeeded {
        print("Note: SMC CH0J is unavailable on this Mac (\(status.ch0jCapability.rawValue)). Unplug your charger to discharge to \(target)%.")
    }
    return 0
}

private func runCalibrate(args: [String]) -> Int32 {
    guard let action = args.first?.lowercased() else {
        fputs("Usage: voltguard calibrate <start [--hold <sec>] | stop>\n", stderr)
        return 2
    }

    switch action {
    case "start":
        var holdSeconds = VoltGuardConfig.Limits.defaultCalibrationHoldSeconds
        var i = 1
        while i < args.count {
            if args[i] == "--hold" {
                guard i + 1 < args.count, let sec = Int(args[i + 1]), sec >= 0 else {
                    fputs("Error: --hold requires a non-negative integer number of seconds.\n", stderr)
                    return 2
                }
                holdSeconds = sec
                i += 2
            } else {
                fputs("Usage: voltguard calibrate <start [--hold <sec>] | stop>\n", stderr)
                return 2
            }
        }
        let resp = sendOrFail(.startCalibration(holdSeconds: holdSeconds))
        print(resp.message ?? "Calibration started.")
        if let status = resp.status {
            print("Phase: \(status.config.calibration.phase.displayName)")
        }
        return 0

    case "stop", "off", "cancel":
        let resp = sendOrFail(.stopCalibration)
        print(resp.message ?? "Calibration stopped.")
        return 0

    default:
        fputs("Usage: voltguard calibrate <start [--hold <sec>] | stop>\n", stderr)
        return 2
    }
}

private func runUpdate(args: [String]) -> Int32 {
    var checkOnly = false
    var fromSource = false
    var force = false
    for arg in args {
        switch arg {
        case "--check":
            checkOnly = true
        case "--from-source":
            fromSource = true
        case "--force":
            force = true
        case "--help", "-h":
            print("Usage: voltguard update [--check] [--from-source] [--force]")
            return 0
        default:
            fputs("Unknown option for update: \(arg)\n", stderr)
            return 2
        }
    }

    let sem = DispatchSemaphore(value: 0)
    final class ResultBox: @unchecked Sendable {
        var result: Result<ReleaseUpdateInfo, Error>?
    }
    let box = ResultBox()

    Task {
        do {
            let info = try await UpdateChecker.fetchLatestRelease()
            box.result = .success(info)
        } catch {
            box.result = .failure(error)
        }
        sem.signal()
    }
    sem.wait()

    let info: ReleaseUpdateInfo
    switch box.result {
    case .success(let fetched):
        info = fetched
    case .failure(let error):
        fputs("Error checking for updates: \(error.localizedDescription)\n", stderr)
        if fromSource && !checkOnly {
            fputs("Hint: To build a specific tag manually, clone https://github.com/\(UpdateChecker.defaultRepo).git --branch <tag> and run `swift build -c release && sudo ./scripts/install.sh --skip-build`.\n", stderr)
        }
        return 1
    case .none:
        fputs("Error: Update check did not complete.\n", stderr)
        return 1
    }

    if !info.isUpdateAvailable && !force {
        print("VoltGuard is up to date (v\(info.currentVersion)).")
        if checkOnly {
            print("Latest release: \(info.tagName) (\(info.releaseURL.absoluteString))")
        }
        return 0
    }

    if info.isUpdateAvailable {
        print("Update available: v\(info.currentVersion) -> v\(info.latestVersion)")
    } else {
        print("Reinstalling VoltGuard v\(info.latestVersion) (currently v\(info.currentVersion))")
    }
    print("Release: \(info.releaseURL.absoluteString)")
    if checkOnly {
        if info.isUpdateAvailable {
            print("Run `voltguard update` to install.")
        } else {
            print("Run `voltguard update --force` to reinstall.")
        }
        return 0
    }

    if fromSource {
        return installUpdateFromSourceTag(info, force: force)
    }
    return installVerifiedPackage(info, allowReinstall: force)
}

private func runProcessInheritingIO(_ executable: String, arguments: [String], currentDirectoryURL: URL? = nil) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectoryURL
    process.standardInput = FileHandle.standardInput
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    } catch {
        fputs("Error launching \(executable): \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func installVerifiedPackage(_ info: ReleaseUpdateInfo, allowReinstall: Bool) -> Int32 {
    print("Downloading and verifying \(info.pkgURL?.lastPathComponent ?? "release package")...")

    let sem = DispatchSemaphore(value: 0)
    final class DownloadBox: @unchecked Sendable {
        var result: Result<(data: Data, digest: String), Error>?
    }
    let box = DownloadBox()
    Task {
        do {
            let pkg = try await UpdatePackage.download(info, allowReinstall: allowReinstall)
            box.result = .success(pkg)
        } catch {
            box.result = .failure(error)
        }
        sem.signal()
    }
    sem.wait()

    let package: (data: Data, digest: String)
    switch box.result {
    case .success(let downloaded):
        package = downloaded
    case .failure(let error):
        fputs("Error downloading or verifying release package: \(error.localizedDescription)\n", stderr)
        return 1
    case .none:
        fputs("Error: Package download did not complete.\n", stderr)
        return 1
    }

    let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("voltguard-update-\(UUID().uuidString).pkg")
    do {
        try package.data.write(to: file, options: .withoutOverwriting)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
        fputs("Error writing temporary package file: \(error.localizedDescription)\n", stderr)
        return 1
    }
    defer {
        try? FileManager.default.removeItem(at: file)
    }

    let policy = UpdatePackage.defaultSignaturePolicy()
    let sigStatus: PackageSignatureStatus
    do {
        sigStatus = try UpdatePackage.verifyPackageSignature(at: file, policy: policy)
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        return 1
    }

    switch sigStatus {
    case .signed(let teamID, let authority):
        print("Verified signed package: \(authority ?? "unknown authority") (Team ID: \(teamID ?? "none"))")
    case .unsigned:
        print("Package is unsigned (allowed because this installation is not pinned to a Developer ID Team ID).")
    }

    let requiredTeamID: String?
    if case .requireTeamID(let teamID) = policy {
        requiredTeamID = teamID
    } else {
        requiredTeamID = nil
    }

    let script: String
    do {
        script = try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(
            sourcePackagePath: file.path,
            sha256Digest: package.digest,
            requiredTeamID: requiredTeamID
        )
    } catch {
        fputs("Error preparing install command: \(error.localizedDescription)\n", stderr)
        return 1
    }

    if geteuid() == 0 {
        return runProcessInheritingIO("/bin/sh", arguments: ["-c", script])
    }
    return runProcessInheritingIO("/usr/bin/sudo", arguments: ["/bin/sh", "-c", script])
}

private func installUpdateFromSourceTag(_ info: ReleaseUpdateInfo, force: Bool) -> Int32 {
    guard info.tagName.range(of: #"^v?[0-9][0-9A-Za-z.+-]*$"#, options: .regularExpression) != nil else {
        fputs("Error: Refusing to clone invalid release tag '\(info.tagName)'.\n", stderr)
        return 1
    }

    let policy = UpdatePackage.defaultSignaturePolicy()
    if case .requireTeamID(let teamID) = policy, !force {
        fputs("Error: Building from source produces an ad-hoc build without Developer ID Team ID \(teamID) verification.\n", stderr)
        fputs("Omit --from-source to install the verified release package, or pass --force to override.\n", stderr)
        return 1
    }

    guard runProcessInheritingIO("/usr/bin/env", arguments: ["git", "--version"]) == 0,
          runProcessInheritingIO("/usr/bin/env", arguments: ["swift", "--version"]) == 0 else {
        fputs("Error: Xcode Command Line Tools (git + swift) are required for --from-source.\n", stderr)
        fputs("Install them with: xcode-select --install\n", stderr)
        return 1
    }

    let workDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("voltguard-src-update-\(UUID().uuidString)", isDirectory: true)
    let repoDir = workDir.appendingPathComponent("VoltGuard", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
    } catch {
        fputs("Error creating temporary build directory: \(error.localizedDescription)\n", stderr)
        return 1
    }
    defer {
        try? FileManager.default.removeItem(at: workDir)
    }

    let repoURL = "https://github.com/\(UpdateChecker.defaultRepo).git"
    print("Cloning \(repoURL) at release tag \(info.tagName)...")
    let cloneStatus = runProcessInheritingIO(
        "/usr/bin/env",
        arguments: ["git", "clone", "--depth", "1", "--branch", info.tagName, repoURL, repoDir.path]
    )
    guard cloneStatus == 0 else {
        return cloneStatus
    }

    print("Building VoltGuard release binaries from \(info.tagName)...")
    let buildStatus = runProcessInheritingIO(
        "/usr/bin/env",
        arguments: ["swift", "build", "-c", "release"],
        currentDirectoryURL: repoDir
    )
    guard buildStatus == 0 else {
        return buildStatus
    }

    let installScript = repoDir.appendingPathComponent("scripts/install.sh").path
    if geteuid() == 0 {
        return runProcessInheritingIO(installScript, arguments: ["--skip-build"])
    }
    return runProcessInheritingIO("/usr/bin/sudo", arguments: [installScript, "--skip-build"])
}

private func runReset() -> Int32 {
    let client = VoltGuardIPCClient()
    do {
        let resp = try client.send(.resetToDefaults)
        if resp.ok {
            print(resp.message ?? "Reset SMC to Apple defaults (BCLM=100, CH0J=0).")
            return 0
        } else {
            fputs("Error: \(resp.error ?? "Reset failed")\n", stderr)
            return 1
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        fputs("Hint: If voltguardd is stopped, reset SMC directly with: sudo /usr/local/bin/voltguardd --reset\n", stderr)
        return 1
    }
}

private func runProbe() -> Int32 {
    let client = VoltGuardIPCClient()
    do {
        let resp = try client.send(.probeHardware)
        if resp.ok {
            print(resp.message ?? "Hardware probe complete.")
            if let status = resp.status {
                print("CH0J Capability: \(status.ch0jCapability.rawValue) | SMC BCLM: \(status.telemetry.smcBclm.map(String.init) ?? "N/A")")
            }
            return 0
        } else {
            fputs("Error: \(resp.error ?? "Probe failed")\n", stderr)
            return 1
        }
    } catch {
        fputs("Daemon offline (\(error.localizedDescription)); running local hardware probe...\n", stderr)
        do {
            let smc = try SMCClient()
            let powerUI = PowerUIClient()
            let detected = smc.detectChargeControlBackend(powerUI: powerUI)
            let adapterProbe = smc.probeAdapterCutoff(backend: detected.backend)
            let bclm = (detected.backend.isIntelBCLM) ? (try? smc.readBCLM()) : nil
            let cutoffLabel = adapterProbe.key?.rawValue ?? "none"
            let bclmSuffix = bclm.map { " | BCLM=\($0)" } ?? ""
            print("Local Probe: SMC OK | backend=\(detected.backend.rawValue)\(bclmSuffix) | cutoff=\(cutoffLabel):\(adapterProbe.capability.rawValue)")
            if !detected.supportedNativeLimits.isEmpty {
                print("PowerUI Limits: \(detected.supportedNativeLimits)")
            }
            return 0
        } catch {
            fputs("Local SMC probe failed: \(error.localizedDescription)\n", stderr)
            fputs("Hint: Try running with root privileges: sudo /usr/local/bin/voltguardd --probe-only\n", stderr)
            return 1
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let subcommand = arguments.first?.lowercased() else {
    printHelp()
    exit(0)
}
let rest = Array(arguments.dropFirst())

switch subcommand {
case "status":
    exit(runStatus(args: rest))
case "limit":
    exit(runLimit(args: rest))
case "topup":
    exit(runTopUp(args: rest))
case "pause":
    exit(runPause(args: rest))
case "sail", "sailing":
    exit(runSail(args: rest))
case "heat":
    exit(runHeat(args: rest))
case "discharge":
    exit(runDischarge(args: rest))
case "calibrate", "calibration":
    exit(runCalibrate(args: rest))
case "update":
    exit(runUpdate(args: rest))
case "reset":
    exit(runReset())
case "probe":
    exit(runProbe())
case "help", "--help", "-h":
    printHelp()
    exit(0)
case "version", "--version", "-v":
    print("voltguard \(VoltGuardPaths.version)")
    exit(0)
default:
    fputs("Unknown command: \(subcommand)\n\n", stderr)
    printHelp()
    exit(2)
}
