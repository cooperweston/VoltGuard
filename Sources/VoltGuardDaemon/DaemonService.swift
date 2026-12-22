import Foundation
import IOKit
import IOKit.pwr_mgt
import notify
import VoltGuardCore

final class DaemonService: @unchecked Sendable {
    private let stateQueue = DispatchQueue(label: "com.voltguard.daemon.state", qos: .userInteractive)
    private let persistQueue = DispatchQueue(label: "com.voltguard.daemon.persist", qos: .utility)
    private let startedAtNs = DispatchTime.now().uptimeNanoseconds
    private let pid = getpid()

    private let smc: any SMCControlling
    private let batteryReader = BatteryReader()
    private let controller = BatteryController()

    private var config: VoltGuardConfig
    private var configRevision: UInt64 = 1
    private var runtimeState: ControllerRuntimeState
    private var ch0jCapability: CH0JCapability = .unknown
    private var ch0jActive = false
    private var isSleeping = false
    private var powerWatcherReady = false

    // Tracked hardware application & verification state
    private var lastKnownBclm: Int?
    private var lastKnownCh0j: Int?
    private var lastAppliedBclm: Int?
    private var lastHardwareError: String?
    private var lastHardwareVerifiedAt: Date?
    private var lastThermistors: [String: Double] = [:]

    // Telemetry & pre-encoded response caching
    private var lastTelemetry = BatteryTelemetry()
    private var lastDecision: ControllerDecision?
    private var lastFastRefreshNs: UInt64 = 0
    private var lastFullSMCRefreshNs: UInt64 = 0
    private var lastPowerRefreshNs: UInt64 = 0
    private var lastBclmVerifyNs: UInt64 = 0

    private var cachedStatusPayload: Data?
    private var cachedStatusUptimeSec: Int = -1

    // Zero-syscall mmap SeqLock publisher + Darwin notify push deduplication
    private var sharedMemory: SharedMemoryWriter?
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

    // Coalesced async disk persistence
    private var pendingPersistConfig: VoltGuardConfig?
    private var pendingPersistRuntimeState: ControllerRuntimeState?
    private var persistScheduled = false
    private var lastPersistedCyclesSaved: Double = 0
    private var lastPersistedProtectedHours: Double = 0

    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false

    private var timer: DispatchSourceTimer?
    private var powerWatcher: PowerWatcher?
    private var ipcServer: IPCServer?

    private static let fullStatusTTLNs: UInt64 = 1_500_000_000
    private static let fastStatusTTLNs: UInt64 = 2_000_000_000
    private static let mutationReuseTTLNs: UInt64 = 400_000_000
    private static let bclmVerifyIntervalNs: UInt64 = 60_000_000_000

    init(smc: (any SMCControlling)? = nil) throws {
        self.smc = try smc ?? SMCClient()
        self.config = ConfigStore.loadOrCreateDefault()
        var loadedState = ConfigStore.loadRuntimeState()
        loadedState.resetSavingsBaseline()
        if loadedState.savingsTrackingSince == nil {
            // Seed tracking start from config.json creation date if already installed, else now
            if let attrs = try? FileManager.default.attributesOfItem(atPath: VoltGuardPaths.configPath),
               let created = attrs[.creationDate] as? Date {
                loadedState.savingsTrackingSince = created
            } else {
                loadedState.savingsTrackingSince = Date()
            }
        }
        self.runtimeState = loadedState
        self.lastPersistedCyclesSaved = loadedState.estimatedCyclesSaved
        self.lastPersistedProtectedHours = loadedState.protectedHoursOnAC
    }

