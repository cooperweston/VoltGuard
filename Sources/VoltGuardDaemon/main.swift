import Foundation
import VoltGuardCore

private func runProbeOnly() -> Int32 {
    do {
        let smc = try SMCClient()
        let ch0jCap = smc.probeCH0J()
        let bclm = try? smc.readBCLM()
        let ch0j = (ch0jCap == .supported) ? (try? smc.readCH0J()) : nil
        let telemetry = BatteryReader().readTelemetry(smc: smc, ch0jCapability: ch0jCap)

        print("VoltGuard Hardware Probe (v\(VoltGuardPaths.version))")
        print("----------------------------------------")
        print("SMC Connection : OK")
        print("SMC BCLM       : \(bclm.map(String.init) ?? "unreadable")")
        print("SMC CH0J Cap   : \(ch0jCap.rawValue)")
        print("SMC CH0J Raw   : \(ch0j.map(String.init) ?? "n/a")")
        print("UI SoC         : \(telemetry.uiSoc)%")
        print("Raw SoC        : \(telemetry.rawSoc)%")
        print("External Power : \(telemetry.externalConnected ? "Connected" : "Battery")")
        print("Charging       : \(telemetry.isCharging ? "Yes" : "No")")
        print(String(format: "Temperature    : %.1f °C", telemetry.temperatureC))
        print(String(format: "Power Flow     : Adapter %.1fW | System %.1fW | Battery %+.1fW",
                     telemetry.adapterPowerWatts, telemetry.systemPowerWatts, telemetry.batteryPowerWatts))
        if !telemetry.cellVoltagesMv.isEmpty {
            let cells = telemetry.cellVoltagesMv.map { "\($0)mV" }.joined(separator: ", ")
            print("Cells          : [\(cells)] (delta \(telemetry.cellDeltaMv)mV)")
        }
        return 0
    } catch {
        fputs("voltguardd --probe-only failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func runReset() -> Int32 {
    do {
        let smc = try SMCClient()
        let cap = smc.probeCH0J()
        let result = smc.resetToAppleDefaults(ch0jCapability: cap)
        if !result.succeeded {
            let errs = [result.bclmError, result.ch0jError].compactMap { $0 }.joined(separator: "; ")
            fputs("voltguardd --reset failed: \(errs)\n", stderr)
            return 1
        }
        let ch0jNote: String
        switch result.ch0jStatus {
        case .verifiedZero:
            ch0jNote = "CH0J=0 (verified)"
        case .notPresent:
            ch0jNote = "CH0J=not present"
        case .restrictedUnverified:
            ch0jNote = "CH0J=restricted by macOS (unverified)"
        case .failed:
            ch0jNote = "CH0J=failed"
        }
        print("VoltGuard SMC reset complete: BCLM=100 (verified), \(ch0jNote)")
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
