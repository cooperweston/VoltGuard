import Foundation

public struct ControllerRuntimeState: Codable, Sendable, Equatable {
    public var sailingHolding: Bool
    public var heatPaused: Bool
    public var pausedBaselineSoc: Int?
    public var lastScheduleMinuteKey: String?

    public init(
        sailingHolding: Bool = false,
        heatPaused: Bool = false,
        pausedBaselineSoc: Int? = nil,
        lastScheduleMinuteKey: String? = nil
    ) {
        self.sailingHolding = sailingHolding
        self.heatPaused = heatPaused
        self.pausedBaselineSoc = pausedBaselineSoc
        self.lastScheduleMinuteKey = lastScheduleMinuteKey
    }
}

public struct ControllerDecision: Sendable, Equatable {
    public var targetBclm: UInt8
    public var targetCh0j: Bool
    public var mode: OperatingMode
    public var statusNote: String
    public var updatedConfig: VoltGuardConfig
    public var updatedState: ControllerRuntimeState
    public var preventSleep: Bool

    public init(
        targetBclm: UInt8,
        targetCh0j: Bool,
        mode: OperatingMode,
        statusNote: String,
        updatedConfig: VoltGuardConfig,
        updatedState: ControllerRuntimeState,
        preventSleep: Bool
    ) {
        self.targetBclm = targetBclm
        self.targetCh0j = targetCh0j
        self.mode = mode
        self.statusNote = statusNote
        self.updatedConfig = updatedConfig
        self.updatedState = updatedState
        self.preventSleep = preventSleep
    }
}

public struct BatteryController: Sendable {
    public init() {}

    public func inhibitBclm(for soc: Int) -> UInt8 {
        UInt8(max(10, min(95, soc - 8)))
    }

    public func hardwareBclm(for uiTarget: Int, offset: Int) -> UInt8 {
        if uiTarget >= 100 { return 100 }
        return UInt8(max(10, min(100, uiTarget - offset)))
    }