    func start() throws {
        // 1. Register macOS sleep/wake protection BEFORE touching SMC hardware so CH0J can never
        //    be enabled without an active sleep cleanup path.
        let watcher = PowerWatcher(
            onWillSleep: { [weak self] in
                self?.handleSystemWillSleep()
            },
            onWake: { [weak self] in
                self?.handleSystemWake()
            },
            onPowerSourceChanged: { [weak self] in
                self?.handlePowerSourceChanged()
            }
        )
        self.powerWatcher = watcher
        let watcherReady = watcher.start()

        stateQueue.sync {
            self.sharedMemory = SharedMemoryWriter(path: VoltGuardPaths.sharedMemoryPath)
            if self.sharedMemory != nil {
                DaemonLogger.info("Shared memory snapshot ready at \(VoltGuardPaths.sharedMemoryPath)")
            }

            self.powerWatcherReady = watcherReady
            let probed = self.smc.probeCH0J()
            if !watcherReady && probed == .supported {
                DaemonLogger.warn("PowerWatcher unavailable; disabling automatic AC cutoff (CH0J) for sleep safety.")
                self.ch0jCapability = .restrictedByOS
            } else {
                self.ch0jCapability = probed
            }
            DaemonLogger.info("Hardware probe complete: CH0J capability = \(self.ch0jCapability.rawValue) (sleepProtection=\(watcherReady))")

            if let bclm = try? self.smc.readBCLM() {
                self.lastKnownBclm = Int(bclm)
                self.lastHardwareVerifiedAt = Date()
                self.lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                DaemonLogger.info("Initial SMC BCLM = \(bclm)")
            } else {
                DaemonLogger.warn("Could not read initial SMC BCLM")
            }

            if self.ch0jCapability == .supported, let ch0j = try? self.smc.readCH0J() {
                self.lastKnownCh0j = Int(ch0j)
                self.ch0jActive = (ch0j != 0)
                DaemonLogger.info("Initial SMC CH0J = \(ch0j)")
            }

            self.runControlCycleLocked(forceReapply: true, reason: "startup", forceFullSMC: false)

            let controlTimer = DispatchSource.makeTimerSource(queue: self.stateQueue)
            controlTimer.setEventHandler { [weak self] in
                self?.runPeriodicTickLocked()
            }
            self.timer = controlTimer
            self.rescheduleControlTimerLocked()
            controlTimer.resume()
        }

        let server = IPCServer(socketPath: VoltGuardPaths.socketPath) { [weak self] command in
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

    func shutdown(reason: String) {
        DaemonLogger.info("Shutting down voltguardd (\(reason))...")

        timer?.cancel()
        timer = nil

        powerWatcher?.stop()
        powerWatcher = nil

        ipcServer?.stop()
        ipcServer = nil

        stateQueue.sync {
            // Immediately clear CH0J for hardware safety with bounded retries; preserve BCLM across reboot.
            if self.ch0jActive || self.ch0jCapability == .supported {
                let cleared = self.clearCH0JLocked(reason: "shutdown")
                if !cleared {
                    DaemonLogger.error("CRITICAL: Unable to verify SMC CH0J=0 on shutdown")
                }
            }
            self.releaseSleepAssertionLocked()
            self.sharedMemory?.close(unlinkFile: true)
            self.sharedMemory = nil
            self.scheduleSaveRuntimeStateLocked()
        }

        flushPendingPersistSync()
        DaemonLogger.info("voltguardd shutdown complete (BCLM preserved).")
    }

    // MARK: - Sleep / Wake / Power-Source Handlers

    private func handleSystemWillSleep() {
        stateQueue.sync {
            self.isSleeping = true
            _ = self.clearCH0JLocked(reason: "systemWillSleep")
            self.releaseSleepAssertionLocked()

            if self.config.enforceOnSleepWake {
                self.runControlCycleLocked(forceReapply: true, reason: "systemWillSleep", forceFullSMC: false)
            }
            self.scheduleSaveRuntimeStateLocked()
        }
        // Flush pending config/runtime-state writes synchronously before allowing macOS to suspend.
        flushPendingPersistSync()
    }

    private func handleSystemWake() {
        stateQueue.sync {
            self.isSleeping = false
            self.lastFullSMCRefreshNs = 0
            self.cachedStatusPayload = nil
            let force = self.config.enforceOnSleepWake
            self.runControlCycleLocked(forceReapply: force, reason: "systemWake", forceFullSMC: false)
        }
    }

    private func handlePowerSourceChanged() {
        stateQueue.async { [weak self] in
            guard let self, !self.isSleeping else { return }
            self.lastFullSMCRefreshNs = 0
            self.cachedStatusPayload = nil
            self.runControlCycleLocked(forceReapply: false, reason: "powerSourceChanged", forceFullSMC: false)
        }
    }

    // MARK: - IPC Command Handling

    private func handleIPCCommand(_ command: IPCCommand) -> Data {
        stateQueue.sync {
            let nowNs = DispatchTime.now().uptimeNanoseconds

            switch command {
            case .getMenuBarStatus:
                if self.lastDecision == nil || (nowNs &- self.lastFastRefreshNs) >= Self.fastStatusTTLNs {
                    var t = self.batteryReader.readTelemetry(
                        smc: self.smc,
                        ch0jCapability: self.ch0jCapability,
                        strategy: .fast(
                            knownBclm: self.lastKnownBclm,
                            knownCh0j: self.lastKnownCh0j,
                            cachedThermistors: self.lastThermistors
                        )
                    )
                    let powerStillFresh = self.lastPowerRefreshNs != 0 && (nowNs &- self.lastPowerRefreshNs) < Self.fastStatusTTLNs
                    if powerStillFresh {
                        t.batteryPowerWatts = self.lastTelemetry.batteryPowerWatts
                        t.systemPowerWatts = self.lastTelemetry.systemPowerWatts
                        t.adapterPowerWatts = self.lastTelemetry.adapterPowerWatts
                    }
                    self.lastTelemetry = t
                    self.lastFastRefreshNs = nowNs
                    self.cachedStatusPayload = nil
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getMenuBarStatus-init", forceFullSMC: false)
                    } else {
                        self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: false)
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .getMenuBarPowerStatus:
                let isPowerFresh = self.lastPowerRefreshNs != 0 && (nowNs &- self.lastPowerRefreshNs) < Self.fastStatusTTLNs
                if self.lastDecision == nil || !isPowerFresh {
                    let t = self.batteryReader.readTelemetry(
                        smc: self.smc,
                        ch0jCapability: self.ch0jCapability,
                        strategy: .powerOnly(
                            knownBclm: self.lastKnownBclm,
                            knownCh0j: self.lastKnownCh0j,
                            cachedThermistors: self.lastThermistors
                        )
                    )
                    self.lastTelemetry = t
                    self.lastFastRefreshNs = nowNs
                    self.lastPowerRefreshNs = nowNs
                    self.cachedStatusPayload = nil
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getMenuBarPowerStatus-init", forceFullSMC: false)
                    } else {
                        self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: false)
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .getStatus:
                let isFullFresh = self.lastFullSMCRefreshNs != 0 && (nowNs &- self.lastFullSMCRefreshNs) < Self.fullStatusTTLNs
                if !isFullFresh || self.lastDecision == nil {
                    let freshTelemetry = self.batteryReader.readTelemetry(
                        smc: self.smc,
                        ch0jCapability: self.ch0jCapability,
                        strategy: .full
                    )
                    self.recordFullTelemetryLocked(freshTelemetry, nowNs: nowNs)
                    if self.lastDecision == nil {
                        self.runControlCycleLocked(forceReapply: false, reason: "getStatus-init", forceFullSMC: false, reuseCurrentTelemetry: true)
                    } else {
                        self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: false)
                    }
                }
                return self.encodedStatusResponseLocked(nowNs: nowNs)

            case .updateConfig(let newConfig):
                var clamped = newConfig.clamped()
                let previousLimit = self.config.chargeLimitUI
                // Preserve daemon-owned active calibration progression unless explicitly stopping
                if self.config.calibration.isActive && clamped.calibration.isActive {
                    clamped.calibration = self.config.calibration
                }
                let disablingDischarge = (clamped.dischargeTargetUI == nil && !clamped.calibration.isActive)
                self.config = clamped
                if clamped.chargeLimitUI > previousLimit {
                    self.runtimeState.sailingHolding = false
                }
                self.bumpRevisionLocked()
                if disablingDischarge && self.ch0jActive {
                    _ = self.clearCH0JLocked(reason: "updateConfig")
                }
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "updateConfig",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: "Configuration updated",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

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
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "patchConfig",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: "Settings updated",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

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
                self.scheduleSaveConfigLocked()
                self.cachedStatusPayload = nil
                self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: true)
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
                self.scheduleSaveConfigLocked()
                self.cachedStatusPayload = nil
                self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: true)
                self.rescheduleControlTimerLocked()
                return self.encodeResponseLocked(message: enabled ? "Schedule enabled" : "Schedule disabled", nowNs: nowNs)

            case .deleteSchedule(let id):
                self.config.schedules.removeAll { $0.id == id }
                self.runtimeState.lastFiredScheduleOccurrences.removeValue(forKey: id.uuidString)
                self.bumpRevisionLocked()
                self.scheduleSaveConfigLocked()
                self.scheduleSaveRuntimeStateLocked()
                self.cachedStatusPayload = nil
                self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: true)
                self.rescheduleControlTimerLocked()
                return self.encodeResponseLocked(message: "Schedule deleted", nowNs: nowNs)

            case .setChargeLimit(let limit):
                self.config.enabled = true
                self.config.chargeLimitUI = limit
                self.config.pauseChargingActive = false
                self.config.topUpActive = false
                self.config.dischargeTargetUI = nil
                self.config = self.config.clamped()
                // Exit any prior sailing hold so raising the limit above current SoC resumes charging immediately.
                // If current SoC is already >= the new limit, runControlCycleLocked re-engages sailing hold cleanly.
                self.runtimeState.sailingHolding = false
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.topUpReachedFullAt = nil
                self.bumpRevisionLocked()
                if self.ch0jActive {
                    _ = self.clearCH0JLocked(reason: "setChargeLimit")
                }
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setChargeLimit",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: "Charge limit set to \(self.config.chargeLimitUI)% (target BCLM \(self.config.effectiveHardwareLimitForTarget))",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .setTopUp(let enabled):
                if enabled && self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(
                        error: "Stop battery calibration before enabling Top Up.",
                        nowNs: nowNs
                    )
                }
                self.config.topUpActive = enabled
                self.runtimeState.topUpReachedFullAt = nil
                if enabled {
                    self.config.enabled = true
                    self.config.pauseChargingActive = false
                    self.config.dischargeTargetUI = nil
                    self.runtimeState.pausedBaselineSoc = nil
                    if self.ch0jActive {
                        _ = self.clearCH0JLocked(reason: "setTopUp")
                    }
                }
                self.bumpRevisionLocked()
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setTopUp",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: enabled ? "Charging to 100% enabled" : "Top Up cancelled",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .setPauseCharging(let enabled):
                if enabled && self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(
                        error: "Stop battery calibration before pausing charging.",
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
                    if self.ch0jActive {
                        _ = self.clearCH0JLocked(reason: "setPauseCharging")
                    }
                }
                self.bumpRevisionLocked()
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "setPauseCharging",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: enabled ? "Charging paused" : "Charging resumed",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .startDischarge(let target):
                if self.config.calibration.isActive {
                    return self.encodeErrorResponseLocked(
                        error: "Stop battery calibration before starting a discharge.",
                        nowNs: nowNs
                    )
                }
                let clampedTarget = max(
                    VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
                    min(VoltGuardConfig.Limits.dischargeTargetRange.upperBound, target)
                )
                // Validate against current battery percentage so unreachable targets are rejected cleanly
                if self.lastTelemetry.hasSocReading && clampedTarget >= self.lastTelemetry.uiSoc {
                    return self.encodeErrorResponseLocked(
                        error: "Discharge target (\(clampedTarget)%) must be lower than current battery level (\(self.lastTelemetry.uiSoc)%).",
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
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "startDischarge",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                let targetVal = self.config.dischargeTargetUI ?? clampedTarget
                let note: String
                if self.ch0jCapability == .supported {
                    note = "Discharging to \(targetVal)% via SMC CH0J"
                } else if self.ch0jCapability == .notPresent {
                    note = "Discharge target set to \(targetVal)% (unplug charger to discharge)"
                } else {
                    note = "Discharge target set to \(targetVal)% (macOS restricts CH0J: unplug charger to discharge)"
                }
                return self.encodeMutationResponseLocked(
                    successMessage: note,
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .stopDischarge:
                self.config.dischargeTargetUI = nil
                self.bumpRevisionLocked()
                let cleared = self.clearCH0JLocked(reason: "stopDischarge")
                self.scheduleSaveConfigLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "stopDischarge",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                let combinedErr = hwErr ?? (cleared ? nil : "Failed to clear SMC CH0J")
                return self.encodeMutationResponseLocked(
                    successMessage: "Discharge stopped",
                    hardwareError: combinedErr,
                    nowNs: nowNs
                )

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
                    needsManualUnplug: false,
                    needsManualPlugIn: false
                )
                self.runtimeState.pausedBaselineSoc = nil
                self.runtimeState.topUpReachedFullAt = nil
                self.runtimeState.lastCalibrationOutcome = .none
                self.runtimeState.lastCalibrationEndedAt = nil
                self.bumpRevisionLocked()
                self.scheduleSaveConfigLocked()
                self.scheduleSaveRuntimeStateLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "startCalibration",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                return self.encodeMutationResponseLocked(
                    successMessage: "Battery calibration started",
                    hardwareError: hwErr,
                    nowNs: nowNs
                )

            case .stopCalibration:
                let wasActive = self.config.calibration.isActive
                self.config.calibration = CalibrationState(phase: .idle)
                if wasActive {
                    self.runtimeState.lastCalibrationOutcome = .cancelled
                    self.runtimeState.lastCalibrationEndedAt = Date()
                }
                self.bumpRevisionLocked()
                let cleared = self.clearCH0JLocked(reason: "stopCalibration")
                self.scheduleSaveConfigLocked()
                self.scheduleSaveRuntimeStateLocked()
                let hwErr = self.runControlCycleLocked(
                    forceReapply: false,
                    reason: "stopCalibration",
                    forceFullSMC: false,
                    reuseCurrentTelemetry: (nowNs &- self.lastFastRefreshNs) < Self.mutationReuseTTLNs
                )
                let combinedErr = hwErr ?? (cleared ? nil : "Failed to clear SMC CH0J")
                return self.encodeMutationResponseLocked(
                    successMessage: "Battery calibration cancelled",
                    hardwareError: combinedErr,
                    nowNs: nowNs
                )

            case .resetToDefaults:
                let resetResult = self.smc.resetToAppleDefaults(ch0jCapability: self.ch0jCapability)
                if resetResult.bclmApplied {
                    self.lastKnownBclm = 100
                    self.lastAppliedBclm = 100
                    self.lastHardwareVerifiedAt = Date()
                }
                if resetResult.ch0jCleared {
                    self.lastKnownCh0j = 0
                    self.ch0jActive = false
                }
                let hadActiveCalibration = self.config.calibration.isActive
                // Preserve user's configured chargeLimitUI while disabling VoltGuard & clearing active overrides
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
                self.scheduleSaveConfigLocked()
                self.scheduleSaveRuntimeStateLocked()

                if !resetResult.succeeded {
                    let errMsg = [resetResult.bclmError, resetResult.ch0jError].compactMap { $0 }.joined(separator: "; ")
                    self.lastHardwareError = errMsg.isEmpty ? "Hardware reset could not be verified" : errMsg
                    DaemonLogger.error("Reset to Apple defaults failed: \(self.lastHardwareError ?? "")")
                    return self.encodeErrorResponseLocked(
                        error: "SMC reset incomplete: \(self.lastHardwareError ?? "unknown error")",
                        nowNs: nowNs
                    )
                }

                self.lastHardwareError = nil
                _ = self.runControlCycleLocked(forceReapply: false, reason: "resetToDefaults", forceFullSMC: false)
                DaemonLogger.info("Reset SMC to Apple defaults (BCLM=100, CH0J=0, limiter disabled; preserved saved limit \(self.config.chargeLimitUI)%)")
                return self.encodeResponseLocked(
                    message: "Restored Apple defaults (BCLM=100, limiter disabled)",
                    nowNs: nowNs
                )

            case .probeHardware:
                let probed = self.smc.probeCH0J()
                // Preserve a verified runtime write denial or missing sleep protection; never let a key-info
                // lookup falsely upgrade `.restrictedByOS` back to `.supported`.
                if probed == .notPresent {
                    self.ch0jCapability = .notPresent
                } else if self.ch0jCapability == .restrictedByOS || !self.powerWatcherReady {
                    self.ch0jCapability = .restrictedByOS
                } else {
                    self.ch0jCapability = probed
                }
                let telemetry = self.batteryReader.readTelemetry(
                    smc: self.smc,
                    ch0jCapability: self.ch0jCapability,
                    strategy: .full
                )
                self.recordFullTelemetryLocked(telemetry, nowNs: nowNs)
                if telemetry.smcCh0jFresh, let ch0jVal = telemetry.smcCh0j {
                    self.ch0jActive = (ch0jVal != 0)
                }
                let bclmDesc = telemetry.smcBclm.map(String.init) ?? "unreadable"
                let ch0jDesc = telemetry.smcCh0j.map(String.init) ?? "n/a"
                let diag = "Hardware Probe: BCLM=\(bclmDesc), CH0J=\(self.ch0jCapability.rawValue) (raw=\(ch0jDesc)), UI SoC=\(telemetry.uiSoc)%, Raw SoC=\(telemetry.rawSoc)%, Temp=\(String(format: "%.1f", telemetry.temperatureC))°C"
                DaemonLogger.info(diag)
                self.publishSharedMemoryLocked(nowNs: nowNs, notifyIfChanged: true)
                return self.encodeResponseLocked(message: diag, nowNs: nowNs)
            }
        }
    }

    // MARK: - Event-Driven Control Loop & Adaptive Deadline Timer (stateQueue only)

    private func runPeriodicTickLocked() {
        _ = runControlCycleLocked(
            forceReapply: false,
            reason: "periodic",
            forceFullSMC: false
        )
    }

    /// Computes the next wake delay so `voltguardd` sleeps up to 30s in steady state (relying on
    /// instant `IOPSNotification` wakeups for plug/unplug/SoC events), while waking promptly for
    /// active calibration/discharge/heat/top-up operations and exact schedule boundaries.
    private func nextControlDelaySecondsLocked(now: Date = Date()) -> Double {
        let baseDelay: Double
        if isSleeping {
            baseDelay = 60.0
        } else if config.calibration.isActive || config.dischargeTargetUI != nil || runtimeState.heatPaused {
            baseDelay = 3.0
        } else if config.topUpActive {
            baseDelay = lastTelemetry.isCharging ? 3.0 : 10.0
        } else if lastTelemetry.isCharging && config.heatProtectionEnabled {
            baseDelay = 10.0
        } else {
            baseDelay = 30.0
        }

        var delay = baseDelay

        // Clamp to exact next enabled schedule minute boundary (+0.25s margin past :00)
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

    private func recordFullTelemetryLocked(_ telemetry: BatteryTelemetry, nowNs: UInt64) {
        self.lastTelemetry = telemetry
        self.lastFastRefreshNs = nowNs
        self.lastFullSMCRefreshNs = nowNs
        self.lastPowerRefreshNs = nowNs
        if telemetry.smcBclmFresh, let b = telemetry.smcBclm {
            self.lastKnownBclm = b
            self.lastHardwareVerifiedAt = Date()
            self.lastBclmVerifyNs = nowNs
        }
        if telemetry.smcCh0jFresh, let c = telemetry.smcCh0j {
            self.lastKnownCh0j = c
        }
        if !telemetry.thermistorTempsC.isEmpty { self.lastThermistors = telemetry.thermistorTempsC }
        self.cachedStatusPayload = nil
    }

    /// Evaluates controller and applies SMC BCLM / CH0J. Returns a hardware error description if any write failed.
    @discardableResult
    private func runControlCycleLocked(
        forceReapply: Bool,
        reason: String,
        forceFullSMC: Bool,
        reuseCurrentTelemetry: Bool = false
    ) -> String? {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        var telemetry: BatteryTelemetry

        if reuseCurrentTelemetry && lastFastRefreshNs != 0 {
            telemetry = lastTelemetry
        } else if forceFullSMC {
            telemetry = batteryReader.readTelemetry(smc: smc, ch0jCapability: ch0jCapability, strategy: .full)
            lastFastRefreshNs = nowNs
            lastFullSMCRefreshNs = nowNs
            lastPowerRefreshNs = nowNs
            if !telemetry.thermistorTempsC.isEmpty { lastThermistors = telemetry.thermistorTempsC }
            if telemetry.smcBclmFresh, let b = telemetry.smcBclm {
                lastKnownBclm = b
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = nowNs
            }
            if telemetry.smcCh0jFresh, let c = telemetry.smcCh0j { lastKnownCh0j = c }
        } else {
            let verifyBclm = forceReapply
                || (lastKnownBclm == nil)
                || (lastBclmVerifyNs == 0)
                || ((nowNs &- lastBclmVerifyNs) >= Self.bclmVerifyIntervalNs)
            let heatCheckThreshold: Double? = config.heatProtectionEnabled
                ? (runtimeState.heatPaused ? config.heatProtectionResumeTempC : config.heatProtectionMaxTempC)
                : nil

            telemetry = batteryReader.readTelemetry(
                smc: smc,
                ch0jCapability: ch0jCapability,
                strategy: .controlLoop(
                    knownBclm: lastKnownBclm,
                    knownCh0j: lastKnownCh0j,
                    cachedThermistors: lastThermistors,
                    heatCheckThresholdC: heatCheckThreshold,
                    heatPaused: runtimeState.heatPaused,
                    verifyBclm: verifyBclm
                )
            )
            // Preserve recent SMC power/cell readings if still within TTL rather than clobbering
            // them and busting client caches on every 3-second periodic tick.
            let powerStillFresh = lastPowerRefreshNs != 0
                && (nowNs &- lastPowerRefreshNs) < Self.fastStatusTTLNs
                && telemetry.externalConnected == lastTelemetry.externalConnected
            if powerStillFresh {
                telemetry.batteryPowerWatts = lastTelemetry.batteryPowerWatts
                telemetry.systemPowerWatts = lastTelemetry.systemPowerWatts
                telemetry.adapterPowerWatts = lastTelemetry.adapterPowerWatts
            } else {
                lastPowerRefreshNs = 0
                lastFullSMCRefreshNs = 0
            }
            if telemetry.cellVoltagesMv.isEmpty && !lastTelemetry.cellVoltagesMv.isEmpty {
                telemetry.cellVoltagesMv = lastTelemetry.cellVoltagesMv
                telemetry.cellDeltaMv = lastTelemetry.cellDeltaMv
                telemetry.cellSourceIsSMC = lastTelemetry.cellSourceIsSMC
            }
            if telemetry.timeRemainingMin == nil && lastTelemetry.timeRemainingMin != nil
                && telemetry.externalConnected == lastTelemetry.externalConnected
                && telemetry.isCharging == lastTelemetry.isCharging {
                telemetry.timeRemainingMin = lastTelemetry.timeRemainingMin
            }
            lastFastRefreshNs = nowNs
            if !telemetry.thermistorTempsC.isEmpty { lastThermistors = telemetry.thermistorTempsC }
            if telemetry.smcBclmFresh, let b = telemetry.smcBclm {
                lastKnownBclm = b
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = nowNs
            }
            if telemetry.smcCh0jFresh, let c = telemetry.smcCh0j { lastKnownCh0j = c }
        }

        let prevOccurrences = runtimeState.lastFiredScheduleOccurrences
        let prevOutcome = runtimeState.lastCalibrationOutcome
        var decision = controller.evaluate(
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
            bumpRevisionLocked()
            scheduleSaveConfigLocked()
        }
        runtimeState = decision.updatedState
        let savingsDeltaCycles = runtimeState.estimatedCyclesSaved - lastPersistedCyclesSaved
        let savingsDeltaHours = runtimeState.protectedHoursOnAC - lastPersistedProtectedHours
        if runtimeState.lastFiredScheduleOccurrences != prevOccurrences
            || runtimeState.lastCalibrationOutcome != prevOutcome
            || savingsDeltaCycles >= 0.01
            || savingsDeltaHours >= 0.25 {
            lastPersistedCyclesSaved = runtimeState.estimatedCyclesSaved
            lastPersistedProtectedHours = runtimeState.protectedHoursOnAC
            scheduleSaveRuntimeStateLocked()
        }

        var hardwareError: String? = nil

        // Helper to apply BCLM and verify via hardware readback before updating verification timestamp
        func applyBclmIfNeeded(_ target: UInt8, force: Bool) {
            let currentBclm: UInt8? = {
                if telemetry.smcBclmFresh, let b = telemetry.smcBclm { return UInt8(clamping: b) }
                if let known = lastKnownBclm { return UInt8(clamping: known) }
                return try? smc.readBCLM()
            }()
            guard force || currentBclm != target else { return }
            do {
                try smc.writeBCLM(target)
                lastAppliedBclm = Int(target)
                let readback = try smc.readBCLM()
                telemetry.smcBclm = Int(readback)
                telemetry.smcBclmFresh = true
                lastKnownBclm = Int(readback)
                if readback == target {
                    lastHardwareVerifiedAt = Date()
                    lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                    DaemonLogger.info(
                        "Applied & verified SMC BCLM: \(currentBclm.map(String.init) ?? "?") -> \(target) " +
                        "[reason=\(reason), mode=\(decision.mode.rawValue), uiSoC=\(telemetry.uiSoc)%, rawSoC=\(telemetry.rawSoc)%]"
                    )
                } else {
                    let msg = "SMC BCLM verification mismatch: wrote \(target), read back \(readback)"
                    hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
                    DaemonLogger.error("\(msg) [\(reason)]")
                }
            } catch {
                let msg = "Failed writing/verifying SMC BCLM=\(target): \(error.localizedDescription)"
                hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
                DaemonLogger.error("\(msg) [\(reason)]")
            }
        }

        applyBclmIfNeeded(decision.targetBclm, force: forceReapply)

        // Apply CH0J only when supported and changed; if macOS denies CH0J write, immediately downgrade capability,
        // recompute safe decision, and apply any updated BCLM in this same cycle.
        let currentCh0jBool: Bool = {
            if telemetry.smcCh0jFresh, let raw = telemetry.smcCh0j { return raw != 0 }
            if ch0jCapability == .supported, let known = lastKnownCh0j { return known != 0 }
            return ch0jActive
        }()

        let desiredCh0j = (!isSleeping && powerWatcherReady && ch0jCapability == .supported) ? decision.targetCh0j : false
        if desiredCh0j {
            if forceReapply || !currentCh0jBool {
                do {
                    try smc.writeCH0J(true)
                    ch0jActive = true
                    lastKnownCh0j = 1
                    telemetry.smcCh0j = 1
                    telemetry.smcCh0jFresh = true
                    DaemonLogger.info("Applied SMC CH0J=1 [reason=\(reason), mode=\(decision.mode.rawValue)]")
                } catch let smcErr as SMCError {
                    if case .notPrivileged = smcErr {
                        DaemonLogger.warn("SMC CH0J write denied by macOS; downgrading capability to restrictedByOS")
                        ch0jCapability = .restrictedByOS
                        ch0jActive = false
                        // Immediately re-evaluate and apply the recomputed safe BCLM right now
                        decision = controller.evaluate(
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
                            bumpRevisionLocked()
                            scheduleSaveConfigLocked()
                        }
                        runtimeState = decision.updatedState
                        applyBclmIfNeeded(decision.targetBclm, force: false)
                    } else if case .keyNotFound = smcErr {
                        DaemonLogger.warn("SMC CH0J key not present; downgrading capability to notPresent")
                        ch0jCapability = .notPresent
                        ch0jActive = false
                        decision = controller.evaluate(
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
                            bumpRevisionLocked()
                            scheduleSaveConfigLocked()
                        }
                        runtimeState = decision.updatedState
                        applyBclmIfNeeded(decision.targetBclm, force: false)
                    } else {
                        let msg = "Failed enabling SMC CH0J: \(smcErr.localizedDescription)"
                        hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
                        DaemonLogger.error("\(msg) [\(reason)]")
                    }
                } catch {
                    let msg = "Failed enabling SMC CH0J: \(error.localizedDescription)"
                    hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
                    DaemonLogger.error("\(msg) [\(reason)]")
                }
            } else {
                ch0jActive = true
            }
        } else {
            if currentCh0jBool || ch0jActive {
                let cleared = clearCH0JLocked(reason: reason)
                if cleared {
                    telemetry.smcCh0j = 0
                    telemetry.smcCh0jFresh = true
                } else {
                    let msg = "Failed verifying SMC CH0J=0"
                    hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
                }
            }
        }

        lastHardwareError = hardwareError

        // Manage IOPM sleep assertion.
        let shouldPreventSleep = decision.preventSleep && !isSleeping
        updateSleepAssertionLocked(
            preventSleep: shouldPreventSleep,
            reason: "VoltGuard: \(decision.mode.displayTitle)"
        )

        lastTelemetry = telemetry
        lastDecision = decision
        cachedStatusPayload = nil
        publishSharedMemoryLocked(nowNs: DispatchTime.now().uptimeNanoseconds, notifyIfChanged: !isSleeping)
        rescheduleControlTimerLocked()
        return hardwareError
    }

    /// Clears CH0J=0 with bounded retries and mandatory readback verification.
    /// Returns `true` ONLY when CH0J is not applicable or hardware readback explicitly confirmed `0`.
    private func clearCH0JLocked(reason: String) -> Bool {
        if ch0jCapability == .notPresent || (ch0jCapability == .restrictedByOS && !ch0jActive) {
            ch0jActive = false
            return true
        }

        var needsWrite = ch0jActive
        if !needsWrite {
            do {
                let raw = try smc.readCH0J()
                if raw == 0 {
                    ch0jActive = false
                    lastKnownCh0j = 0
                    return true
                }
                needsWrite = true
            } catch SMCError.keyNotFound {
                ch0jCapability = .notPresent
                ch0jActive = false
                return true
            } catch SMCError.notPrivileged {
                DaemonLogger.warn("SMC CH0J read restricted by macOS while inactive [\(reason)]; downgrading to restrictedByOS")
                ch0jCapability = .restrictedByOS
                ch0jActive = false
                return true
            } catch {
                // Unknown hardware state: do NOT assume 0 — attempt bounded clear + readback.
                DaemonLogger.warn("SMC CH0J pre-clear read failed [\(reason)]: \(error.localizedDescription); attempting clear")
                needsWrite = true
            }
        }

        guard needsWrite else { return true }

        for attempt in 1...2 {
            do {
                try smc.writeCH0J(false)
                let verify = try smc.readCH0J()
                if verify == 0 {
                    DaemonLogger.info("Cleared & verified SMC CH0J=0 [reason=\(reason)]")
                    ch0jActive = false
                    lastKnownCh0j = 0
                    return true
                }
                DaemonLogger.warn("SMC CH0J readback still \(verify) after clear attempt \(attempt) [\(reason)]")
            } catch SMCError.notPrivileged where !ch0jActive {
                DaemonLogger.warn("SMC CH0J clear restricted by macOS while inactive [\(reason)]; downgrading to restrictedByOS")
                ch0jCapability = .restrictedByOS
                ch0jActive = false
                return true
            } catch {
                DaemonLogger.error("Failed clearing/verifying SMC CH0J=0 attempt \(attempt) [\(reason)]: \(error.localizedDescription)")
            }
        }
        // Retain potentially-active state when hardware readback could not confirm 0
        ch0jActive = true
        return false
    }

    // MARK: - Coalesced Async Disk Persistence

    private func scheduleSaveConfigLocked() {
        let snapshot = config
        persistQueue.async { [weak self] in
            guard let self else { return }
            self.pendingPersistConfig = snapshot
            self.scheduleDrainPersistLocked()
        }
    }

    private func scheduleSaveRuntimeStateLocked() {
        let snapshot = runtimeState
        persistQueue.async { [weak self] in
            guard let self else { return }
            self.pendingPersistRuntimeState = snapshot
            self.scheduleDrainPersistLocked()
        }
    }

    private func scheduleDrainPersistLocked() {
        guard !persistScheduled else { return }
        persistScheduled = true
        persistQueue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            self?.drainPersistQueueLocked()
        }
    }

    private func drainPersistQueueLocked() {
        persistScheduled = false
        if let toSave = pendingPersistConfig {
            pendingPersistConfig = nil
            do {
                try ConfigStore.save(toSave)
            } catch {
                DaemonLogger.error("Failed to persist config to \(VoltGuardPaths.configPath): \(error.localizedDescription)")
            }
        }
        if let stateToSave = pendingPersistRuntimeState {
            pendingPersistRuntimeState = nil
            do {
                try ConfigStore.saveRuntimeState(stateToSave)
            } catch {
                DaemonLogger.error("Failed to persist runtime state to \(VoltGuardPaths.runtimeStatePath): \(error.localizedDescription)")
            }
        }
    }

    private func flushPendingPersistSync() {
        persistQueue.sync {
            self.drainPersistQueueLocked()
        }
    }

    // MARK: - Sleep Assertions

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

    // MARK: - Fast Cached Status Encoding & Shared Memory Publishing

    private func publishSharedMemoryLocked(nowNs: UInt64, notifyIfChanged: Bool) {
        guard let shm = sharedMemory else { return }
        let uptime = uptimeSeconds(nowNs: nowNs)
        let status = buildStatusLocked(uptimeSec: uptime)
        let encodedStatus = VoltGuardCodec.encodeStatus(status)
        shm.publish(
            status: status,
            encodedStatusJSON: encodedStatus,
            startedAtUptimeNs: startedAtNs,
            updatedAtUptimeNs: nowNs,
            lastFullSMCUptimeNs: lastFullSMCRefreshNs,
            lastPowerUptimeNs: lastPowerRefreshNs
        )

        if notifyIfChanged {
            let fp = NotificationFingerprint(
                configRevision: status.configRevision,
                mode: status.mode,
                uiSoc: status.telemetry.uiSoc,
                externalConnected: status.telemetry.externalConnected,
                isCharging: status.telemetry.isCharging,
                sailingHolding: status.sailingHolding,
                heatPaused: status.heatPaused,
                targetBclm: status.targetBclm,
                lastHardwareError: status.lastHardwareError,
                calibrationPhase: status.config.calibration.phase
            )
            if fp != lastNotifiedFingerprint {
                lastNotifiedFingerprint = fp
                notify_post(VoltGuardPaths.statusChangedNotification)
            }
        }
    }

    @inline(__always)
    private func uptimeSeconds(nowNs: UInt64) -> Int {
        Int((nowNs &- startedAtNs) / 1_000_000_000)
    }

    private func buildStatusLocked(uptimeSec: Int) -> DaemonStatus {
        let decision = lastDecision
        let mode = decision?.mode ?? (config.enabled ? .holdingOnAC : .disabled)
        let targetBclm = Int(decision?.targetBclm ?? config.effectiveHardwareLimitForTarget)
        let statusNote = decision?.statusNote ?? ""

        return DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: pid,
            uptimeSeconds: uptimeSec,
            configRevision: configRevision,
            telemetry: lastTelemetry,
            config: config,
            mode: mode,
            targetBclm: targetBclm,
            lastAppliedBclm: lastAppliedBclm,
            lastHardwareError: lastHardwareError,
            lastHardwareVerifiedAt: lastHardwareVerifiedAt,
            sailingHolding: runtimeState.sailingHolding,
            heatPaused: runtimeState.heatPaused,
            ch0jCapability: ch0jCapability,
            ch0jActive: ch0jActive,
            statusNote: statusNote,
            lastCalibrationOutcome: runtimeState.lastCalibrationOutcome,
            lastCalibrationEndedAt: runtimeState.lastCalibrationEndedAt,
            lastFiredScheduleOccurrences: runtimeState.lastFiredScheduleOccurrences,
            estimatedCyclesSaved: runtimeState.estimatedCyclesSaved,
            protectedHoursOnAC: runtimeState.protectedHoursOnAC,
            savingsTrackingSince: runtimeState.savingsTrackingSince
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
        let uptime = uptimeSeconds(nowNs: nowNs)
        let status = buildStatusLocked(uptimeSec: uptime)
        return VoltGuardCodec.encodeResponse(
            IPCResponse(ok: true, status: status, message: message),
            appendNewline: true
        )
    }

    private func encodeMutationResponseLocked(
        successMessage: String,
        hardwareError: String?,
        nowNs: UInt64
    ) -> Data {
        let uptime = uptimeSeconds(nowNs: nowNs)
        let status = buildStatusLocked(uptimeSec: uptime)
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
        let uptime = uptimeSeconds(nowNs: nowNs)
        let status = buildStatusLocked(uptimeSec: uptime)
        return VoltGuardCodec.encodeResponse(
            IPCResponse(ok: false, error: error, status: status),
            appendNewline: true
        )
    }
}
