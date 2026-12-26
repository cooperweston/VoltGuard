import Foundation
import IOKit
import IOKit.pwr_mgt
import notify
import VoltGuardCore

public struct DaemonConfiguration: Sendable {
    public var socketPath: String
    public var socketMode: mode_t
    public var configPath: String
    public var runtimeStatePath: String
    public var supportDir: String
    public var enableSleepAssertions: Bool
    public var enableDarwinNotify: Bool
    public var authorizeMutation: (@Sendable (uid_t, gid_t) -> Bool)?

    public init(
        socketPath: String = VoltGuardPaths.socketPath,
        socketMode: mode_t = 0o666,
        configPath: String = VoltGuardPaths.configPath,
        runtimeStatePath: String = VoltGuardPaths.runtimeStatePath,
        supportDir: String = VoltGuardPaths.supportDir,
        enableSleepAssertions: Bool = true,
        enableDarwinNotify: Bool = true,
        authorizeMutation: (@Sendable (uid_t, gid_t) -> Bool)? = nil
    ) {
        self.socketPath = socketPath
        self.socketMode = socketMode
        self.configPath = configPath
        self.runtimeStatePath = runtimeStatePath
        self.supportDir = supportDir
        self.enableSleepAssertions = enableSleepAssertions
        self.enableDarwinNotify = enableDarwinNotify
        self.authorizeMutation = authorizeMutation
    }
}

public final class DaemonService: @unchecked Sendable {
    public typealias PowerWatcherFactory = (
        _ onWillSleep: @escaping @Sendable () -> Void,
        _ onWake: @escaping @Sendable () -> Void,
        _ onPowerSourceChanged: @escaping @Sendable () -> Void
    ) -> any PowerWatching

    private let stateQueue = DispatchQueue(label: "com.voltguard.daemon.state", qos: .userInteractive)
    private let startedAtNs = DispatchTime.now().uptimeNanoseconds
    private let pid = getpid()

    private let configuration: DaemonConfiguration
    private let controller = BatteryController()
    private let telemetryService: TelemetryService
    private let enforcer: HardwareEnforcer
    private var persistence: PersistenceCoordinator!
    private let powerWatcherFactory: PowerWatcherFactory

    private var config: VoltGuardConfig
    private var configRevision: UInt64 = 1
    private var runtimeState: ControllerRuntimeState
    private var isSleeping = false
    private var isShuttingDown = false
    private var powerWatcherReady = false
    private var lastPersistenceError: String?

    private var lastDecision: ControllerDecision?
    private var cachedStatusPayload: Data?
    private var cachedStatusUptimeSec: Int = -1

    private struct NotificationFingerprint: Equatable {
        var configRevision: UInt64
        var mode: OperatingMode
        var uiSoc: Int
        var externalConnected: Bool
        var isCharging: Bool
        var sailingHolding: Bool
        var heatPaused: Bool
        var targetBclm: Int
        var lastHardwareError: String?
        var calibrationPhase: CalibrationPhase
    }
    private var lastNotifiedFingerprint: NotificationFingerprint?

    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false

    private var timer: DispatchSourceTimer?
    private var powerWatcher: (any PowerWatching)?
    private var ipcServer: IPCServer?

    public init(
        configuration: DaemonConfiguration = DaemonConfiguration(),
        smc: (any SMCControlling)? = nil,
        powerUI: (any PowerUIControlling)? = nil,
        batteryReader: any BatteryReading = BatteryReader(),
        powerWatcherFactory: PowerWatcherFactory? = nil
    ) throws {
        self.configuration = configuration
        let resolvedSMC = try smc ?? SMCClient()
        let resolvedPowerUI = powerUI ?? PowerUIClient()
        self.telemetryService = TelemetryService(reader: batteryReader)
        self.enforcer = HardwareEnforcer(smc: resolvedSMC, powerUI: resolvedPowerUI)
        self.powerWatcherFactory = powerWatcherFactory ?? { onWillSleep, onWake, onPowerSourceChanged in
            PowerWatcher(
                onWillSleep: onWillSleep,
                onWake: onWake,
                onPowerSourceChanged: onPowerSourceChanged
            )
        }
        self.config = ConfigStore.loadOrCreateDefault(
            configPath: configuration.configPath,
            supportDir: configuration.supportDir
        )
        self.runtimeState = ConfigStore.loadRuntimeState(path: configuration.runtimeStatePath)
        self.persistence = PersistenceCoordinator(
            configPath: configuration.configPath,
            runtimeStatePath: configuration.runtimeStatePath,
            supportDir: configuration.supportDir
        ) { [weak self] err in
            guard let self else { return }
            self.stateQueue.async { [weak self] in
                guard let self, !self.isShuttingDown else { return }
                if self.lastPersistenceError != err {
                    self.lastPersistenceError = err
                    self.cachedStatusPayload = nil
                }
            }
        }
    }

