import Foundation
import IOKit
import IOKit.pwr_mgt
import VoltGuardCore

final class DaemonService: @unchecked Sendable {
    private let stateQueue = DispatchQueue(label: "com.voltguard.daemon.state", qos: .userInitiated)
    private let startedAt = Date()

    private let smc: SMCClient
    private let batteryReader = BatteryReader()
    private let controller = BatteryController()

    private var config: VoltGuardConfig
    private var runtimeState = ControllerRuntimeState()
    private var ch0jCapability: CH0JCapability = .unknown
    private var ch0jActive = false
    private var isSleeping = false

    private var lastTelemetry = BatteryTelemetry()
    private var lastDecision: ControllerDecision?

    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false

    private var timer: DispatchSourceTimer?
    private var powerWatcher: PowerWatcher?
    private var ipcServer: IPCServer?

    init() throws {
        self.smc = try SMCClient()
        self.config = ConfigStore.loadOrCreateDefault()
    }

    func start() throws {
        stateQueue.sync {
            self.ch0jCapability = self.smc.probeCH0J()
            DaemonLogger.info("Hardware probe complete: CH0J capability = \(self.ch0jCapability.rawValue)")

            if let bclm = try? self.smc.readBCLM() {
                DaemonLogger.info("Initial SMC BCLM = \(bclm)")
            } else {
                DaemonLogger.warn("Could not read initial SMC BCLM")
            }

            if self.ch0jCapability == .supported, let ch0j = try? self.smc.readCH0J() {
                self.ch0jActive = (ch0j != 0)
                DaemonLogger.info("Initial SMC CH0J = \(ch0j)")
            }

            self.runControlCycleLocked(forceReapply: true, reason: "startup")
        }

        // Start 3-second periodic control timer on stateQueue.
        let controlTimer = DispatchSource.makeTimerSource(queue: stateQueue)
        controlTimer.schedule(deadline: .now() + .seconds(3), repeating: .seconds(3), leeway: .milliseconds(250))
        controlTimer.setEventHandler { [weak self] in
            self?.runControlCycleLocked(forceReapply: false, reason: "periodic")
        }
        self.timer = controlTimer
        controlTimer.resume()

        // Register macOS sleep/wake notifications.
        let watcher = PowerWatcher(
            onWillSleep: { [weak self] in
                self?.handleSystemWillSleep()
            },
            onWake: { [weak self] in
                self?.handleSystemWake()
            }
        )
        self.powerWatcher = watcher
        watcher.start()

        // Start Unix domain socket IPC server.
        let server = IPCServer(socketPath: VoltGuardPaths.socketPath) { [weak self] command in
            guard let self else {
                return IPCResponse(ok: false, error: "Daemon shutting down")
            }
            return self.handleIPCCommand(command)
        }
        try server.start()
        self.ipcServer = server

        DaemonLogger.info("voltguardd v\(VoltGuardPaths.version) started (pid=\(getpid()))")
    }

    func shutdown(reason: String) {
        DaemonLogger.info("Shutting down voltguardd (\(reason))...")

        timer?.cancel()
        timer = nil

        powerWatcher?.stop()
        powerWatcher = nil

        ipcServer?.stop()
        ipcServer = nil

        stateQueue.sync {
            // Immediately clear CH0J for hardware safety; leave BCLM intact so user's cap persists across reboot.
            if self.ch0jActive || self.ch0jCapability == .supported {
                if let raw = try? self.smc.readCH0J(), raw != 0 {
                    do {
                        try self.smc.writeCH0J(false)
                        DaemonLogger.info("Cleared SMC CH0J=0 on shutdown")
                    } catch {
                        DaemonLogger.error("Failed to clear SMC CH0J on shutdown: \(error.localizedDescription)")
                    }
                } else if self.ch0jActive {
                    try? self.smc.writeCH0J(false)
                    DaemonLogger.info("Cleared SMC CH0J=0 on shutdown")
                }
            }
            self.ch0jActive = false
            self.releaseSleepAssertionLocked()
        }

        DaemonLogger.info("voltguardd shutdown complete (BCLM preserved).")
    }

    // MARK: - Sleep / Wake Handlers