    public func evaluate(
        telemetry: BatteryTelemetry,
        config: VoltGuardConfig,
        state: ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        isSleeping: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ControllerDecision {
        var updatedConfig = config.clamped()
        var updatedState = state

        // Step 0: Schedules (only when enabled)
        if updatedConfig.enabled {
            applySchedulesIfNeeded(
                config: &updatedConfig,
                state: &updatedState,
                now: now,
                calendar: calendar
            )
        }

        // Step 1: Disabled
        if !updatedConfig.enabled {
            updatedState.sailingHolding = false
            updatedState.heatPaused = false
            updatedState.pausedBaselineSoc = nil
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

        // Step 2: Sleep Safety (NEVER enable CH0J while sleeping)
        if isSleeping {
            let safeBclm: UInt8
            let mode: OperatingMode
            if updatedConfig.calibration.isActive {
                switch updatedConfig.calibration.phase {
                case .chargingTo100, .holdingAt100First, .rechargingTo100, .holdingAt100Final:
                    safeBclm = 100
                case .dischargingTo15, .holdingAt15, .idle:
                    safeBclm = hardwareBclm(
                        for: updatedConfig.chargeLimitUI,
                        offset: updatedConfig.hardwareOffset
                    )
                }
                mode = .calibrating
            } else if updatedConfig.topUpActive {
                safeBclm = 100
                mode = .topUp
            } else {
                safeBclm = hardwareBclm(
                    for: updatedConfig.chargeLimitUI,
                    offset: updatedConfig.hardwareOffset
                )
                mode = telemetry.externalConnected ? .holdingOnAC : .onBattery
            }

            return ControllerDecision(
                targetBclm: safeBclm,
                targetCh0j: false,
                mode: mode,
                statusNote: "System sleeping; CH0J disabled and BCLM set to \(safeBclm)%.",
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 3: Heat Protection (with hysteresis)
        if updatedConfig.heatProtectionEnabled {
            if telemetry.temperatureC >= updatedConfig.heatProtectionMaxTempC {
                updatedState.heatPaused = true
            } else if updatedState.heatPaused && telemetry.temperatureC <= updatedConfig.heatProtectionResumeTempC {
                updatedState.heatPaused = false
            }
        } else {
            updatedState.heatPaused = false
        }

        if updatedState.heatPaused {
            let tempStr = String(format: "%.1f", telemetry.temperatureC)
            let resumeStr = String(format: "%.1f", updatedConfig.heatProtectionResumeTempC)
            return ControllerDecision(
                targetBclm: inhibitBclm(for: telemetry.uiSoc),
                targetCh0j: false,
                mode: .heatProtected,
                statusNote: "Battery temp \(tempStr)°C — charging paused until <= \(resumeStr)°C.",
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
            // Calibration completed -> fall through to restore normal limit
        }

        // Step 5: Forced Discharge
        if let rawTarget = updatedConfig.dischargeTargetUI {
            let safeTarget = max(15, rawTarget)
            if telemetry.uiSoc <= safeTarget {
                updatedConfig.dischargeTargetUI = nil
                // Fall through to holding at normal limit with CH0J off
            } else if ch0jCapability == .supported && telemetry.externalConnected {
                return ControllerDecision(
                    targetBclm: inhibitBclm(for: safeTarget),
                    targetCh0j: true,
                    mode: .discharging,
                    statusNote: "Discharging via AC cutoff (CH0J) toward \(safeTarget)% (currently \(telemetry.uiSoc)%).",
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: updatedConfig.preventSleepDuringActiveOps
                )
            } else if !telemetry.externalConnected {
                return ControllerDecision(
                    targetBclm: hardwareBclm(
                        for: updatedConfig.chargeLimitUI,
                        offset: updatedConfig.hardwareOffset
                    ),
                    targetCh0j: false,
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
                    mode: .dischargingManualNeeded,
                    statusNote: "macOS blocks AC cutoff (CH0J); unplug charger until \(safeTarget)%",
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
                // Auto-cleared; fall through to normal limit
            } else {
                let isFull = telemetry.fullyCharged || telemetry.uiSoc >= 100
                let note: String
                if isFull {
                    note = "Top Up complete (100%). Unplug or cancel to restore \(updatedConfig.chargeLimitUI)% limit."
                } else {
                    note = "Topping up to 100% (currently \(telemetry.uiSoc)%)."
                }
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .topUp,
                    statusNote: note,
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: updatedConfig.preventSleepDuringActiveOps && !isFull
                )
            }
        }

        // Step 7: Pause Charging Now
        if updatedConfig.pauseChargingActive {
            let baseline = updatedState.pausedBaselineSoc ?? telemetry.uiSoc
            updatedState.pausedBaselineSoc = baseline
            let bclm = inhibitBclm(for: min(telemetry.uiSoc, baseline))
            let mode: OperatingMode = telemetry.externalConnected ? .pausedOnAC : .onBattery
            let note = telemetry.externalConnected
                ? "Charging paused at \(telemetry.uiSoc)% on wall power."
                : "Charging paused (on battery at \(telemetry.uiSoc)%)."
            return ControllerDecision(
                targetBclm: bclm,
                targetCh0j: false,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }

        // Step 8: Normal Limit & Sailing Mode
        updatedState.pausedBaselineSoc = nil
        let upper = updatedConfig.chargeLimitUI
        let lower = max(20, upper - updatedConfig.sailingDifference)

        if updatedConfig.sailingModeEnabled && upper < 100 {
            if telemetry.uiSoc >= upper {
                updatedState.sailingHolding = true
            } else if telemetry.uiSoc <= lower {
                updatedState.sailingHolding = false
            }

            if updatedState.sailingHolding {
                let bclm = hardwareBclm(for: lower, offset: updatedConfig.hardwareOffset)
                let mode: OperatingMode = telemetry.externalConnected ? .sailing : .onBattery
                let note = telemetry.externalConnected
                    ? "Sailing on wall power (\(lower)%–\(upper)%, currently \(telemetry.uiSoc)%)."
                    : "Running on battery (\(telemetry.uiSoc)%); sailing resumes charging at \(lower)%."
                return ControllerDecision(
                    targetBclm: bclm,
                    targetCh0j: false,
                    mode: mode,
                    statusNote: note,
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: false
                )
            } else {
                let bclm = hardwareBclm(for: upper, offset: updatedConfig.hardwareOffset)
                let mode: OperatingMode = !telemetry.externalConnected
                    ? .onBattery
                    : (telemetry.isCharging ? .charging : .holdingOnAC)
                let note = normalStatusNote(mode: mode, upper: upper, bclm: bclm, uiSoc: telemetry.uiSoc)
                return ControllerDecision(
                    targetBclm: bclm,
                    targetCh0j: false,
                    mode: mode,
                    statusNote: note,
                    updatedConfig: updatedConfig,
                    updatedState: updatedState,
                    preventSleep: false
                )
            }
        } else {
            updatedState.sailingHolding = false
            let bclm = hardwareBclm(for: upper, offset: updatedConfig.hardwareOffset)
            let mode: OperatingMode = !telemetry.externalConnected
                ? .onBattery
                : (telemetry.isCharging ? .charging : .holdingOnAC)
            let note = normalStatusNote(mode: mode, upper: upper, bclm: bclm, uiSoc: telemetry.uiSoc)
            return ControllerDecision(
                targetBclm: bclm,
                targetCh0j: false,
                mode: mode,
                statusNote: note,
                updatedConfig: updatedConfig,
                updatedState: updatedState,
                preventSleep: false
            )
        }
    }

    // MARK: - Private Helpers

    private func applySchedulesIfNeeded(
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        now: Date,
        calendar: Calendar
    ) {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
        guard let year = comps.year,
              let month = comps.month,
              let day = comps.day,
              let hour = comps.hour,
              let minute = comps.minute,
              let weekday = comps.weekday else {
            return
        }

        let minuteKey = String(format: "%04d-%02d-%02d-%02d-%02d", year, month, day, hour, minute)
        guard minuteKey != state.lastScheduleMinuteKey else {
            return
        }

        for schedule in config.schedules where schedule.enabled {
            guard schedule.weekdays.contains(weekday),
                  schedule.hour == hour,
                  schedule.minute == minute else {
                continue
            }

            switch schedule.action {
            case .setLimit:
                if let limit = schedule.limitValue {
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
                let hold = config.calibration.holdDurationSeconds > 0
                    ? config.calibration.holdDurationSeconds
                    : 3600
                config.calibration = CalibrationState(
                    phase: .chargingTo100,
                    phaseStartedAt: now,
                    holdDurationSeconds: hold,
                    needsManualUnplug: false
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

        config = config.clamped()
        state.lastScheduleMinuteKey = minuteKey
    }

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

        switch cal.phase {
        case .idle:
            return nil

        case .chargingTo100:
            if telemetry.fullyCharged || telemetry.uiSoc >= 100 {
                cal.phase = .holdingAt100First
                cal.phaseStartedAt = now
                cal.needsManualUnplug = false
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — starting hold at 100%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: true
                )
            }
            cal.needsManualUnplug = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )

        case .holdingAt100First:
            let elapsed = now.timeIntervalSince(cal.phaseStartedAt ?? now)
            if elapsed >= Double(cal.holdDurationSeconds) {
                cal.phase = .dischargingTo15
                cal.phaseStartedAt = now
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
            config.calibration = cal
            let remaining = remainingLabel(elapsed: elapsed, duration: cal.holdDurationSeconds)
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — \(remaining) remaining.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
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
            let elapsed = now.timeIntervalSince(cal.phaseStartedAt ?? now)
            if elapsed >= Double(cal.holdDurationSeconds) {
                cal.phase = .rechargingTo100
                cal.phaseStartedAt = now
                cal.needsManualUnplug = false
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: true
                )
            }
            cal.needsManualUnplug = false
            config.calibration = cal
            let remaining = remainingLabel(elapsed: elapsed, duration: cal.holdDurationSeconds)
            return ControllerDecision(
                targetBclm: inhibitBclm(for: telemetry.uiSoc),
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — \(remaining) remaining.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )

        case .rechargingTo100:
            if telemetry.fullyCharged || telemetry.uiSoc >= 100 {
                cal.phase = .holdingAt100Final
                cal.phaseStartedAt = now
                cal.needsManualUnplug = false
                config.calibration = cal
                return ControllerDecision(
                    targetBclm: 100,
                    targetCh0j: false,
                    mode: .calibrating,
                    statusNote: "\(cal.phase.displayName) — starting final hold at 100%.",
                    updatedConfig: config,
                    updatedState: state,
                    preventSleep: true
                )
            }
            cal.needsManualUnplug = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — currently \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )

        case .holdingAt100Final:
            let elapsed = now.timeIntervalSince(cal.phaseStartedAt ?? now)
            if elapsed >= Double(cal.holdDurationSeconds) {
                config.calibration = CalibrationState()
                return nil
            }
            cal.needsManualUnplug = false
            config.calibration = cal
            let remaining = remainingLabel(elapsed: elapsed, duration: cal.holdDurationSeconds)
            return ControllerDecision(
                targetBclm: 100,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — \(remaining) remaining.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )
        }
    }

    private func evaluateCalibrationDischargePhase(
        telemetry: BatteryTelemetry,
        cal: inout CalibrationState,
        config: inout VoltGuardConfig,
        state: ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        now: Date
    ) -> ControllerDecision {
        if telemetry.uiSoc <= 15 {
            cal.phase = .holdingAt15
            cal.phaseStartedAt = now
            cal.needsManualUnplug = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: inhibitBclm(for: telemetry.uiSoc),
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — reached \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )
        }

        if ch0jCapability == .supported && telemetry.externalConnected {
            cal.needsManualUnplug = false
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 10,
                targetCh0j: true,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) via AC cutoff — currently \(telemetry.uiSoc)%.",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )
        }

        if telemetry.externalConnected {
            cal.needsManualUnplug = true
            config.calibration = cal
            return ControllerDecision(
                targetBclm: 10,
                targetCh0j: false,
                mode: .calibrating,
                statusNote: "\(cal.phase.displayName) — unplug charger until 15% (currently \(telemetry.uiSoc)%).",
                updatedConfig: config,
                updatedState: state,
                preventSleep: true
            )
        }

        cal.needsManualUnplug = false
        config.calibration = cal
        return ControllerDecision(
            targetBclm: 10,
            targetCh0j: false,
            mode: .calibrating,
            statusNote: "\(cal.phase.displayName) on battery — currently \(telemetry.uiSoc)%.",
            updatedConfig: config,
            updatedState: state,
            preventSleep: true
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

    private func normalStatusNote(mode: OperatingMode, upper: Int, bclm: UInt8, uiSoc: Int) -> String {
        switch mode {
        case .onBattery:
            return "Running on battery (\(uiSoc)%); charge limit \(upper)%."
        case .charging:
            return "Charging toward \(upper)% limit (BCLM \(bclm)%, currently \(uiSoc)%)."
        case .holdingOnAC:
            return "Running on wall power at \(upper)% limit (BCLM \(bclm)%)."
        default:
            return mode.displayTitle
        }
    }
}
