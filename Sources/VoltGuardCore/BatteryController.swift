import Foundation

public struct ControllerRuntimeState: Codable, Sendable, Equatable {
    public var sailingHolding: Bool
    public var heatPaused: Bool
    public var pausedBaselineSoc: Int?
    public var lastAppliedInhibitoryBclm: UInt8?
    public var lastScheduleMinuteKey: String?
    public var lastScheduleEvaluationAt: Date?
    /// Maps schedule UUID string -> last fired "YYYY-MM-DD-HH-MM" occurrence key.
    public var lastFiredScheduleOccurrences: [String: String]
    public var topUpReachedFullAt: Date?
    public var lastCalibrationOutcome: CalibrationOutcome
    public var lastCalibrationEndedAt: Date?

    public init(
        sailingHolding: Bool = false,
        heatPaused: Bool = false,
        pausedBaselineSoc: Int? = nil,
        lastAppliedInhibitoryBclm: UInt8? = nil,
        lastScheduleMinuteKey: String? = nil,
        lastScheduleEvaluationAt: Date? = nil,
        lastFiredScheduleOccurrences: [String: String] = [:],
        topUpReachedFullAt: Date? = nil,
        lastCalibrationOutcome: CalibrationOutcome = .none,
        lastCalibrationEndedAt: Date? = nil
    ) {
        self.sailingHolding = sailingHolding
        self.heatPaused = heatPaused
        self.pausedBaselineSoc = pausedBaselineSoc
        self.lastAppliedInhibitoryBclm = lastAppliedInhibitoryBclm
        self.lastScheduleMinuteKey = lastScheduleMinuteKey
        self.lastScheduleEvaluationAt = lastScheduleEvaluationAt
        self.lastFiredScheduleOccurrences = lastFiredScheduleOccurrences
        self.topUpReachedFullAt = topUpReachedFullAt
        self.lastCalibrationOutcome = lastCalibrationOutcome
        self.lastCalibrationEndedAt = lastCalibrationEndedAt
    }

    private enum CodingKeys: String, CodingKey {
        case sailingHolding, heatPaused, pausedBaselineSoc, lastAppliedInhibitoryBclm
        case lastScheduleMinuteKey, lastScheduleEvaluationAt, lastFiredScheduleOccurrences
        case topUpReachedFullAt, lastCalibrationOutcome, lastCalibrationEndedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sailingHolding = try c.decodeIfPresent(Bool.self, forKey: .sailingHolding) ?? false
        self.heatPaused = try c.decodeIfPresent(Bool.self, forKey: .heatPaused) ?? false
        self.pausedBaselineSoc = try c.decodeIfPresent(Int.self, forKey: .pausedBaselineSoc)
        self.lastAppliedInhibitoryBclm = try c.decodeIfPresent(UInt8.self, forKey: .lastAppliedInhibitoryBclm)
        self.lastScheduleMinuteKey = try c.decodeIfPresent(String.self, forKey: .lastScheduleMinuteKey)
        self.lastScheduleEvaluationAt = try c.decodeIfPresent(Date.self, forKey: .lastScheduleEvaluationAt)
        self.lastFiredScheduleOccurrences = try c.decodeIfPresent([String: String].self, forKey: .lastFiredScheduleOccurrences) ?? [:]
        self.topUpReachedFullAt = try c.decodeIfPresent(Date.self, forKey: .topUpReachedFullAt)
        self.lastCalibrationOutcome = try c.decodeIfPresent(CalibrationOutcome.self, forKey: .lastCalibrationOutcome) ?? .none
        self.lastCalibrationEndedAt = try c.decodeIfPresent(Date.self, forKey: .lastCalibrationEndedAt)
    }
}

public struct ControllerDecision: Sendable, Equatable {
    public var targetBclm: UInt8
    public var targetCh0j: Bool
    public var targetChargingEnabled: Bool
    public var targetFirmwareActive: Bool
    public var targetFirmwareUpper: UInt8
    public var targetFirmwareLower: UInt8
    public var mode: OperatingMode
    public var statusNote: String
    public var updatedConfig: VoltGuardConfig
    public var updatedState: ControllerRuntimeState
    public var preventSleep: Bool

    public init(
        targetBclm: UInt8,
        targetCh0j: Bool,
        targetChargingEnabled: Bool = true,
        targetFirmwareActive: Bool = false,
        targetFirmwareUpper: UInt8 = 100,
        targetFirmwareLower: UInt8 = 95,
        mode: OperatingMode,
        statusNote: String,
        updatedConfig: VoltGuardConfig,
        updatedState: ControllerRuntimeState,
        preventSleep: Bool
    ) {
        self.targetBclm = targetBclm
        self.targetCh0j = targetCh0j
        self.targetChargingEnabled = targetChargingEnabled
        self.targetFirmwareActive = targetFirmwareActive
        self.targetFirmwareUpper = targetFirmwareUpper
        self.targetFirmwareLower = targetFirmwareLower
        self.mode = mode
        self.statusNote = statusNote
        self.updatedConfig = updatedConfig
        self.updatedState = updatedState
        self.preventSleep = preventSleep
    }
}

public struct BatteryController: Sendable {
    public init() {}

    @inline(__always)
    private static func firmwareWindow(upper: Int, lower: Int? = nil) -> (upper: UInt8, lower: UInt8) {
        let u = max(11, min(100, upper))
        let l = max(10, min(u - 1, lower ?? (u - 5)))
        return (UInt8(u), UInt8(l))
    }

    @inline(__always)
    public func inhibitBclm(for soc: Int) -> UInt8 {
        UInt8(max(10, min(95, soc - 8)))
    }