    private func handleSystemWillSleep() {
        stateQueue.sync {
            self.isSleeping = true

            // Immediately turn off CH0J for hardware safety before sleep.
            self.clearCH0JLocked(reason: "systemWillSleep")

            // Release any PreventUserIdleSystemSleep assertion.
            self.releaseSleepAssertionLocked()

            // Re-apply BCLM if enforceOnSleepWake is enabled.
            if self.config.enforceOnSleepWake {
                self.runControlCycleLocked(forceReapply: true, reason: "systemWillSleep")
            }
        }
    }

    private func handleSystemWake() {
        stateQueue.sync {
            self.isSleeping = false
            let force = self.config.enforceOnSleepWake
            self.runControlCycleLocked(forceReapply: force, reason: "systemWake")
        }
    }

    // MARK: - IPC Command Handling

    private func handleIPCCommand(_ command: IPCCommand) -> IPCResponse {
        stateQueue.sync {
            switch command {
            case .getStatus:
                let freshTelemetry = self.batteryReader.readTelemetry(
                    smc: self.smc,
                    ch0jCapability: self.ch0jCapability
                )
                self.lastTelemetry = freshTelemetry
                if self.lastDecision == nil {
                    self.runControlCycleLocked(forceReapply: false, reason: "getStatus-init")
                }
                return IPCResponse(ok: true, status: self.buildStatusLocked())

            case .updateConfig(let newConfig):
                let clamped = newConfig.clamped()
                let disablingDischarge = (clamped.dischargeTargetUI == nil && !clamped.calibration.isActive)
                self.config = clamped
                if disablingDischarge && self.ch0jActive {
                    self.clearCH0JLocked(reason: "updateConfig")
                }
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "updateConfig")
                return IPCResponse(ok: true, status: self.buildStatusLocked(), message: "Configuration updated")

            case .setChargeLimit(let limit):
                self.config.enabled = true
                self.config.chargeLimitUI = limit
                self.config.pauseChargingActive = false
                self.config.topUpActive = false
                self.config.dischargeTargetUI = nil
                self.config = self.config.clamped()
                self.runtimeState.pausedBaselineSoc = nil
                if self.ch0jActive {
                    self.clearCH0JLocked(reason: "setChargeLimit")
                }
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "setChargeLimit")
                return IPCResponse(
                    ok: true,
                    status: self.buildStatusLocked(),
                    message: "Charge limit set to \(self.config.chargeLimitUI)% (target BCLM \(self.config.effectiveHardwareLimitForTarget))"
                )

            case .setTopUp(let enabled):
                self.config.topUpActive = enabled
                if enabled {
                    self.config.enabled = true
                    self.config.pauseChargingActive = false
                    self.config.dischargeTargetUI = nil
                    self.runtimeState.pausedBaselineSoc = nil
                    if self.ch0jActive {
                        self.clearCH0JLocked(reason: "setTopUp")
                    }
                }
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "setTopUp")
                return IPCResponse(
                    ok: true,
                    status: self.buildStatusLocked(),
                    message: enabled ? "Top Up to 100% enabled" : "Top Up disabled"
                )

