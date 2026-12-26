import Foundation

public struct BatteryController: Sendable {
    public init() {}

    internal static func firmwareWindow(upper: Int, lower: Int? = nil) -> (upper: UInt8, lower: UInt8) {
        let u = max(11, min(100, upper))
        let l = max(10, min(u - 1, lower ?? (u - 5)))
        return (UInt8(u), UInt8(l))
    }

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
        backend: ChargeControlBackend = .intelBCLM,
        supportedNativeLimits: [Int] = [],
        isSleeping: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ControllerDecision {
        var updatedConfig = config.clamped()
        var updatedState = state
        let effectiveOffset = backend.usesHardwareOffset ? updatedConfig.hardwareOffset : 0

        // Step 0: Schedules (always advance lastScheduleEvaluationAt when awake so re-enabling later never fires retroactively)
        if !isSleeping {
            if updatedConfig.enabled && updatedConfig.schedules.contains(where: \.enabled) {
                ScheduleEvaluator.applySchedulesIfNeeded(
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
            return makeInvalidSampleDecision(
                telemetry: telemetry,
                config: updatedConfig,
                state: updatedState,
                backend: backend,
                effectiveOffset: effectiveOffset
            )
        }

        // Step 2: Heat Protection hysteresis (requires a fresh positive temperature reading before releasing latch)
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

        // Step 2.5: Sleep Safety (never enable CH0J while sleeping; preserve active heat/pause/low-calibration inhibition)
        if isSleeping {
            return makeSleepDecision(
                telemetry: telemetry,
                config: updatedConfig,
                state: updatedState,
                backend: backend,
                effectiveOffset: effectiveOffset
            )
        }

        // Step 3: Active Heat Protection
        if updatedState.heatPaused {
            let inhibit = inhibitBclm(for: telemetry.uiSoc)
            updatedState.lastAppliedInhibitoryBclm = inhibit
            let w = Self.firmwareWindow(upper: Int(inhibit))
            let tempStr = telemetry.hasTemperatureReading && telemetry.temperatureC > 0
                ? "\(String(format: "%.1f", telemetry.temperatureC))°C"
                : "sensor unavailable"
            let resumeStr = String(format: "%.1f", updatedConfig.heatProtectionResumeTempC)
            let heatNote: String
            if backend == .appleSiliconPowerUI,
               let minLimit = supportedNativeLimits.min(),
               minLimit > telemetry.uiSoc {
                heatNote = "Battery temp \(tempStr) — macOS native limiting cannot pause charging below \(minLimit)% (currently \(telemetry.uiSoc)%); holding \(minLimit)% cap until <= \(resumeStr)°C."
            } else {
                heatNote = "Battery temp \(tempStr) — charging paused until <= \(resumeStr)°C."
            }
            return ControllerDecision(
                targetBclm: inhibit,
                targetCh0j: false,
                targetChargingEnabled: false,
                targetFirmwareActive: true,
                targetFirmwareUpper: w.upper,
                targetFirmwareLower: w.lower,
                mode: .heatProtected,
                statusNote: heatNote,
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
                backend: backend,
                supportedNativeLimits: supportedNativeLimits,
                now: now
            ) {
                return decision
            }
        }

        // Step 5: Forced Discharge
        if let rawTarget = updatedConfig.dischargeTargetUI {
            let safeTarget = max(VoltGuardConfig.Limits.dischargeTargetRange.lowerBound, rawTarget)
            let fw = Self.firmwareWindow(upper: safeTarget)
            if telemetry.uiSoc <= safeTarget {
                updatedConfig.dischargeTargetUI = nil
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
            let note: String
            if telemetry.externalConnected,
               backend == .appleSiliconPowerUI,
               let minLimit = supportedNativeLimits.min(),
               minLimit > telemetry.uiSoc {
                note = "macOS native limiting cannot pause charging below \(minLimit)% (currently \(telemetry.uiSoc)%); holding \(minLimit)% cap."
            } else {
                note = telemetry.externalConnected
                    ? "Charging paused at \(telemetry.uiSoc)% on wall power."
                    : "Charging paused (on battery at \(telemetry.uiSoc)%)."
            }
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

    private func makeInvalidSampleDecision(
        telemetry: BatteryTelemetry,
        config updatedConfig: VoltGuardConfig,
        state updatedState: ControllerRuntimeState,
        backend: ChargeControlBackend,
        effectiveOffset: Int
    ) -> ControllerDecision {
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

    private func makeSleepDecision(
        telemetry: BatteryTelemetry,
        config updatedConfig: VoltGuardConfig,
        state: ControllerRuntimeState,
        backend: ChargeControlBackend,
        effectiveOffset: Int
    ) -> ControllerDecision {
        var updatedState = state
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

    private static func makeSailingNote(external: Bool, lower: Int, upper: Int, uiSoc: Int) -> String {
        if external {
            return "Sailing on wall power (\(lower)%–\(upper)%, currently \(uiSoc)%)."
        }
        return "Running on battery (\(uiSoc)%); sailing resumes charging at \(lower)%."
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
