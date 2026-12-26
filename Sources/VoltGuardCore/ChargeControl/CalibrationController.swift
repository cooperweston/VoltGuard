import Foundation

extension BatteryController {
    internal func evaluateCalibration(
        telemetry: BatteryTelemetry,
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        ch0jCapability: CH0JCapability,
        backend: ChargeControlBackend = .intelBCLM,
        supportedNativeLimits: [Int] = [],
        now: Date
    ) -> ControllerDecision? {
        var cal = config.calibration
        if cal.phaseStartedAt == nil {
            cal.phaseStartedAt = now
        }

        // Emergency low-battery safety abort when unplugged during calibration.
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
                    backend: backend,
                    supportedNativeLimits: supportedNativeLimits,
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
                backend: backend,
                supportedNativeLimits: supportedNativeLimits,
                now: now
            )

        case .holdingAt15:
            cal.needsManualUnplug = false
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
            let holdNote: String
            if backend == .appleSiliconPowerUI,
               let minLimit = supportedNativeLimits.min(),
               minLimit > 15 {
                holdNote = "\(cal.phase.displayName) — macOS native limiting cannot hold at 15% on wall power (minimum limit \(minLimit)%)."
            } else {
                holdNote = "\(cal.phase.displayName) — \(remaining) remaining."
            }
            return ControllerDecision(
                targetBclm: inhibit,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: fw.upper,
                targetFirmwareLower: fw.lower,
                mode: .calibrating,
                statusNote: holdNote,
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
        backend: ChargeControlBackend = .intelBCLM,
        supportedNativeLimits: [Int] = [],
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
            let note: String
            if telemetry.externalConnected,
               backend == .appleSiliconPowerUI,
               let minLimit = supportedNativeLimits.min(),
               minLimit > 15 {
                note = "\(cal.phase.displayName) — macOS native limiting cannot hold at 15% on wall power (minimum limit \(minLimit)%)."
            } else {
                note = telemetry.externalConnected
                    ? "\(cal.phase.displayName) — reached \(telemetry.uiSoc)%."
                    : "\(cal.phase.displayName) — reached \(telemetry.uiSoc)%; reconnect power adapter."
            }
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
}
