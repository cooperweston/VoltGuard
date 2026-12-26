import Darwin
import Foundation
import VoltGuardCore
import VoltGuardDaemonKit

private func sysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "unknown" }
    let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

private func formatProbeStatus(_ status: SMCKeyProbeStatus) -> String {
    switch status {
    case .usable(let size, let type, let bytes):
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        return "OK (size=\(size), type='\(type)', bytes=[\(hex)])"
    case .zeroSizePlaceholder(let type):
        return "ZERO-SIZE PLACEHOLDER (type='\(type)')"
    case .restrictedByOS:
        return "RESTRICTED BY OS (0xe00002c1)"
    case .notPresent:
        return "not present"
    case .error(let msg):
        return "ERROR (\(msg))"
    }
}

private func runProbeOnly() -> Int32 {
    let arch: String = {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }()
    let osVer = ProcessInfo.processInfo.operatingSystemVersionString
    let model = sysctlString("hw.model")
    let powerUI = PowerUIClient()
    let puiProbe = powerUI.probe()
    let reader = BatteryReader()
    let ioregDump = reader.readDiagnosticDump()

    print("VoltGuard Hardware Probe (v\(VoltGuardPaths.version))")
    print("============================================================")
    print("Host Arch      : \(arch)")
    print("Hardware Model : \(model)")
    print("macOS Version  : \(osVer)")
    print("Effective UID  : \(geteuid())\(geteuid() == 0 ? " (root)" : " (non-root; SMC writes/some keys require sudo)")")

    let smcOrNil = try? SMCClient()
    if let smc = smcOrNil {
        let detected = smc.detectChargeControlBackend(powerUI: powerUI)
        let adapterProbe = smc.probeAdapterCutoff(backend: detected.backend)
        let telemetry = reader.readTelemetry(
            smc: smc,
            ch0jCapability: adapterProbe.capability,
            strategy: .full,
            adapterCutoffKey: adapterProbe.key
        )

        print("SMC Connection : OK")
        print("Control Backend: \(detected.backend.displayName) [\(detected.backend.rawValue)]")
        print("Adapter Cutoff : \(adapterProbe.key?.rawValue ?? "none") (\(adapterProbe.capability.rawValue))")
        if !detected.supportedNativeLimits.isEmpty {
            print("Native Limits  : \(detected.supportedNativeLimits)")
        }

        print("\n-- SMC Key Matrix (Read-Only Probe) --")
        for (key, status) in smc.probeAllDiagnosticKeys() {
            print(String(format: "  %-5s : %@", (key as NSString).utf8String!, formatProbeStatus(status)))
        }

        print("\n-- PowerUI.framework Probe --")
        print("  Supported         : \(puiProbe.supported)")
        print("  enableMCL: present: \(puiProbe.supportsEnableMCL)")
        print("  Available Limits  : \(puiProbe.availableLimits)")
        print("  Current Limit     : \(puiProbe.currentLimit.map { "\($0)%" } ?? "n/a") (enabled=\(puiProbe.isEnabled.map(String.init) ?? "n/a"))")
        if let err = puiProbe.error {
            print("  Error             : \(err)")
        }

        print("\n-- AppleSmartBattery IORegistry Diagnostics --")
        print("  Service Present          : \(ioregDump.servicePresent)")
        print("  LegacyBatteryInfo Cur/Cap: \(ioregDump.legacyCurrent.map(String.init) ?? "nil") / \(ioregDump.legacyCapacity.map(String.init) ?? "nil")")
        print("  Top AppleRaw Cur/Max     : \(ioregDump.topAppleRawCurrentCapacity.map(String.init) ?? "nil") / \(ioregDump.topAppleRawMaxCapacity.map(String.init) ?? "nil")")
        print("  Top Nominal/Design Cap   : \(ioregDump.topNominalChargeCapacity.map(String.init) ?? "nil") / \(ioregDump.topDesignCapacity.map(String.init) ?? "nil")")
        print("  BatteryData Present      : \(ioregDump.hasBatteryData)")
        if ioregDump.hasBatteryData {
            print("  BatteryData Raw Cur/Max  : \(ioregDump.batteryDataAppleRawCurrentCapacity.map(String.init) ?? "nil") / \(ioregDump.batteryDataAppleRawMaxCapacity.map(String.init) ?? "nil")")
            print("  BatteryData Design/UI/Raw: \(ioregDump.batteryDataDesignCapacity.map(String.init) ?? "nil") / \(ioregDump.batteryDataUISoc.map(String.init) ?? "nil")% / \(ioregDump.batteryDataRawSoc.map(String.init) ?? "nil")%")
        }
        print("  PowerTelemetryData       : \(ioregDump.hasPowerTelemetryData)")
        if let rawTemp = ioregDump.temperatureRaw {
            let dk = ioregDump.temperatureDeciKelvinC.map { String(format: "%.2f°C", $0) } ?? "n/a"
            let cc = ioregDump.temperatureCentiCelsiusC.map { String(format: "%.2f°C", $0) } ?? "n/a"
            print("  Temperature Raw          : \(rawTemp) (dK->\(dk), cC->\(cc))")
        }

        print("\n-- Computed Telemetry --")
        print("  UI SoC         : \(telemetry.hasSocReading ? "\(telemetry.uiSoc)%" : "unavailable") | Raw SoC: \(telemetry.hasSocReading ? "\(telemetry.rawSoc)%" : "unavailable")")
        print(String(format: "  Capacities     : %d / %d / %d mAh (health %.1f%%)", telemetry.currentCapacityMah, telemetry.maxCapacityMah, telemetry.designCapacityMah, telemetry.healthPercent))
        print("  External Power : \(telemetry.externalConnected ? "Connected" : "Battery") | Charging: \(telemetry.isCharging ? "Yes" : "No")")
        print(String(format: "  Temperature    : %.1f °C (hasReading=%@)", telemetry.temperatureC, telemetry.hasTemperatureReading ? "true" : "false"))
        print(String(format: "  Power Flow     : Adapter %.1fW | System %.1fW | Battery %+.1fW",
                     telemetry.adapterPowerWatts, telemetry.systemPowerWatts, telemetry.batteryPowerWatts))
        if !telemetry.cellVoltagesMv.isEmpty {
            let cells = telemetry.cellVoltagesMv.map { "\($0)mV" }.joined(separator: ", ")
            print("  Cells          : [\(cells)] (delta \(telemetry.cellDeltaMv)mV)")
        }
        return 0
    } else {
        fputs("voltguardd --probe-only: AppleSMC connection failed (PowerUI supported=\(puiProbe.supported), limits=\(puiProbe.availableLimits))\n", stderr)
        return 1
    }
}