            case .setPauseCharging(let enabled):
                self.config.pauseChargingActive = enabled
                self.runtimeState.pausedBaselineSoc = nil
                if enabled {
                    self.config.enabled = true
                    self.config.topUpActive = false
                    self.config.dischargeTargetUI = nil
                    if self.ch0jActive {
                        self.clearCH0JLocked(reason: "setPauseCharging")
                    }
                }
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "setPauseCharging")
                return IPCResponse(
                    ok: true,
                    status: self.buildStatusLocked(),
                    message: enabled ? "Charging paused on wall power" : "Charging pause disabled"
                )

            case .startDischarge(let target):
                self.config.enabled = true
                self.config.dischargeTargetUI = target
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config = self.config.clamped()
                self.runtimeState.pausedBaselineSoc = nil
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "startDischarge")
                let targetVal = self.config.dischargeTargetUI ?? target
                let note = self.ch0jCapability == .supported
                    ? "Discharging to \(targetVal)% via SMC CH0J"
                    : "Discharge target set to \(targetVal)% (CH0J unavailable: unplug charger to discharge)"
                return IPCResponse(ok: true, status: self.buildStatusLocked(), message: note)

            case .stopDischarge:
                self.config.dischargeTargetUI = nil
                self.clearCH0JLocked(reason: "stopDischarge")
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "stopDischarge")
                return IPCResponse(ok: true, status: self.buildStatusLocked(), message: "Discharge stopped")

            case .startCalibration(let holdSeconds):
                let safeHold = max(0, holdSeconds)
                self.config.enabled = true
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config.dischargeTargetUI = nil
                self.config.calibration = CalibrationState(
                    phase: .chargingTo100,
                    phaseStartedAt: Date(),
                    holdDurationSeconds: safeHold,
                    needsManualUnplug: false
                )
                self.runtimeState.pausedBaselineSoc = nil
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "startCalibration")
                return IPCResponse(
                    ok: true,
                    status: self.buildStatusLocked(),
                    message: "Battery calibration started (hold duration: \(safeHold)s)"
                )

            case .stopCalibration:
                self.config.calibration = CalibrationState(phase: .idle)
                self.clearCH0JLocked(reason: "stopCalibration")
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "stopCalibration")
                return IPCResponse(ok: true, status: self.buildStatusLocked(), message: "Battery calibration stopped")

            case .resetToDefaults:
                self.smc.resetToAppleDefaults()
                self.ch0jActive = false
                self.config.enabled = false
                self.config.chargeLimitUI = 100
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config.dischargeTargetUI = nil
                self.config.calibration = CalibrationState(phase: .idle)
                self.runtimeState = ControllerRuntimeState()
                self.releaseSleepAssertionLocked()
                self.saveConfigLocked()
                self.runControlCycleLocked(forceReapply: false, reason: "resetToDefaults")
                DaemonLogger.info("Reset SMC and config to Apple defaults (BCLM=100, CH0J=0)")
                return IPCResponse(
                    ok: true,
                    status: self.buildStatusLocked(),
                    message: "Reset to Apple defaults (BCLM=100, CH0J=0, limiter disabled)"
                )

            case .probeHardware:
                self.ch0jCapability = self.smc.probeCH0J()
                let bclmVal = try? self.smc.readBCLM()
                let ch0jVal = (self.ch0jCapability == .supported) ? (try? self.smc.readCH0J()) : nil
                let telemetry = self.batteryReader.readTelemetry(
                    smc: self.smc,
                    ch0jCapability: self.ch0jCapability
                )
                self.lastTelemetry = telemetry
                if let ch0jVal {
                    self.ch0jActive = (ch0jVal != 0)
                }

                let bclmDesc = bclmVal.map(String.init) ?? "unreadable"
                let ch0jDesc = ch0jVal.map(String.init) ?? "n/a"
                let diag = "Hardware Probe: BCLM=\(bclmDesc), CH0J capability=\(self.ch0jCapability.rawValue) (raw=\(ch0jDesc)), UI SoC=\(telemetry.uiSoc)%, Raw SoC=\(telemetry.rawSoc)%, Temp=\(String(format: "%.1f", telemetry.temperatureC))°C"
                DaemonLogger.info(diag)
                return IPCResponse(ok: true, status: self.buildStatusLocked(), message: diag)
            }
        }
    }

    // MARK: - Control Loop (stateQueue only)

    private func runControlCycleLocked(forceReapply: Bool, reason: String) {
        var telemetry = batteryReader.readTelemetry(smc: smc, ch0jCapability: ch0jCapability)

        let decision = controller.evaluate(
            telemetry: telemetry,
            config: config,
            state: runtimeState,
            ch0jCapability: ch0jCapability,
            isSleeping: isSleeping,
            now: Date(),
            calendar: .current
        )

        if decision.updatedConfig != config {
            config = decision.updatedConfig.clamped()
            saveConfigLocked()
        }
        runtimeState = decision.updatedState

        // Apply BCLM only when changed (or explicitly forced on startup/sleep/wake).
        let currentBclm: UInt8? = {
            if let b = telemetry.smcBclm {
                return UInt8(clamping: b)
            }
            return try? smc.readBCLM()
        }()

        if forceReapply || currentBclm != decision.targetBclm {
            do {
                try smc.writeBCLM(decision.targetBclm)
                telemetry.smcBclm = Int(decision.targetBclm)
                DaemonLogger.info(
                    "Applied SMC BCLM: \(currentBclm.map(String.init) ?? "?") -> \(decision.targetBclm) " +
                    "[reason=\(reason), mode=\(decision.mode.rawValue), uiSoC=\(telemetry.uiSoc)%, rawSoC=\(telemetry.rawSoc)%]"
                )
            } catch {
                DaemonLogger.error("Failed writing SMC BCLM=\(decision.targetBclm) [\(reason)]: \(error.localizedDescription)")
            }
        }

        // Apply CH0J only when supported and changed; always allow clearing CH0J for safety.
        let currentCh0jBool: Bool = {
            if let raw = telemetry.smcCh0j {
                return raw != 0
            }
            if ch0jCapability == .supported, let raw = try? smc.readCH0J() {
                return raw != 0
            }
            return ch0jActive
        }()

        let desiredCh0j = (!isSleeping && ch0jCapability == .supported) ? decision.targetCh0j : false
        if desiredCh0j {
            if forceReapply || !currentCh0jBool {
                do {
                    try smc.writeCH0J(true)
                    ch0jActive = true
                    telemetry.smcCh0j = 1
                    DaemonLogger.info("Applied SMC CH0J=1 [reason=\(reason), mode=\(decision.mode.rawValue)]")
                } catch {
                    DaemonLogger.error("Failed enabling SMC CH0J=1 [\(reason)]: \(error.localizedDescription)")
                }
            } else {
                ch0jActive = true
            }
        } else {
            if currentCh0jBool || ch0jActive {
                clearCH0JLocked(reason: reason)
                telemetry.smcCh0j = 0
            }
        }

        // Manage IOPM sleep assertion.
        let shouldPreventSleep = decision.preventSleep && !isSleeping
        updateSleepAssertionLocked(
            preventSleep: shouldPreventSleep,
            reason: "VoltGuard: \(decision.mode.displayTitle)"
        )

        lastTelemetry = telemetry
        lastDecision = decision
    }

    private func clearCH0JLocked(reason: String) {
        guard ch0jActive || ch0jCapability == .supported else {
            ch0jActive = false
            return
        }

        let needsWrite: Bool
        if ch0jActive {
            needsWrite = true
        } else if let raw = try? smc.readCH0J(), raw != 0 {
            needsWrite = true
        } else {
            needsWrite = false
        }

        if needsWrite {
            do {
                try smc.writeCH0J(false)
                DaemonLogger.info("Cleared SMC CH0J=0 [reason=\(reason)]")
            } catch {
                DaemonLogger.error("Failed clearing SMC CH0J=0 [\(reason)]: \(error.localizedDescription)")
            }
        }
        ch0jActive = false
    }

    private func saveConfigLocked() {
        do {
            try ConfigStore.save(config)
        } catch {
            DaemonLogger.error("Failed to persist config to \(VoltGuardPaths.configPath): \(error.localizedDescription)")
        }
    }

    private func updateSleepAssertionLocked(preventSleep: Bool, reason: String) {
        if preventSleep {
            guard !hasSleepAssertion else { return }
            var id: IOPMAssertionID = 0
            let ret = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            if ret == kIOReturnSuccess {
                sleepAssertionID = id
                hasSleepAssertion = true
                DaemonLogger.info("Acquired PreventUserIdleSystemSleep assertion (id=\(id)): \(reason)")
            } else {
                DaemonLogger.warn("IOPMAssertionCreateWithName failed (IOReturn=\(ret))")
            }
        } else {
            releaseSleepAssertionLocked()
        }
    }

    private func releaseSleepAssertionLocked() {
        guard hasSleepAssertion else { return }
        let id = sleepAssertionID
        let ret = IOPMAssertionRelease(id)
        hasSleepAssertion = false
        sleepAssertionID = 0
        if ret == kIOReturnSuccess {
            DaemonLogger.info("Released PreventUserIdleSystemSleep assertion (id=\(id))")
        } else {
            DaemonLogger.warn("IOPMAssertionRelease failed for id=\(id) (IOReturn=\(ret))")
        }
    }

    private func buildStatusLocked() -> DaemonStatus {
        let decision = lastDecision
        let mode = decision?.mode ?? (config.enabled ? .holdingOnAC : .disabled)
        let targetBclm = Int(decision?.targetBclm ?? config.effectiveHardwareLimitForTarget)
        let statusNote = decision?.statusNote ?? ""

        return DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: getpid(),
            uptimeSeconds: max(0, Int(Date().timeIntervalSince(startedAt))),
            telemetry: lastTelemetry,
            config: config,
            mode: mode,
            targetBclm: targetBclm,
            sailingHolding: runtimeState.sailingHolding,
            heatPaused: runtimeState.heatPaused,
            ch0jCapability: ch0jCapability,
            ch0jActive: ch0jActive,
            statusNote: statusNote
        )
    }
}