    public func start() throws {
        // Register sleep/wake protection BEFORE touching hardware so AC cutoff can never
        // be enabled without an active sleep cleanup path.
        let watcher = powerWatcherFactory(
            { [weak self] in self?.handleSystemWillSleep() },
            { [weak self] in self?.handleSystemWake() },
            { [weak self] in self?.handlePowerSourceChanged() }
        )
        self.powerWatcher = watcher
        let watcherReady = watcher.start()

        stateQueue.sync {
            self.powerWatcherReady = watcherReady
            self.enforcer.probeInitialHardware(powerWatcherReady: watcherReady)
            self.enforcer.recoverStartupAdapterCutoffIfNeeded(
                powerWatcherReady: watcherReady,
                config: self.config
            )

            self.runControlCycleLocked(forceReapply: true, reason: "startup", forceFullSMC: false)

            let controlTimer = DispatchSource.makeTimerSource(queue: self.stateQueue)
            controlTimer.setEventHandler { [weak self] in
                self?.runPeriodicTickLocked()
            }
            self.timer = controlTimer
            self.rescheduleControlTimerLocked()
            controlTimer.resume()
        }

        let server = IPCServer(
            socketPath: configuration.socketPath,
            socketMode: configuration.socketMode,
            authorizeMutation: configuration.authorizeMutation
        ) { [weak self] command in
            guard let self else {
                return VoltGuardCodec.encodeResponse(
                    IPCResponse(ok: false, error: "Daemon shutting down"),
                    appendNewline: true
                )
            }
            return self.handleIPCCommand(command)
        }
        try server.start()
        self.ipcServer = server

        DaemonLogger.info("voltguardd v\(VoltGuardPaths.version) started (pid=\(pid))")
    }

    public func shutdown(reason: String) {
        let alreadyShuttingDown: Bool = stateQueue.sync {
            if self.isShuttingDown {
                return true
            }
            self.isShuttingDown = true
            self.timer?.cancel()
            self.timer = nil

            // Clear AC cutoff BEFORE stopping PowerWatcher so a sleep notification arriving
            // during shutdown cannot proceed with an active cutoff.
            if self.enforcer.ch0jHardwareState != .inactive || self.enforcer.ch0jPendingRecovery || self.enforcer.ch0jCapability == .supported {
                if !self.enforcer.clearAdapterCutoff(reason: "shutdown") {
                    DaemonLogger.error("CRITICAL: Unable to verify SMC AC cutoff=0 on shutdown")
                }
            }
            self.releaseSleepAssertionLocked()
            self.persistence.scheduleSave(runtimeState: self.runtimeState)
            return false
        }
        guard !alreadyShuttingDown else { return }

        DaemonLogger.info("Shutting down voltguardd (\(reason))...")

        ipcServer?.stop()
        ipcServer = nil

        powerWatcher?.stop()
        powerWatcher = nil

        persistence.flushSync()
        DaemonLogger.info("voltguardd shutdown complete (BCLM preserved).")
    }

    // MARK: - Sleep / Wake / Power-Source Handlers

    private func handleSystemWillSleep() {
        let proceeded: Bool = stateQueue.sync {
            guard !self.isShuttingDown else { return false }
            self.isSleeping = true
            _ = self.enforcer.clearAdapterCutoff(reason: "systemWillSleep")
            self.releaseSleepAssertionLocked()

            if self.config.enforceOnSleepWake {
                self.runControlCycleLocked(forceReapply: true, reason: "systemWillSleep", forceFullSMC: false)
            }
            self.persistence.scheduleSave(runtimeState: self.runtimeState)
            return true
        }
        guard proceeded else { return }
        persistence.flushSync()
    }

    private func handleSystemWake() {
        stateQueue.sync {
            guard !self.isShuttingDown else { return }
            self.isSleeping = false
            self.telemetryService.invalidateFreshness()
            self.cachedStatusPayload = nil
            self.runControlCycleLocked(forceReapply: self.config.enforceOnSleepWake, reason: "systemWake", forceFullSMC: false)
        }
    }

    private func handlePowerSourceChanged() {
        stateQueue.async { [weak self] in
            guard let self, !self.isShuttingDown, !self.isSleeping else { return }
            self.telemetryService.invalidateFreshness()
            self.cachedStatusPayload = nil
            self.runControlCycleLocked(forceReapply: false, reason: "powerSourceChanged", forceFullSMC: false)
        }
    }

    // MARK: - IPC Command Handling