private func runReset() -> Int32 {
    do {
        let smc = try SMCClient()
        let powerUI = PowerUIClient()
        let detected = smc.detectChargeControlBackend(powerUI: powerUI)
        let adapterProbe = smc.probeAdapterCutoff(backend: detected.backend)
        let result = smc.resetHardwareToAppleDefaults(
            backend: detected.backend,
            adapterKey: adapterProbe.key,
            ch0jCapability: adapterProbe.capability,
            powerUI: powerUI
        )
        if !result.succeeded {
            let errs = [result.bclmError, result.ch0jError].compactMap { $0 }.joined(separator: "; ")
            fputs("voltguardd --reset failed: \(errs)\n", stderr)
            return 1
        }
        let cutoffLabel = adapterProbe.key?.rawValue ?? "AC cutoff"
        let ch0jNote: String
        switch result.ch0jStatus {
        case .verifiedZero:
            ch0jNote = "\(cutoffLabel)=0 (verified)"
        case .notPresent:
            ch0jNote = "\(cutoffLabel)=not present"
        case .restrictedUnverified:
            ch0jNote = "\(cutoffLabel)=restricted by macOS (unverified)"
        case .failed:
            ch0jNote = "\(cutoffLabel)=failed"
        }
        let chargeNote = detected.backend.isIntelBCLM
            ? "BCLM=100 (verified)"
            : "\(detected.backend.shortBadgeLabel) reset (verified)"
        print("VoltGuard hardware reset complete: \(chargeNote), \(ch0jNote)")
        return 0
    } catch {
        fputs("voltguardd --reset failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func printUsage() {
    print("""
    voltguardd v\(VoltGuardPaths.version) — VoltGuard SMC Battery Charge Limiter Daemon

    Usage:
      voltguardd               Run the daemon (normally managed by launchd)
      voltguardd --probe-only  Probe SMC BCLM / CH0J capability and exit
      voltguardd --reset       Reset SMC to Apple defaults (CH0J=0, BCLM=100) and exit
      voltguardd --version     Print version and exit
      voltguardd --help        Show this help message
    """)
}

// Ignore SIGPIPE so disconnected IPC clients cannot terminate the daemon.
signal(SIGPIPE, SIG_IGN)

let args = Array(CommandLine.arguments.dropFirst())
if let first = args.first {
    switch first {
    case "--probe-only":
        exit(runProbeOnly())
    case "--reset":
        exit(runReset())
    case "--version", "-v":
        print("voltguardd \(VoltGuardPaths.version)")
        exit(0)
    case "--help", "-h":
        printUsage()
        exit(0)
    default:
        fputs("Unknown option: \(first)\n", stderr)
        printUsage()
        exit(2)
    }
}

// Trap SIGINT and SIGTERM before hardware startup so termination signals can always run clean shutdown.
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

let service: DaemonService
do {
    service = try DaemonService()
} catch {
    DaemonLogger.error("Fatal initialization error: \(error.localizedDescription)")
    exit(1)
}

let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigIntSource.setEventHandler {
    service.shutdown(reason: "SIGINT")
    exit(0)
}
sigIntSource.resume()

let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigTermSource.setEventHandler {
    service.shutdown(reason: "SIGTERM")
    exit(0)
}
sigTermSource.resume()

do {
    try service.start()
} catch {
    DaemonLogger.error("Fatal startup error: \(error.localizedDescription)")
    service.shutdown(reason: "startupFailure")
    exit(1)
}

dispatchMain()