    @inline(__always)
    public func hardwareBclm(for uiTarget: Int, offset: Int) -> UInt8 {
        if uiTarget >= 100 { return 100 }
        return UInt8(max(10, min(100, uiTarget - offset)))
    }

    public func evaluate(
        telemetry: BatteryTelemetry,
        config: VoltGuardConfig,
        state: ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        backend: ChargeControlBackend = .intelBCLM,
        isSleeping: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ControllerDecision {
        evaluateCore(
            telemetry: telemetry,
            config: config,
            state: state,
            ch0jCapability: ch0jCapability,
            backend: backend,
            isSleeping: isSleeping,
            now: now,
            calendar: calendar
        )
    }

    private func evaluateCore(
        telemetry: BatteryTelemetry,
        config: VoltGuardConfig,
        state: ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        backend: ChargeControlBackend = .intelBCLM,
        isSleeping: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ControllerDecision {
        var updatedConfig = config.clamped()
        var updatedState = state
        let effectiveOffset = backend.usesHardwareOffset ? updatedConfig.hardwareOffset : 0

        // Step 0: Schedules (always advance lastScheduleEvaluationAt when awake so re-enabling later never fires retroactively)
        if !isSleeping {
            var hasEnabled = false
            if updatedConfig.enabled {
                for s in updatedConfig.schedules where s.enabled {
                    hasEnabled = true
                    break
                }
            }
            if hasEnabled {
                applySchedulesIfNeeded(
                    config: &updatedConfig,
                    state: &updatedState,
                    now: now,
                    calendar: calendar
                )
            } else {
                updatedState.lastScheduleEvaluationAt = now
                updatedState.lastScheduleMinuteKey = nil
            }
        }

        // Step 1: Disabled
        if !updatedConfig.enabled {
            updatedState.sailingHolding = false
            updatedState.heatPaused = false
            updatedState.pausedBaselineSoc = nil
            updatedState.lastAppliedInhibitoryBclm = nil
            updatedState.topUpReachedFullAt = nil
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .disabled,
                statusNote: "VoltGuard disabled; restored Apple default charging (100%).",
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 1.5: Sample Validity Guard
        // Never allow an unavailable/empty IOKit sample (uiSoc == 0) to complete discharge,
        // advance calibration, trigger sailing transitions, or lift active heat/pause inhibition.
        if !telemetry.isSampleValid || !telemetry.hasSocReading {
            let safeBclm: UInt8
            let mode: OperatingMode
            var chargingEnabled = true
            var fwActive = false
            var fwUpper: UInt8 = 100
            var fwLower: UInt8 = 95
            if updatedState.heatPaused {
                safeBclm = updatedState.lastAppliedInhibitoryBclm
                    ?? inhibitBclm(for: updatedState.pausedBaselineSoc ?? 10)
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: Int(safeBclm))
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = .heatProtected
            } else if updatedConfig.pauseChargingActive {
                safeBclm = updatedState.lastAppliedInhibitoryBclm
                    ?? inhibitBclm(for: updatedState.pausedBaselineSoc ?? 10)
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: Int(safeBclm))
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = telemetry.externalConnected ? .pausedOnAC : .onBattery
            } else if updatedConfig.calibration.isActive {
                switch updatedConfig.calibration.phase {
                case .dischargingTo15, .holdingAt15:
                    safeBclm = updatedState.lastAppliedInhibitoryBclm ?? 10
                    chargingEnabled = false
                    fwActive = true; fwUpper = 15; fwLower = 10
                default:
                    safeBclm = 100
                    chargingEnabled = true
                    fwActive = false
                }
                mode = .calibrating
            } else if updatedConfig.topUpActive {
                safeBclm = 100
                chargingEnabled = true
                fwActive = false
                mode = telemetry.externalConnected ? .topUp : .onBattery
            } else if updatedConfig.sailingModeEnabled && backend.supportsSailingWindow && updatedState.sailingHolding {
                safeBclm = hardwareBclm(for: updatedConfig.sailingLowerBound(), offset: effectiveOffset)
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: updatedConfig.chargeLimitUI, lower: updatedConfig.sailingLowerBound())
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = telemetry.externalConnected ? .sailing : .onBattery
            } else {
                safeBclm = hardwareBclm(for: updatedConfig.chargeLimitUI, offset: effectiveOffset)
                chargingEnabled = true
                if updatedConfig.chargeLimitUI < 100 {
                    let w = Self.firmwareWindow(
                        upper: updatedConfig.chargeLimitUI,
                        lower: updatedConfig.sailingModeEnabled ? updatedConfig.sailingLowerBound() : (updatedConfig.chargeLimitUI - 1)
                    )
                    fwActive = true; fwUpper = w.upper; fwLower = w.lower
                }
                mode = telemetry.externalConnected ? .holdingOnAC : .onBattery
            }
            let note = backend.isIntelBCLM
                ? "Battery sensor unavailable — holding safe limit (\(safeBclm)%)."
                : "Battery sensor unavailable — holding safe charging state."
            return ControllerDecision(
                targetBclm: safeBclm,
                targetCh0j: false,
                targetChargingEnabled: chargingEnabled,
                targetFirmwareActive: fwActive,
                targetFirmwareUpper: fwUpper,
                targetFirmwareLower: fwLower,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 2: Update Heat Protection hysteresis state.
        // Require a valid, fresh (non-cached) positive temperature reading before releasing the thermal latch.
        if updatedConfig.heatProtectionEnabled {
            if telemetry.hasTemperatureReading && telemetry.temperatureIsFresh && telemetry.temperatureC > 0 {
                if telemetry.temperatureC >= updatedConfig.heatProtectionMaxTempC {
                    updatedState.heatPaused = true
                } else if updatedState.heatPaused && telemetry.temperatureC <= updatedConfig.heatProtectionResumeTempC {
                    updatedState.heatPaused = false
                }
            }
        } else {
            updatedState.heatPaused = false
        }

        // Step 2.5: Sleep Safety (NEVER enable CH0J while sleeping; preserve active heat/pause/low-calibration inhibition)
        if isSleeping {
            let safeBclm: UInt8
            let mode: OperatingMode
            var chargingEnabled = true
            var fwActive = false
            var fwUpper: UInt8 = 100
            var fwLower: UInt8 = 95
            if updatedState.heatPaused {
                safeBclm = inhibitBclm(for: telemetry.uiSoc)
                updatedState.lastAppliedInhibitoryBclm = safeBclm
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: Int(safeBclm))
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = .heatProtected
            } else if updatedConfig.pauseChargingActive {
                let baseline = updatedState.pausedBaselineSoc ?? telemetry.uiSoc
                updatedState.pausedBaselineSoc = baseline
                safeBclm = inhibitBclm(for: min(telemetry.uiSoc, baseline))
                updatedState.lastAppliedInhibitoryBclm = safeBclm
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: Int(safeBclm))
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = telemetry.externalConnected ? .pausedOnAC : .onBattery
            } else if updatedConfig.calibration.isActive {
                switch updatedConfig.calibration.phase {
                case .chargingTo100, .holdingAt100First, .rechargingTo100, .holdingAt100Final:
                    safeBclm = 100
                    chargingEnabled = true
                    fwActive = false
                case .dischargingTo15, .holdingAt15:
                    safeBclm = inhibitBclm(for: telemetry.uiSoc)
                    updatedState.lastAppliedInhibitoryBclm = safeBclm
                    chargingEnabled = false
                    let w = Self.firmwareWindow(upper: max(15, telemetry.uiSoc))
                    fwActive = true; fwUpper = w.upper; fwLower = w.lower
                case .idle:
                    safeBclm = hardwareBclm(for: updatedConfig.chargeLimitUI, offset: effectiveOffset)
                    if updatedConfig.chargeLimitUI < 100 {
                        let w = Self.firmwareWindow(upper: updatedConfig.chargeLimitUI, lower: updatedConfig.chargeLimitUI - 1)
                        fwActive = true; fwUpper = w.upper; fwLower = w.lower
                        chargingEnabled = backend.usesSoftwareChargingSwitch && updatedConfig.enforceOnSleepWake ? false : (telemetry.uiSoc < updatedConfig.chargeLimitUI)
                    }
                }
                mode = .calibrating
            } else if updatedConfig.topUpActive {
                safeBclm = 100
                chargingEnabled = true
                fwActive = false
                mode = .topUp
            } else if updatedConfig.sailingModeEnabled && backend.supportsSailingWindow && updatedState.sailingHolding {
                safeBclm = hardwareBclm(for: updatedConfig.sailingLowerBound(), offset: effectiveOffset)
                chargingEnabled = false
                let w = Self.firmwareWindow(upper: updatedConfig.chargeLimitUI, lower: updatedConfig.sailingLowerBound())
                fwActive = true; fwUpper = w.upper; fwLower = w.lower
                mode = telemetry.externalConnected ? .sailing : .onBattery
            } else {
                safeBclm = hardwareBclm(for: updatedConfig.chargeLimitUI, offset: effectiveOffset)
                if updatedConfig.chargeLimitUI < 100 {
                    let w = Self.firmwareWindow(
                        upper: updatedConfig.chargeLimitUI,
                        lower: updatedConfig.sailingModeEnabled ? updatedConfig.sailingLowerBound() : (updatedConfig.chargeLimitUI - 1)
                    )
                    fwActive = true; fwUpper = w.upper; fwLower = w.lower
                    // Binary SMC charging switches (CH0B/CH0C/CHTE) cannot stop at a percentage while asleep,
                    // so inhibit charging pre-sleep when enforcing a limit < 100%.
                    chargingEnabled = (backend.usesSoftwareChargingSwitch && updatedConfig.enforceOnSleepWake)
                        ? false
                        : (telemetry.uiSoc < updatedConfig.chargeLimitUI)
                }
                mode = telemetry.externalConnected ? .holdingOnAC : .onBattery
            }

            let sleepNote: String
            if backend.isIntelBCLM {
                sleepNote = "System sleeping; CH0J disabled and BCLM set to \(safeBclm)%."
            } else if !chargingEnabled && backend.usesSoftwareChargingSwitch {
                sleepNote = "System sleeping; charging disabled for safety (limit \(updatedConfig.chargeLimitUI)%)."
            } else {
                sleepNote = "System sleeping; holding limit \(updatedConfig.chargeLimitUI)%."
            }

            return ControllerDecision(
                targetBclm: safeBclm,
                targetCh0j: false,
                targetChargingEnabled: chargingEnabled,
                targetFirmwareActive: fwActive,
                targetFirmwareUpper: fwUpper,
                targetFirmwareLower: fwLower,
                mode: mode,
                statusNote: sleepNote,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 3: Active Heat Protection
        if updatedState.heatPaused {
            let inhibit = inhibitBclm(for: telemetry.uiSoc)
            updatedState.lastAppliedInhibitoryBclm = inhibit
            let w = Self.firmwareWindow(upper: Int(inhibit))
            let tempStr = telemetry.hasTemperatureReading && telemetry.temperatureC > 0
                ? "\(Self.formatOneDecimal(telemetry.temperatureC))°C"
                : "sensor unavailable"
            let resumeStr = Self.formatOneDecimal(updatedConfig.heatProtectionResumeTempC)
            return ControllerDecision(
                targetBclm: inhibit,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: w.upper,
                targetFirmwareLower: w.lower,
                mode: .heatProtected,
                statusNote: "Battery temp \(tempStr) — charging paused until <= \(resumeStr)°C.",
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 4: Calibration Mode (6-phase state machine)
        if updatedConfig.calibration.isActive {
            if let decision = evaluateCalibration(
                telemetry: telemetry,
                config: &updatedConfig,
                state: &updatedState,
                ch0jCapability: ch0jCapability,
                now: now
            ) {
                return decision
            }
            // Calibration completed or emergency-aborted -> fall through to restore normal limit
        }

        // Step 5: Forced Discharge
        if let rawTarget = updatedConfig.dischargeTargetUI {
            let safeTarget = max(VoltGuardConfig.Limits.dischargeTargetRange.lowerBound, rawTarget)
            let fw = Self.firmwareWindow(upper: safeTarget)
            if telemetry.uiSoc <= safeTarget {
                updatedConfig.dischargeTargetUI = nil
                // Fall through to holding at normal limit with CH0J off
            } else if ch0jCapability == .supported && telemetry.externalConnected {
                return ControllerDecision(
                    targetBclm: inhibitBclm(for: safeTarget),
                    targetCh0j: true,
                    targetChargingEnabled: false,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: .discharging,
                    statusNote: "Discharging via AC cutoff toward \(safeTarget)% (currently \(telemetry.uiSoc)%).",
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: updatedConfig.preventSleepDuringActiveOps
                )
            } else if !telemetry.externalConnected {
                return ControllerDecision(
                    targetBclm: hardwareBclm(for: updatedConfig.chargeLimitUI, offset: effectiveOffset),
                    targetCh0j: false,
                    targetChargingEnabled: false,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: .discharging,
                    statusNote: "Discharging on battery toward \(safeTarget)%",
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: updatedConfig.preventSleepDuringActiveOps
                )
            } else {
                return ControllerDecision(
                    targetBclm: inhibitBclm(for: telemetry.uiSoc),
                    targetCh0j: false,
                    targetChargingEnabled: false,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: .dischargingManualNeeded,
                    statusNote: ch0jCapability == .notPresent
                        ? "Automatic AC cutoff unavailable; unplug charger until \(safeTarget)%"
                        : "macOS blocks AC cutoff; unplug charger until \(safeTarget)%",
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: false
                )
            }
        }

        // Step 6: Top Up Mode
        if updatedConfig.topUpActive {
            if !telemetry.externalConnected && telemetry.uiSoc >= 98 {
                updatedConfig.topUpActive = false
                updatedState.topUpReachedFullAt = nil
                // Auto-cleared; fall through to normal limit
            } else {
                let isFull = telemetry.fullyCharged || telemetry.uiSoc >= 100
                if isFull && telemetry.externalConnected {
                    if updatedState.topUpReachedFullAt == nil {
                        updatedState.topUpReachedFullAt = now
                    }
                    if updatedConfig.topUpAutoRevertMinutes > 0,
                       let reachedAt = updatedState.topUpReachedFullAt,
                       now.timeIntervalSince(reachedAt) >= Double(updatedConfig.topUpAutoRevertMinutes * 60) {
                        updatedConfig.topUpActive = false
                        updatedState.topUpReachedFullAt = nil
                        // Auto-reverted after timeout; fall through to normal limit
                    }
                } else {
                    updatedState.topUpReachedFullAt = nil
                }

                if updatedConfig.topUpActive {
                    let note: String
                    if isFull {
                        note = "Top Up complete (100%). Unplug or cancel to restore \(updatedConfig.chargeLimitUI)% limit."
                    } else if !telemetry.externalConnected {
                        note = "Top Up paused on battery (\(telemetry.uiSoc)%). Reconnect power to charge to 100%."
                    } else {
                        note = "Topping up to 100% (currently \(telemetry.uiSoc)%)."
                    }
                    return ControllerDecision(
                        targetBclm: 100,
                        targetCh0j: false,
                        targetChargingEnabled: true,
                        targetFirmwareActive: false,
                        targetFirmwareUpper: 100,
                        targetFirmwareLower: 95,
                        mode: .topUp,
                        statusNote: note,
                        updatedConfig: updatedConfig,
                        updatedState: updatedState,
                        preventSleep: updatedConfig.preventSleepDuringActiveOps && telemetry.externalConnected && !isFull
                    )
                }
            }
        } else {
            updatedState.topUpReachedFullAt = nil
        }

        // Step 7: Pause Charging Now
        if updatedConfig.pauseChargingActive {
            let baseline = updatedState.pausedBaselineSoc ?? telemetry.uiSoc
            updatedState.pausedBaselineSoc = baseline
            let bclm = inhibitBclm(for: min(telemetry.uiSoc, baseline))
            let fw = Self.firmwareWindow(upper: Int(bclm))
            updatedState.lastAppliedInhibitoryBclm = bclm
            let mode: OperatingMode = telemetry.externalConnected ? .pausedOnAC : .onBattery
            let note = telemetry.externalConnected
                ? "Charging paused at \(telemetry.uiSoc)% on wall power."
                : "Charging paused (on battery at \(telemetry.uiSoc)%)."
            return ControllerDecision(
                targetBclm: bclm,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: fw.upper,
                targetFirmwareLower: fw.lower,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 8: Normal Limit & Sailing Mode (Charge Window)
        updatedState.pausedBaselineSoc = nil
        updatedState.lastAppliedInhibitoryBclm = nil
        let upper = updatedConfig.chargeLimitUI
        let lower = updatedConfig.sailingLowerBound(for: upper)

        if upper >= 100 {
            updatedState.sailingHolding = false
            let mode: OperatingMode = !telemetry.externalConnected
                ? .onBattery
                : (telemetry.isCharging ? .charging : .holdingOnAC)
            let note = normalStatusNote(mode: mode, upper: upper, bclm: 100, uiSoc: telemetry.uiSoc, backend: backend)
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                targetChargingEnabled: true,
                targetFirmwareActive: false,
                targetFirmwareUpper: 100,
                targetFirmwareLower: 95,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        if updatedConfig.sailingModeEnabled && backend.supportsSailingWindow && lower < upper {
            if telemetry.uiSoc >= upper {
                updatedState.sailingHolding = true
            } else if telemetry.uiSoc <= lower {
                updatedState.sailingHolding = false
            }

            let fw = Self.firmwareWindow(upper: upper, lower: lower)
            if updatedState.sailingHolding {
                let bclm = hardwareBclm(for: lower, offset: effectiveOffset)
                let mode: OperatingMode = telemetry.externalConnected ? .sailing : .onBattery
                let note = Self.makeSailingNote(
                    external: telemetry.externalConnected,
                    lower: lower,
                    upper: upper,
                    uiSoc: telemetry.uiSoc
                )
                return ControllerDecision(
                    targetBclm: bclm,
                    targetCh0j: false,
                    targetChargingEnabled: false,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: mode,
                    statusNote: note,
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: false
                )
            } else {
                let bclm = hardwareBclm(for: upper, offset: effectiveOffset)
                let mode: OperatingMode = !telemetry.externalConnected
                    ? .onBattery
                    : (telemetry.isCharging ? .charging : .holdingOnAC)
                let note = normalStatusNote(mode: mode, upper: upper, bclm: bclm, uiSoc: telemetry.uiSoc, backend: backend)
                return ControllerDecision(
                    targetBclm: bclm,
                    targetCh0j: false,
                    targetChargingEnabled: true,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: mode,
                    statusNote: note,
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: false
                )
            }
        } else {
            updatedState.sailingHolding = false
            let bclm = hardwareBclm(for: upper, offset: effectiveOffset)
            let fw = Self.firmwareWindow(upper: upper, lower: upper - 1)
            let mode: OperatingMode = !telemetry.externalConnected
                ? .onBattery
                : (telemetry.isCharging ? .charging : .holdingOnAC)
            let note = normalStatusNote(mode: mode, upper: upper, bclm: bclm, uiSoc: telemetry.uiSoc, backend: backend)
            return ControllerDecision(
                targetBclm: bclm,
                targetCh0j: false,
                targetChargingEnabled: telemetry.uiSoc < upper,
                targetFirmwareActive: true,
                targetFirmwareUpper: fw.upper,
                targetFirmwareLower: fw.lower,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }
    }

    // MARK: - Date Components & Status Note Formatting

    private static func dateComponents(
        for date: Date,
        calendar: Calendar
    ) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, weekday: Int)? {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        guard let y = comps.year, let mo = comps.month, let d = comps.day,
              let h = comps.hour, let mi = comps.minute, let w = comps.weekday else {
            return nil
        }
        return (y, mo, d, h, mi, w)
    }

    private static func makeSailingNote(external: Bool, lower: Int, upper: Int, uiSoc: Int) -> String {
        if external {
            return "Sailing on wall power (\(lower)%–\(upper)%, currently \(uiSoc)%)."
        }
        return "Running on battery (\(uiSoc)%); sailing resumes charging at \(lower)%."
    }

    private static func formatMinuteKey(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> String {
        String(format: "%04d-%02d-%02d-%02d-%02d", max(0, min(9999, year)), month, day, hour, minute)
    }

    private static func formatOneDecimal(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    // MARK: - Schedules (Per-Schedule Persistence + Sleep Catch-Up)

    private func applySchedulesIfNeeded(
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        now: Date,
        calendar: Calendar
    ) {
        guard let nowComps = Self.dateComponents(for: now, calendar: calendar) else { return }
        let currentMinuteKey = Self.formatMinuteKey(
            year: nowComps.year, month: nowComps.month, day: nowComps.day,
            hour: nowComps.hour, minute: nowComps.minute
        )

        let prevEval = state.lastScheduleEvaluationAt
        let nowMinuteIdx = Int64(floor(now.timeIntervalSince1970 / 60.0))
        let prevMinuteIdx = prevEval.map { Int64(floor($0.timeIntervalSince1970 / 60.0)) }
        defer {
            state.lastScheduleMinuteKey = currentMinuteKey
            state.lastScheduleEvaluationAt = now
        }

        // Fast path: same absolute minute already evaluated with no sleep/DST gap
        if currentMinuteKey == state.lastScheduleMinuteKey && prevMinuteIdx == nowMinuteIdx {
            return
        }

        var modified = false

        // 1. If we skipped at least one full calendar minute boundary (bounded to last 24h),
        //    catch up missed non-disruptive schedules in chronological order in O(schedules) time
        //    instead of iterating minute-by-minute across up to 1,440 minutes.
        if let prevMinuteIdx {
            if nowMinuteIdx - prevMinuteIdx >= 2 {
                let minAllowedMinute = nowMinuteIdx - 1_440 // cap catch-up to 24 hours
                let startMinute = max(prevMinuteIdx + 1, minAllowedMinute)
                let endMinute = nowMinuteIdx - 1 // exclude current minute (handled below)
                if startMinute <= endMinute {
                    let topUpCatchUpCutoffSec = now.timeIntervalSince1970 - 7_200 // only catch up Top Up within 2h
                    let searchAnchor = Date(timeIntervalSince1970: Double(startMinute * 60) - 1.0)

                    struct MissedEvent {
                        let minuteIdx: Int64
                        let scheduleOrder: Int
                        let key: String
                        let schedule: ChargeSchedule
                    }
                    var missed: [MissedEvent] = []
                    for (schedIdx, schedule) in config.schedules.enumerated() where schedule.enabled {
                        // Never retroactively launch disruptive multi-hour calibration after sleep
                        if schedule.action == .startCalibration { continue }
                        var seenMinuteIdxs = Set<Int64>()
                        for wd in schedule.weekdays where (1...7).contains(wd) {
                            let target = DateComponents(
                                hour: schedule.hour,
                                minute: schedule.minute,
                                second: 0,
                                weekday: wd
                            )
                            // Check both .first and .last repeatedTimePolicy with .strict matching so:
                            // - Spring-forward nonexistent local times are never matched.
                            // - Fall-back repeated hours are found even if only the second occurrence falls in-window.
                            for repeatPolicy: Calendar.RepeatedTimePolicy in [.first, .last] {
                                calendar.enumerateDates(
                                    startingAfter: searchAnchor,
                                    matching: target,
                                    matchingPolicy: .strict,
                                    repeatedTimePolicy: repeatPolicy,
                                    direction: .forward
                                ) { matchDate, _, stop in
                                    guard let fireDate = matchDate else {
                                        stop = true
                                        return
                                    }
                                    let fireSec = fireDate.timeIntervalSince1970
                                    let fireMinuteIdx = Int64(floor(fireSec / 60.0))
                                    if fireMinuteIdx > endMinute {
                                        stop = true
                                        return
                                    }
                                    guard fireMinuteIdx >= startMinute else { return }
                                    guard seenMinuteIdxs.insert(fireMinuteIdx).inserted else { return }
                                    // Only catch up Top Up if missed recently (<= 2 hours ago)
                                    if schedule.action == .topUp && fireSec < topUpCatchUpCutoffSec {
                                        return
                                    }
                                    guard let c = Self.dateComponents(for: fireDate, calendar: calendar) else { return }
                                    let key = Self.formatMinuteKey(
                                        year: c.year, month: c.month, day: c.day,
                                        hour: c.hour, minute: c.minute
                                    )
                                    missed.append(MissedEvent(
                                        minuteIdx: fireMinuteIdx,
                                        scheduleOrder: schedIdx,
                                        key: key,
                                        schedule: schedule
                                    ))
                                }
                            }
                        }
                    }

                    if missed.count > 1 {
                        missed.sort {
                            if $0.minuteIdx != $1.minuteIdx { return $0.minuteIdx < $1.minuteIdx }
                            return $0.scheduleOrder < $1.scheduleOrder
                        }
                    }

                    for ev in missed {
                        let schedId = ev.schedule.id.uuidString
                        if state.lastFiredScheduleOccurrences[schedId] == ev.key { continue }
                        executeSchedule(ev.schedule, config: &config, state: &state, now: now)
                        state.lastFiredScheduleOccurrences[schedId] = ev.key
                        modified = true
                    }
                }
            }
        }

        // 2. Evaluate exact current minute
        for schedule in config.schedules where schedule.enabled {
            guard schedule.hour == nowComps.hour,
                  schedule.minute == nowComps.minute,
                  schedule.weekdays.contains(nowComps.weekday) else {
                continue
            }
            let schedId = schedule.id.uuidString
            if state.lastFiredScheduleOccurrences[schedId] == currentMinuteKey {
                continue
            }
            // Do not let a recurring calibration schedule clobber an already-running calibration
            if schedule.action == .startCalibration && config.calibration.isActive {
                state.lastFiredScheduleOccurrences[schedId] = currentMinuteKey
                continue
            }
            executeSchedule(schedule, config: &config, state: &state, now: now)
            state.lastFiredScheduleOccurrences[schedId] = currentMinuteKey
            modified = true
        }

        if modified {
            config = config.clamped()
        }
    }

    private func executeSchedule(
        _ schedule: ChargeSchedule,
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        now: Date
    ) {
        switch schedule.action {
        case .setLimit:
            if let limit = schedule.limitValue {
                if limit > config.chargeLimitUI {
                    state.sailingHolding = false
                }
                config.chargeLimitUI = limit
            }
            config.topUpActive = false
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .topUp:
            config.topUpActive = true
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .startCalibration:
            let hold = schedule.holdDurationSeconds
                ?? (config.calibration.holdDurationSeconds > 0
                    ? config.calibration.holdDurationSeconds
                    : VoltGuardConfig.Limits.defaultCalibrationHoldSeconds)
            config.calibration = CalibrationState(
                phase: .chargingTo100,
                phaseStartedAt: now,
                holdDurationSeconds: hold,
                needsManualUnplug: false,
                needsManualPlugIn: false
            )
            config.topUpActive = false
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .enableSailing:
            config.sailingModeEnabled = true
        case .disableSailing:
            config.sailingModeEnabled = false
        }
    }

    // MARK: - Calibration State Machine

    private func evaluateCalibration(
        telemetry: BatteryTelemetry,
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        now: Date
    ) -> ControllerDecision? {
        var cal = config.calibration
        if cal.phaseStartedAt == nil {
            cal.phaseStartedAt = now
        }

        // Emergency low-battery safety abort when unplugged during calibration
        if !telemetry.externalConnected && telemetry.uiSoc <= VoltGuardConfig.Limits.calibrationEmergencyAbortSoc {
            config.calibration = CalibrationState(phase: .idle)
            state.lastCalibrationOutcome = .emergencyAborted
            state.lastCalibrationEndedAt = now
            return nil
        }

        let allowPreventSleep = config.preventSleepDuringActiveOps

        switch cal.phase {
        case .idle:
            return nil

        case .chargingTo100:
            if telemetry.fullyCharged || telemetry.uiSoc >= 100 {
                cal.phase = .holdingAt100First
                cal.phaseStartedAt = now
                cal.holdAccumulatedSeconds = 0
                cal.lastHoldTickAt = telemetry.externalConnected ? now : nil
                cal.needsManualUnplug = false
                cal.needsManualPlugIn = !telemetry.externalConnected
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — starting hold at 100%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: allowPreventSleep && telemetry.externalConnected
                )
            }
            cal.needsManualUnplug = false
            cal.needsManualPlugIn = !telemetry.externalConnected
            config.calibration = cal
            let note = telemetry.externalConnected
                ? "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%."
                : "\(cal.phase.displayName) — connect power adapter to charge to 100% (\(telemetry.uiSoc)%)."
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: note,
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep && telemetry.externalConnected
            )

        case .holdingAt100First:
            let eligible = telemetry.externalConnected && (telemetry.fullyCharged || telemetry.uiSoc >= 99)
            advanceHoldProgress(&cal, eligible: eligible, now: now)
            if eligible && cal.holdAccumulatedSeconds >= Double(cal.holdDurationSeconds) {
                cal.phase = .dischargingTo15
                cal.phaseStartedAt = now
                cal.holdAccumulatedSeconds = 0
                cal.lastHoldTickAt = nil
                cal.needsManualPlugIn = false
                config.calibration = cal
                return evaluateCalibrationDischargePhase(
                    telemetry: telemetry,
                    cal: &cal,
                    config: &config,
                    state: state,
                    ch0jCapability: ch0jCapability,
                    now: now
                )
            }
            cal.needsManualUnplug = false
            cal.needsManualPlugIn = !telemetry.externalConnected
            config.calibration = cal
            let remaining = remainingLabel(elapsed: cal.holdAccumulatedSeconds, duration: cal.holdDurationSeconds)
            let note = eligible
                ? "\(cal.phase.displayName) — \(remaining) remaining."
                : "\(cal.phase.displayName) — paused (\(remaining) remaining); keep power adapter connected at 100%."
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: note,
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep && telemetry.externalConnected
            )

        case .dischargingTo15:
            return evaluateCalibrationDischargePhase(
                telemetry: telemetry,
                cal: &cal,
                config: &config,
                state: state,
                ch0jCapability: ch0jCapability,
                now: now
            )

        case .holdingAt15:
            cal.needsManualUnplug = false
            // If unplugged at <=15%, pause hold timer, require AC reconnect, and NEVER hold a wake lock while draining
            if !telemetry.externalConnected {
                cal.lastHoldTickAt = nil
                cal.needsManualPlugIn = true
                config.calibration = cal
                let inhibit = inhibitBclm(for: telemetry.uiSoc)
                state.lastAppliedInhibitoryBclm = inhibit
                let fw = Self.firmwareWindow(upper: max(15, telemetry.uiSoc))
                return ControllerDecision(
                    targetBclm: inhibit,
                    targetCh0j: false,
                    targetChargingEnabled: false,
                    targetFirmwareActive: true,
                    targetFirmwareUpper: fw.upper,
                    targetFirmwareLower: fw.lower,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — reconnect power adapter (currently \(telemetry.uiSoc)%).",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: false
                )
            }

            cal.needsManualPlugIn = false
            advanceHoldProgress(&cal, eligible: true, now: now)
            if cal.holdAccumulatedSeconds >= Double(cal.holdDurationSeconds) {
                cal.phase = .rechargingTo100
                cal.phaseStartedAt = now
                cal.holdAccumulatedSeconds = 0
                cal.lastHoldTickAt = nil
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    targetChargingEnabled: true,
                    targetFirmwareActive: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: allowPreventSleep
                )
            }
            config.calibration = cal
            let remaining = remainingLabel(elapsed: cal.holdAccumulatedSeconds, duration: cal.holdDurationSeconds)
            let inhibit = inhibitBclm(for: telemetry.uiSoc)
            state.lastAppliedInhibitoryBclm = inhibit
            let fw = Self.firmwareWindow(upper: max(15, telemetry.uiSoc))
            return ControllerDecision(
                targetBclm: inhibit,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: fw.upper,
                targetFirmwareLower: fw.lower,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — \(remaining) remaining.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep
            )

        case .rechargingTo100:
            cal.needsManualUnplug = false
            if !telemetry.externalConnected {
                cal.needsManualPlugIn = true
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — reconnect power adapter to recharge (currently \(telemetry.uiSoc)%).",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: false
                )
            }
            cal.needsManualPlugIn = false
            if telemetry.fullyCharged || telemetry.uiSoc >= 100 {
                cal.phase = .holdingAt100Final
                cal.phaseStartedAt = now
                cal.holdAccumulatedSeconds = 0
                cal.lastHoldTickAt = now
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — starting final hold at 100%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: allowPreventSleep
                )
            }
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep
            )

        case .holdingAt100Final:
            let eligible = telemetry.externalConnected && (telemetry.fullyCharged || telemetry.uiSoc >= 99)
            advanceHoldProgress(&cal, eligible: eligible, now: now)
            if eligible && cal.holdAccumulatedSeconds >= Double(cal.holdDurationSeconds) {
                config.calibration = CalibrationState()
                state.lastCalibrationOutcome = .completed
                state.lastCalibrationEndedAt = now
                return nil
            }
            cal.needsManualUnplug = false
            cal.needsManualPlugIn = !telemetry.externalConnected
            config.calibration = cal
            let remaining = remainingLabel(elapsed: cal.holdAccumulatedSeconds, duration: cal.holdDurationSeconds)
            let note = eligible
                ? "\(cal.phase.displayName) — \(remaining) remaining."
                : "\(cal.phase.displayName) — paused (\(remaining) remaining); keep power adapter connected at 100%."
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: note,
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep && telemetry.externalConnected
            )
        }
    }

    private func advanceHoldProgress(_ cal: inout CalibrationState, eligible: Bool, now: Date) {
        guard eligible else {
            cal.lastHoldTickAt = nil
            return
        }
        if let lastTick = cal.lastHoldTickAt {
            let delta = now.timeIntervalSince(lastTick)
            if delta > 0 {
                cal.holdAccumulatedSeconds += delta
            }
        } else if cal.holdAccumulatedSeconds == 0 && !cal.needsManualPlugIn, let started = cal.phaseStartedAt {
            let delta = now.timeIntervalSince(started)
            if delta > 0 {
                cal.holdAccumulatedSeconds += delta
            }
        }
        cal.lastHoldTickAt = now
    }

    private func evaluateCalibrationDischargePhase(
        telemetry: BatteryTelemetry,
        cal: inout CalibrationState,
        config: inout VoltGuardConfig,
        state: ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        now: Date
    ) -> ControllerDecision {
        let allowPreventSleep = config.preventSleepDuringActiveOps

        if telemetry.uiSoc <= 15 {
            cal.phase = .holdingAt15
            cal.phaseStartedAt = now
            cal.holdAccumulatedSeconds = 0
            cal.lastHoldTickAt = telemetry.externalConnected ? now : nil
            cal.needsManualUnplug = false
            cal.needsManualPlugIn = !telemetry.externalConnected
            config.calibration = cal
            let note = telemetry.externalConnected
                ? "\(cal.phase.displayName) — reached \(telemetry.uiSoc)%."
                : "\(cal.phase.displayName) — reached \(telemetry.uiSoc)%; reconnect power adapter."
            let fw = Self.firmwareWindow(upper: max(15, telemetry.uiSoc))
            return ControllerDecision(
                targetBclm: inhibitBclm(for: telemetry.uiSoc),
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: fw.upper,
                targetFirmwareLower: fw.lower,
                mode: .calibrating,
                statusNote: note,
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep && telemetry.externalConnected
            )
        }

        if ch0jCapability == .supported && telemetry.externalConnected {
            cal.needsManualUnplug = false
            cal.needsManualPlugIn = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 10,
                targetCh0j: true,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: 15,
                targetFirmwareLower: 10,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) via AC cutoff — currently \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: allowPreventSleep
            )
        }