    private func handleIPCCommand(_ command: IPCCommand) -> Data {
        stateQueue.sync {
            guard !self.isShuttingDown else {
                return VoltGuardCodec.encodeResponse(
                    IPCResponse(ok: false, error: "Daemon shutting down"),
                    appendNewline: true
                )
            }
            let nowNs = DispatchTime.now().uptimeNanoseconds

            switch command {
            case .getMenuBarStatus:
                if self.telemetryService.refreshForMenuBarIfNeeded(
                    nowNs: nowNs,
                    hasDecision: self.lastDecision != nil,
                    smc: self.enforcer.smc,
                    enforcer: self.enforcer
                ) {
                    self.cachedStatusPayload = nil
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getMenuBarStatus-init", forceFullSMC: false)
                    } else {
                        self.notifyClientsIfChangedLocked()
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .getMenuBarPowerStatus:
                if self.telemetryService.refreshForMenuBarPowerIfNeeded(
                    nowNs: nowNs,
                    hasDecision: self.lastDecision != nil,
                    smc: self.enforcer.smc,
                    enforcer: self.enforcer
                ) {
                    self.cachedStatusPayload = nil
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getMenuBarPowerStatus-init", forceFullSMC: false)
                    } else {
                        self.notifyClientsIfChangedLocked()
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .getStatus:
                if self.telemetryService.refreshFullIfNeeded(
                    nowNs: nowNs,
                    hasDecision: self.lastDecision != nil,
                    smc: self.enforcer.smc,
                    enforcer: self.enforcer
                ) {
                    self.cachedStatusPayload = nil
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getStatus-init", forceFullSMC: false, reuseCurrentTelemetry: true)
                    } else {
                        self.notifyClientsIfChangedLocked()
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .updateConfig(let newConfig):
                var clamped = newConfig.clamped()
                let previousLimit = self.config.chargeLimitUI
                if self.config.calibration.isActive && clamped.calibration.isActive {
                    clamped.calibration = self.config.calibration
                }
                let disablingDischarge = (clamped.dischargeTargetUI == nil && !clamped.calibration.isActive)
                self.config = clamped
                if clamped.chargeLimitUI > previousLimit {
                    self.runtimeState.sailingHolding = false
                }
                self.bumpRevisionLocked()
                if disablingDischarge && self.enforcer.ch0jActive {
                    _ = self.enforcer.clearAdapterCutoff(reason: "updateConfig")
                }
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "updateConfig",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                return self.encodeMutationResponseLocked(successMessage: "Configuration updated", hardwareError: hwErr, nowNs: nowNs)

            case .patchConfig(let patch):
                if let expected = patch.expectedRevision, expected != self.configRevision {
                    return self.encodeErrorResponseLocked(
                        error: "Configuration changed concurrently (revision \(self.configRevision)); please retry.",
                        nowNs: nowNs
                    )
                }
                let wasEnabled = self.config.enabled
                let previousLimit = self.config.chargeLimitUI
                if let v = patch.enabled { self.config.enabled = v }
                if let v = patch.chargeLimitUI { self.config.chargeLimitUI = v }
                if let v = patch.hardwareOffset { self.config.hardwareOffset = v }
                if let v = patch.sailingModeEnabled { self.config.sailingModeEnabled = v }
                if let v = patch.sailingLowerBoundUI {
                    self.config.sailingLowerBoundUI = v
                    self.config.sailingDifference = max(
                        VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound,
                        min(VoltGuardConfig.Limits.sailingDifferenceRange.upperBound, self.config.chargeLimitUI - v)
                    )
                } else if let v = patch.sailingDifference {
                    self.config.sailingDifference = v
                    self.config.sailingLowerBoundUI = nil
                }
                if let v = patch.heatProtectionEnabled { self.config.heatProtectionEnabled = v }
                if let v = patch.heatProtectionMaxTempC { self.config.heatProtectionMaxTempC = v }
                if let v = patch.heatProtectionResumeTempC { self.config.heatProtectionResumeTempC = v }
                if let v = patch.topUpAutoRevertMinutes { self.config.topUpAutoRevertMinutes = v }
                if let v = patch.enforceOnSleepWake { self.config.enforceOnSleepWake = v }
                if let v = patch.preventSleepDuringActiveOps { self.config.preventSleepDuringActiveOps = v }
                self.config = self.config.clamped()
                if self.config.chargeLimitUI > previousLimit {
                    self.runtimeState.sailingHolding = false
                }
                if !wasEnabled && self.config.enabled {
                    self.runtimeState.lastScheduleEvaluationAt = Date()
                }
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "patchConfig",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                return self.encodeMutationResponseLocked(successMessage: "Settings updated", hardwareError: hwErr, nowNs: nowNs)

            case .upsertSchedule(let schedule):
                var sanitized = schedule
                sanitized.hour = max(0, min(23, sanitized.hour))
                sanitized.minute = max(0, min(59, sanitized.minute))
                sanitized.weekdays = Array(Set(sanitized.weekdays.filter { (1...7).contains($0) })).sorted()
                if let lim = sanitized.limitValue {
                    sanitized.limitValue = max(VoltGuardConfig.Limits.chargeLimitRange.lowerBound,
                                               min(VoltGuardConfig.Limits.chargeLimitRange.upperBound, lim))
                }
                if let hold = sanitized.holdDurationSeconds {
                    sanitized.holdDurationSeconds = max(0, hold)
                }
                if let idx = self.config.schedules.firstIndex(where: { $0.id == sanitized.id }) {
                    self.config.schedules[idx] = sanitized
                } else {
                    self.config.schedules.append(sanitized)
                }
                self.runtimeState.lastScheduleEvaluationAt = Date()
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                self.cachedStatusPayload = nil
                self.notifyClientsIfChangedLocked()
                self.rescheduleControlTimerLocked()
                return self.encodeResponseLocked(message: "Schedule saved", nowNs: nowNs)

            case .toggleSchedule(let id, let enabled):
                guard let idx = self.config.schedules.firstIndex(where: { $0.id == id }) else {
                    return self.encodeErrorResponseLocked(error: "Schedule not found", nowNs: nowNs)
                }
                self.config.schedules[idx].enabled = enabled
                if enabled {
                    self.runtimeState.lastScheduleEvaluationAt = Date()
                }
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                self.cachedStatusPayload = nil
                self.notifyClientsIfChangedLocked()
                self.rescheduleControlTimerLocked()
                return self.encodeResponseLocked(message: enabled ? "Schedule enabled" : "Schedule disabled", nowNs: nowNs)

            case .deleteSchedule(let id):
                self.config.schedules.removeAll { $0.id == id }
                self.runtimeState.lastFiredScheduleOccurrences.removeValue(forKey: id.uuidString)
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                self.persistence.scheduleSave(runtimeState: self.runtimeState)
                self.cachedStatusPayload = nil
                self.notifyClientsIfChangedLocked()
                self.rescheduleControlTimerLocked()
                return self.encodeResponseLocked(message: "Schedule deleted", nowNs: nowNs)

            case .setChargeLimit(let limit):
                self.config.enabled = true
                self.config.chargeLimitUI = limit
                self.config.pauseChargingActive = false
                self.config.topUpActive = false
                self.config.dischargeTargetUI = nil
                self.config = self.config.clamped()
                self.runtimeState.sailingHolding = false
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.topUpReachedFullAt = nil
                self.bumpRevisionLocked()
                if self.enforcer.ch0jActive {
                    _ = self.enforcer.clearAdapterCutoff(reason: "setChargeLimit")
                }
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setChargeLimit",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                let limitMsg = self.enforcer.chargeControlBackend.isIntelBCLM
                    ? "Charge limit set to \(self.config.chargeLimitUI)% (target BCLM \(self.config.effectiveHardwareLimitForTarget))"
                    : "Charge limit set to \(self.config.chargeLimitUI)% (\(self.enforcer.chargeControlBackend.shortBadgeLabel))"
                return self.encodeMutationResponseLocked(successMessage: limitMsg, hardwareError: hwErr, nowNs: nowNs)

            case .setTopUp(let enabled):
                if enabled && self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(error: "Stop battery calibration before enabling Top Up.", nowNs: nowNs)
                }
                self.config.topUpActive = enabled
                self.runtimeState.topUpReachedFullAt = nil
                if enabled {
                    self.config.enabled = true
                    self.config.pauseChargingActive = false
                    self.config.dischargeTargetUI = nil
                    self.runtimeState.pausedBaselineSoc = nil
                    if self.enforcer.ch0jActive {
                        _ = self.enforcer.clearAdapterCutoff(reason: "setTopUp")
                    }
                }
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setTopUp",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                return self.encodeMutationResponseLocked(
                    successMessage: enabled ? "Charging to 100% enabled" : "Top Up cancelled",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .setPauseCharging(let enabled):
                if enabled && self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(error: "Stop battery calibration before pausing charging.", nowNs: nowNs)
                }
                if enabled,
                   self.enforcer.chargeControlBackend == .appleSiliconPowerUI,
                   let minLimit = self.enforcer.supportedNativeLimits.min(),
                   (!self.telemetryService.lastTelemetry.hasSocReading || self.telemetryService.lastTelemetry.uiSoc < minLimit) {
                    let socDesc = self.telemetryService.lastTelemetry.hasSocReading
                        ? "\(self.telemetryService.lastTelemetry.uiSoc)%"
                        : "current battery level"
                    return self.encodeErrorResponseLocked(
                        error: "Cannot pause charging at \(socDesc): macOS native charge limiting (PowerUI) has a minimum limit of \(minLimit)%.",
                        nowNs: nowNs
                    )
                }
                self.config.pauseChargingActive = enabled
                self.runtimeState.pausedBaselineSoc = nil
                if enabled {
                    self.config.enabled = true
                    self.config.topUpActive = false
                    self.config.dischargeTargetUI = nil
                    self.runtimeState.topUpReachedFullAt = nil
                    if self.enforcer.ch0jActive {
                        _ = self.enforcer.clearAdapterCutoff(reason: "setPauseCharging")
                    }
                }
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setPauseCharging",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                return self.encodeMutationResponseLocked(
                    successMessage: enabled ? "Charging paused" : "Charging resumed",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .startDischarge(let target):
                if self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(error: "Stop battery calibration before starting a discharge.", nowNs: nowNs)
                }
                let clampedTarget = max(
                    VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
                    min(VoltGuardConfig.Limits.dischargeTargetRange.upperBound, target)
                )
                if self.telemetryService.lastTelemetry.hasSocReading && clampedTarget >= self.telemetryService.lastTelemetry.uiSoc {
                    return self.encodeErrorResponseLocked(
                        error: "Discharge target (\(clampedTarget)%) must be lower than current battery level (\(self.telemetryService.lastTelemetry.uiSoc)%).",
                        nowNs: nowNs
                    )
                }
                self.config.enabled = true
                self.config.dischargeTargetUI = clampedTarget
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config = self.config.clamped()
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.topUpReachedFullAt = nil
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "startDischarge",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                let targetVal = self.config.dischargeTargetUI ?? clampedTarget
                let note: String
                if self.enforcer.ch0jCapability == .supported {
                    note = "Discharging to \(targetVal)% via SMC \(self.enforcer.adapterCutoffKey?.rawValue ?? "CH0J")"
                } else if self.enforcer.ch0jCapability == .notPresent {
                    note = "Discharge target set to \(targetVal)% (unplug charger to discharge)"
                } else {
                    note = "Discharge target set to \(targetVal)% (macOS restricts AC cutoff: unplug charger to discharge)"
                }
                return self.encodeMutationResponseLocked(successMessage: note, hardwareError: hwErr, nowNs: nowNs)

            case .stopDischarge:
                self.config.dischargeTargetUI = nil
                self.bumpRevisionLocked()
                let cleared = self.enforcer.clearAdapterCutoff(reason: "stopDischarge")
                self.persistence.scheduleSave(config: self.config)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "stopDischarge",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                let combinedErr = hwErr ?? (cleared ? nil : "Failed to clear SMC AC cutoff")
                return self.encodeMutationResponseLocked(successMessage: "Discharge stopped", hardwareError: combinedErr, nowNs: nowNs)

            case .startCalibration(let holdSeconds):
                if self.enforcer.chargeControlBackend == .appleSiliconPowerUI,
                   let minLimit = self.enforcer.supportedNativeLimits.min(),
                   minLimit > 15 {
                    return self.encodeErrorResponseLocked(
                        error: "Battery calibration is unavailable with macOS native charge limiting (PowerUI): PowerUI cannot hold at 15% on wall power (minimum native limit is \(minLimit)%).",
                        nowNs: nowNs
                    )
                }
                self.config.enabled = true
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config.dischargeTargetUI = nil
                self.config.calibration = CalibrationState(
                    phase: .chargingTo100,
                    phaseStartedAt: Date(),
                    holdDurationSeconds: max(0, holdSeconds),
                    needsManualUnplug: false,
                    needsManualPlugIn: false
                )
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.topUpReachedFullAt = nil
                self.runtimeState.lastCalibrationOutcome = .none
                self.runtimeState.lastCalibrationEndedAt = nil
                self.bumpRevisionLocked()
                self.persistence.scheduleSave(config: self.config)
                self.persistence.scheduleSave(runtimeState: self.runtimeState)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "startCalibration",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                return self.encodeMutationResponseLocked(successMessage: "Battery calibration started", hardwareError: hwErr, nowNs: nowNs)

            case .stopCalibration:
                let wasActive = self.config.calibration.isActive
                self.config.calibration = CalibrationState(phase: .idle)
                if wasActive {
                    self.runtimeState.lastCalibrationOutcome = .cancelled
                    self.runtimeState.lastCalibrationEndedAt = Date()
                }
                self.bumpRevisionLocked()
                let cleared = self.enforcer.clearAdapterCutoff(reason: "stopCalibration")
                self.persistence.scheduleSave(config: self.config)
                self.persistence.scheduleSave(runtimeState: self.runtimeState)
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "stopCalibration",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: self.telemetryService.canReuseForMutation(nowNs: nowNs)
                )
                let combinedErr = hwErr ?? (cleared ? nil : "Failed to clear SMC AC cutoff")
                return self.encodeMutationResponseLocked(successMessage: "Battery calibration cancelled", hardwareError: combinedErr, nowNs: nowNs)

            case .resetToDefaults:
                let resetResult = self.enforcer.resetToAppleDefaults()
                let hadActiveCalibration = self.config.calibration.isActive
                self.config.enabled = false
                self.config.topUpActive = false
                self.config.pauseChargingActive = false
                self.config.dischargeTargetUI = nil
                self.config.calibration = CalibrationState(phase: .idle)
                self.runtimeState.sailingHolding = false
                self.runtimeState.heatPaused = false
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.lastAppliedInhibitoryBclm = nil
                self.runtimeState.topUpReachedFullAt = nil
                if hadActiveCalibration {
                    self.runtimeState.lastCalibrationOutcome = .cancelled
                    self.runtimeState.lastCalibrationEndedAt = Date()
                }
                self.bumpRevisionLocked()
                self.releaseSleepAssertionLocked()
                self.persistence.scheduleSave(config: self.config)
                self.persistence.scheduleSave(runtimeState: self.runtimeState)

                if !resetResult.succeeded {
                    DaemonLogger.error("Reset to Apple defaults failed: \(self.enforcer.lastHardwareError ?? "")")
                    return self.encodeErrorResponseLocked(
                        error: "Hardware reset incomplete: \(self.enforcer.lastHardwareError ?? "unknown error")",
                        nowNs: nowNs
                    )
                }

                _ = self.runControlCycleLocked(forceReapply: false, reason: "resetToDefaults", forceFullSMC: false)
                let cutoffLabel = self.enforcer.adapterCutoffKey?.rawValue ?? "AC cutoff"
                let ch0jSummary: String
                switch resetResult.ch0jStatus {
                case .verifiedZero: ch0jSummary = "\(cutoffLabel)=0 verified"
                case .notPresent: ch0jSummary = "\(cutoffLabel) not present"
                case .restrictedUnverified: ch0jSummary = "\(cutoffLabel) restricted by macOS (unverified)"
                case .failed: ch0jSummary = "\(cutoffLabel) failed"
                }
                let chargeSummary = self.enforcer.chargeControlBackend.isIntelBCLM
                    ? "BCLM=100 verified"
                    : "\(self.enforcer.chargeControlBackend.shortBadgeLabel) reset verified"
                DaemonLogger.info("Reset hardware to Apple defaults (\(chargeSummary), \(ch0jSummary), limiter disabled; preserved saved limit \(self.config.chargeLimitUI)%)")
                return self.encodeResponseLocked(
                    message: "Restored Apple defaults (\(chargeSummary), \(ch0jSummary), limiter disabled)",
                    nowNs: nowNs
                )

            case .probeHardware:
                let telemetry = self.telemetryService.readFull(
                    nowNs: nowNs,
                    smc: self.enforcer.smc,
                    enforcer: self.enforcer
                )
                self.cachedStatusPayload = nil
                let diag = self.enforcer.reprobe(powerWatcherReady: self.powerWatcherReady, telemetry: telemetry)
                DaemonLogger.info(diag)
                self.notifyClientsIfChangedLocked()
                return self.encodeResponseLocked(message: diag, nowNs: nowNs)
            }
        }
    }

    // MARK: - Control Loop & Adaptive Deadline Timer (stateQueue only)

    private func runPeriodicTickLocked() {
        guard !isShuttingDown else { return }
        _ = runControlCycleLocked(forceReapply: false, reason: "periodic", forceFullSMC: false)
    }

    private func nextControlDelaySecondsLocked(now: Date = Date()) -> Double {
        let baseDelay: Double
        if isSleeping {
            baseDelay = 60.0
        } else if config.calibration.isActive || config.dischargeTargetUI != nil || runtimeState.heatPaused {
            baseDelay = 3.0
        } else if config.topUpActive {
            baseDelay = telemetryService.lastTelemetry.isCharging ? 3.0 : 10.0
        } else if enforcer.chargeControlBackend.usesSoftwareChargingSwitch && telemetryService.lastTelemetry.isCharging && config.enabled && config.chargeLimitUI < 100 {
            baseDelay = 5.0
        } else if telemetryService.lastTelemetry.isCharging && config.heatProtectionEnabled {
            baseDelay = 10.0
        } else {
            baseDelay = 30.0
        }

        var delay = baseDelay
        if !isSleeping && config.enabled {
            let calendar = Calendar.current
            var earliestNext: Date?
            for sched in config.schedules where sched.enabled && !sched.weekdays.isEmpty {
                for wd in sched.weekdays where (1...7).contains(wd) {
                    var comps = DateComponents()
                    comps.weekday = wd
                    comps.hour = sched.hour
                    comps.minute = sched.minute
                    comps.second = 0
                    if let next = calendar.nextDate(after: now, matching: comps, matchingPolicy: .nextTime) {
                        if earliestNext == nil || next < earliestNext! {
                            earliestNext = next
                        }
                    }
                }
            }
            if let next = earliestNext {
                let untilSchedule = max(0.5, next.timeIntervalSince(now) + 0.25)
                delay = min(delay, untilSchedule)
            }
        }
        return max(0.5, delay)
    }

    private func rescheduleControlTimerLocked() {
        guard let timer else { return }
        let delaySec = nextControlDelaySecondsLocked()
        let delayMs = max(500, Int((delaySec * 1000.0).rounded()))
        let leewayMs = min(500, max(50, delayMs / 10))
        timer.schedule(
            deadline: .now() + .milliseconds(delayMs),
            repeating: .never,
            leeway: .milliseconds(leewayMs)
        )
    }

    private func bumpRevisionLocked() {
        configRevision &+= 1
        cachedStatusPayload = nil
    }

    @discardableResult
    private func runControlCycleLocked(
        forceReapply: Bool,
        reason: String,
        forceFullSMC: Bool,
        reuseCurrentTelemetry: Bool = false
    ) -> String? {
        guard !isShuttingDown else { return nil }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        var telemetry = telemetryService.readForControlLoop(
            nowNs: nowNs,
            forceReapply: forceReapply,
            forceFullSMC: forceFullSMC,
            reuseCurrentTelemetry: reuseCurrentTelemetry,
            config: config,
            heatPaused: runtimeState.heatPaused,
            smc: enforcer.smc,
            enforcer: enforcer
        )

        let evalNow = Date()
        let prevOccurrences = runtimeState.lastFiredScheduleOccurrences
        let prevOutcome = runtimeState.lastCalibrationOutcome
        let prevSailingHolding = runtimeState.sailingHolding
        let prevHeatPaused = runtimeState.heatPaused
        var decision = controller.evaluate(
            telemetry: telemetry,
            config: config,
            state: runtimeState,
            ch0jCapability: enforcer.ch0jCapability,
            backend: enforcer.chargeControlBackend,
            supportedNativeLimits: enforcer.supportedNativeLimits,
            isSleeping: isSleeping,
            now: evalNow,
            calendar: .current
        )
        if decision.updatedConfig != config {
            config = decision.updatedConfig.clamped()
            bumpRevisionLocked()
            persistence.scheduleSave(config: config)
        }
        runtimeState = decision.updatedState

        let hardwareError = enforcer.enforce(
            decision: &decision,
            telemetry: &telemetry,
            config: &config,
            runtimeState: &runtimeState,
            controller: controller,
            forceReapply: forceReapply,
            reason: reason,
            isSleeping: isSleeping,
            powerWatcherReady: powerWatcherReady,
            evalNow: evalNow,
            nowNs: nowNs
        ) { [weak self] in
            guard let self else { return }
            self.bumpRevisionLocked()
            self.persistence.scheduleSave(config: self.config)
        }

        if runtimeState.lastFiredScheduleOccurrences != prevOccurrences
            || runtimeState.lastCalibrationOutcome != prevOutcome
            || runtimeState.sailingHolding != prevSailingHolding
            || runtimeState.heatPaused != prevHeatPaused {
            persistence.scheduleSave(runtimeState: runtimeState)
        }

        let shouldPreventSleep = decision.preventSleep && !isSleeping
        updateSleepAssertionLocked(
            preventSleep: shouldPreventSleep,
            reason: "VoltGuard: \(decision.mode.displayTitle)"
        )

        telemetryService.setCurrentTelemetry(telemetry)
        lastDecision = decision
        cachedStatusPayload = nil
        if !isSleeping {
            notifyClientsIfChangedLocked()
        }
        rescheduleControlTimerLocked()
        return hardwareError
    }

    // MARK: - Sleep Assertions

    private func updateSleepAssertionLocked(preventSleep: Bool, reason: String) {
        guard configuration.enableSleepAssertions else { return }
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
        guard configuration.enableSleepAssertions, hasSleepAssertion else { return }
        let id = sleepAssertionID
        let ret = IOPMAssertionRelease(id)
        if ret == kIOReturnSuccess {
            hasSleepAssertion = false
            sleepAssertionID = 0
            DaemonLogger.info("Released PreventUserIdleSystemSleep assertion (id=\(id))")
        } else if ret == kIOReturnNotFound || ret == kIOReturnBadArgument {
            hasSleepAssertion = false
            sleepAssertionID = 0
            DaemonLogger.warn("PreventUserIdleSystemSleep assertion (id=\(id)) already invalid (IOReturn=\(ret))")
        } else {
            DaemonLogger.warn("IOPMAssertionRelease failed for id=\(id) (IOReturn=\(ret)); retaining ID for retry")
        }
    }

    // MARK: - Status Encoding & Change Notifications

    private func notifyClientsIfChangedLocked() {
        guard configuration.enableDarwinNotify else { return }
        let decision = lastDecision
        let mode = decision?.mode ?? (config.enabled ? .holdingOnAC : .disabled)
        let targetBclm = Int(decision?.targetBclm ?? (enforcer.chargeControlBackend.usesHardwareOffset ? config.effectiveHardwareLimitForTarget : UInt8(config.chargeLimitUI)))
        let fp = NotificationFingerprint(
            configRevision: configRevision,
            mode: mode,
            uiSoc: telemetryService.lastTelemetry.uiSoc,
            externalConnected: telemetryService.lastTelemetry.externalConnected,
            isCharging: telemetryService.lastTelemetry.isCharging,
            sailingHolding: runtimeState.sailingHolding,
            heatPaused: runtimeState.heatPaused,
            targetBclm: targetBclm,
            lastHardwareError: enforcer.lastHardwareError,
            calibrationPhase: config.calibration.phase
        )
        if fp != lastNotifiedFingerprint {
            lastNotifiedFingerprint = fp
            notify_post(VoltGuardPaths.statusChangedNotification)
        }
    }

    private func uptimeSeconds(nowNs: UInt64) -> Int {
        Int((nowNs &- startedAtNs) / 1_000_000_000)
    }

    private func buildStatusLocked(uptimeSec: Int) -> DaemonStatus {
        let decision = lastDecision
        let mode = decision?.mode ?? (config.enabled ? .holdingOnAC : .disabled)
        let targetBclm = Int(decision?.targetBclm ?? (enforcer.chargeControlBackend.usesHardwareOffset ? config.effectiveHardwareLimitForTarget : UInt8(config.chargeLimitUI)))
        let statusNote = decision?.statusNote ?? ""
        var telemetry = telemetryService.lastTelemetry
        if !enforcer.chargeControlBackend.isIntelBCLM {
            telemetry.smcChargingInhibited = enforcer.lastKnownChargingInhibited
            telemetry.smcFirmwareUpper = enforcer.lastKnownFirmwareLimit.map { Int($0.upper) }
            telemetry.smcFirmwareLower = enforcer.lastKnownFirmwareLimit.map { Int($0.lower) }
        }

        return DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: pid,
            uptimeSeconds: uptimeSec,
            configRevision: configRevision,
            telemetry: telemetry,
            config: config,
            mode: mode,
            targetBclm: targetBclm,
            lastAppliedBclm: enforcer.lastAppliedBclm,
            lastHardwareError: enforcer.lastHardwareError,
            lastPersistenceError: lastPersistenceError,
            lastHardwareVerifiedAt: enforcer.lastHardwareVerifiedAt,
            sailingHolding: runtimeState.sailingHolding,
            heatPaused: runtimeState.heatPaused,
            ch0jCapability: enforcer.ch0jCapability,
            ch0jActive: enforcer.ch0jActive,
            statusNote: statusNote,
            lastCalibrationOutcome: runtimeState.lastCalibrationOutcome,
            lastCalibrationEndedAt: runtimeState.lastCalibrationEndedAt,
            lastFiredScheduleOccurrences: runtimeState.lastFiredScheduleOccurrences,
            chargeControlBackend: enforcer.chargeControlBackend,
            adapterCutoffKey: enforcer.adapterCutoffKey,
            chargingInhibited: enforcer.lastKnownChargingInhibited ?? false,
            supportedNativeLimits: enforcer.supportedNativeLimits
        )
    }

    private func encodedStatusResponseLocked(nowNs: UInt64) -> Data {
        let uptime = uptimeSeconds(nowNs: nowNs)
        if let cached = cachedStatusPayload, cachedStatusUptimeSec == uptime {
            return cached
        }
        let status = buildStatusLocked(uptimeSec: uptime)
        let encoded = VoltGuardCodec.encodeResponse(IPCResponse(ok: true, status: status), appendNewline: true)
        cachedStatusPayload = encoded
        cachedStatusUptimeSec = uptime
        return encoded
    }

    private func encodeResponseLocked(message: String, nowNs: UInt64) -> Data {
        VoltGuardCodec.encodeResponse(
            IPCResponse(ok: true, status: buildStatusLocked(uptimeSec: uptimeSeconds(nowNs: nowNs)), message: message),
            appendNewline: true
        )
    }

    private func encodeMutationResponseLocked(successMessage: String, hardwareError: String?, nowNs: UInt64) -> Data {
        let status = buildStatusLocked(uptimeSec: uptimeSeconds(nowNs: nowNs))
        if let hardwareError {
            return VoltGuardCodec.encodeResponse(
                IPCResponse(ok: false, error: hardwareError, status: status, message: successMessage),
                appendNewline: true
            )
        }
        return VoltGuardCodec.encodeResponse(
            IPCResponse(ok: true, status: status, message: successMessage),
            appendNewline: true
        )
    }

    private func encodeErrorResponseLocked(error: String, nowNs: UInt64) -> Data {
        VoltGuardCodec.encodeResponse(
            IPCResponse(ok: false, error: error, status: buildStatusLocked(uptimeSec: uptimeSeconds(nowNs: nowNs))),
            appendNewline: true
        )
    }
}