        if telemetry.externalConnected {
            cal.needsManualUnplug = true
            cal.needsManualPlugIn = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 10,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: 15,
                targetFirmwareLower: 10,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — unplug charger until 15% (currently \(telemetry.uiSoc)%).",
                updatedConfig: config,
                updatedState: state,
                preventSleep: false
            )
        }

        cal.needsManualUnplug = false
        cal.needsManualPlugIn = false
        config.calibration = cal
        return ControllerDecision(
            targetBclm: 10,
            targetCh0j: false,
            targetChargingEnabled: false,
            targetFirmwareActive: true,
            targetFirmwareUpper: 15,
            targetFirmwareLower: 10,
            mode: .calibrating,
            statusNote: "\(cal.phase.displayName) on battery — currently \(telemetry.uiSoc)%.",
            updatedConfig: config,
            updatedState: state,
            preventSleep: allowPreventSleep
        )
    }

    private func remainingLabel(elapsed: TimeInterval, duration: Int) -> String {
        let remainingSec = max(0, Int(ceil(Double(duration) - elapsed)))
        if remainingSec >= 60 {
            let mins = Int(ceil(Double(remainingSec) / 60.0))
            return "\(mins) min"
        }
        return "\(remainingSec) sec"
    }

    private func normalStatusNote(
        mode: OperatingMode,
        upper: Int,
        bclm: UInt8,
        uiSoc: Int,
        backend: ChargeControlBackend
    ) -> String {
        switch mode {
        case .onBattery:
            return "Running on battery (\(uiSoc)%); charge limit \(upper)%."
        case .charging:
            if backend.isIntelBCLM {
                return "Charging toward \(upper)% limit (BCLM \(bclm)%, currently \(uiSoc)%)."
            }
            return "Charging toward \(upper)% limit (\(backend.shortBadgeLabel), currently \(uiSoc)%)."
        case .holdingOnAC:
            if backend.isIntelBCLM {
                return "Running on wall power at \(upper)% limit (BCLM \(bclm)%)."
            }
            return "Running on wall power at \(upper)% limit (\(backend.shortBadgeLabel))."
        default:
            return mode.displayTitle
        }
    }
}
