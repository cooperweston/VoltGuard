import Foundation
import VoltGuardCore

/// Owns hardware backend detection, SMC/PowerUI writes with readback verification,
/// adapter-cutoff (`CH0J`/`CH0I`/`CHIE`) lifecycle safety, and Apple-defaults reset.
/// All methods must be called on `DaemonService.stateQueue`.
public final class HardwareEnforcer {
    public enum CH0JHardwareState: Equatable, Sendable {
        case unknown
        case inactive
        case active
    }

    public let smc: any SMCControlling
    public let powerUI: any PowerUIControlling

    public private(set) var chargeControlBackend: ChargeControlBackend = .intelBCLM
    public private(set) var adapterCutoffKey: AdapterCutoffKey? = nil
    public private(set) var supportedNativeLimits: [Int] = []
    public private(set) var ch0jCapability: CH0JCapability = .unknown
    public private(set) var ch0jHardwareState: CH0JHardwareState = .unknown
    public private(set) var ch0jPendingRecovery = false
    public var ch0jActive: Bool { ch0jHardwareState == .active }

    public private(set) var lastKnownBclm: Int?
    public private(set) var lastKnownCh0j: Int?
    public private(set) var lastKnownChargingInhibited: Bool?
    public private(set) var lastKnownFirmwareLimit: SMCFirmwareLimitState?
    public private(set) var lastKnownPowerUIState: (limit: Int, enabled: Bool)?
    public private(set) var lastAppliedBclm: Int?
    public private(set) var lastHardwareError: String?
    public private(set) var lastHardwareVerifiedAt: Date?
    public private(set) var lastBclmVerifyNs: UInt64 = 0

    public var hasKnownChargeControlState: Bool {
        switch chargeControlBackend {
        case .intelBCLM:
            return lastKnownBclm != nil
        case .appleSiliconFirmware:
            return lastKnownFirmwareLimit != nil
        case .appleSiliconCH0B, .appleSiliconCHTE:
            return lastKnownChargingInhibited != nil
        case .appleSiliconPowerUI:
            return lastKnownPowerUIState != nil
        case .unsupported:
            return true
        }
    }

    public init(smc: any SMCControlling, powerUI: any PowerUIControlling) {
        self.smc = smc
        self.powerUI = powerUI
    }

    public func probeInitialHardware(powerWatcherReady: Bool) {
        let detected = smc.detectChargeControlBackend(powerUI: powerUI)
        chargeControlBackend = detected.backend
        supportedNativeLimits = detected.supportedNativeLimits

        let adapterProbe = smc.probeAdapterCutoff(backend: chargeControlBackend)
        let probed = adapterProbe.capability
        adapterCutoffKey = adapterProbe.key

        // Observe actual adapter-cutoff state BEFORE applying sleep-protection restrictions
        // so leftover cutoffs from an abnormal termination are always discovered and recovered.
        if probed == .notPresent || adapterProbe.key == nil {
            ch0jHardwareState = .inactive
            lastKnownCh0j = nil
        } else if let cutoffKey = adapterProbe.key {
            do {
                let active = try smc.readAdapterCutoff(key: cutoffKey)
                lastKnownCh0j = active ? 1 : 0
                ch0jHardwareState = active ? .active : .inactive
                DaemonLogger.info("Initial SMC \(cutoffKey.rawValue) = \(active ? 1 : 0)")
            } catch SMCError.keyNotFound {
                ch0jHardwareState = .inactive
                lastKnownCh0j = nil
            } catch {
                ch0jHardwareState = .unknown
                lastKnownCh0j = nil
                DaemonLogger.warn("Initial SMC \(cutoffKey.rawValue) read unavailable: \(error.localizedDescription)")
            }
        }

        if !powerWatcherReady && probed == .supported {
            DaemonLogger.warn("PowerWatcher unavailable; disabling automatic AC cutoff for sleep safety.")
            ch0jCapability = .restrictedByOS
        } else {
            ch0jCapability = probed
        }
        DaemonLogger.info(
            "Hardware probe complete: backend=\(chargeControlBackend.rawValue), " +
            "adapterCutoff=\(adapterCutoffKey?.rawValue ?? "none") (\(ch0jCapability.rawValue)), " +
            "sleepProtection=\(powerWatcherReady), observed=\(ch0jHardwareState)"
        )

        switch chargeControlBackend {
        case .intelBCLM:
            if let bclm = try? smc.readBCLM() {
                lastKnownBclm = Int(bclm)
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                DaemonLogger.info("Initial SMC BCLM = \(bclm)")
            } else {
                DaemonLogger.warn("Could not read initial SMC BCLM")
            }
        case .appleSiliconFirmware:
            if let fw = try? smc.readFirmwareChargeLimit() {
                lastKnownFirmwareLimit = fw
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                DaemonLogger.info("Initial Apple Silicon firmware limit: active=\(fw.active), lower=\(fw.lower)%, upper=\(fw.upper)%")
            }
        case .appleSiliconCH0B, .appleSiliconCHTE:
            if let inhibited = try? smc.readChargingInhibited(backend: chargeControlBackend) {
                lastKnownChargingInhibited = inhibited
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                DaemonLogger.info("Initial \(chargeControlBackend.shortBadgeLabel) inhibited = \(inhibited)")
            }
        case .appleSiliconPowerUI:
            if let state = try? powerUI.getLimit() {
                lastKnownPowerUIState = state
                lastAppliedBclm = state.enabled ? state.limit : 100
                lastHardwareVerifiedAt = Date()
                lastBclmVerifyNs = DispatchTime.now().uptimeNanoseconds
                DaemonLogger.info("Initial PowerUI limit: enabled=\(state.enabled), limit=\(state.limit)%, discrete=\(supportedNativeLimits)")
            }
        case .unsupported:
            DaemonLogger.warn("No writable charge-control backend detected; running in read-only diagnostic mode.")
        }
    }

    public func recoverStartupAdapterCutoffIfNeeded(powerWatcherReady: Bool, config: VoltGuardConfig) {
        let shouldRecover = ch0jHardwareState == .active
            && (!powerWatcherReady || ch0jCapability != .supported || (config.dischargeTargetUI == nil && !config.calibration.isActive))
        if shouldRecover {
            DaemonLogger.warn("Detected active adapter cutoff on startup; attempting immediate recovery clear.")
            if !clearAdapterCutoff(reason: "startupRecovery") {
                DaemonLogger.error("CRITICAL: Unable to clear leftover adapter cutoff during startup recovery")
            }
        }
    }

    public func reprobe(powerWatcherReady: Bool, telemetry: BatteryTelemetry) -> String {
        let detected = smc.detectChargeControlBackend(powerUI: powerUI)
        chargeControlBackend = detected.backend
        supportedNativeLimits = detected.supportedNativeLimits

        let adapterProbe = smc.probeAdapterCutoff(backend: chargeControlBackend)
        let probed = adapterProbe.capability
        if probed == .notPresent {
            ch0jCapability = .notPresent
            adapterCutoffKey = nil
            ch0jHardwareState = .inactive
        } else if ch0jCapability == .restrictedByOS || !powerWatcherReady {
            ch0jCapability = .restrictedByOS
            if adapterCutoffKey == nil { adapterCutoffKey = adapterProbe.key }
        } else {
            ch0jCapability = probed
            adapterCutoffKey = adapterProbe.key
        }
        if telemetry.smcCh0jFresh, let ch0jVal = telemetry.smcCh0j {
            ch0jHardwareState = (ch0jVal != 0) ? .active : .inactive
        }
        let bclmDesc = telemetry.smcBclm.map(String.init) ?? "n/a"
        let ch0jDesc = telemetry.smcCh0j.map(String.init) ?? "n/a"
        let cutoffName = adapterCutoffKey?.rawValue ?? "none"
        return "Hardware Probe: backend=\(chargeControlBackend.rawValue), BCLM=\(bclmDesc), cutoff=\(cutoffName):\(ch0jCapability.rawValue) (raw=\(ch0jDesc)), UI SoC=\(telemetry.uiSoc)%, Raw SoC=\(telemetry.rawSoc)%, Temp=\(String(format: "%.1f", telemetry.temperatureC))°C"
    }

    public func recordTelemetryVerification(_ telemetry: BatteryTelemetry, nowNs: UInt64) {
        if telemetry.smcBclmFresh, let b = telemetry.smcBclm {
            lastKnownBclm = b
            lastHardwareVerifiedAt = Date()
            lastBclmVerifyNs = nowNs
        }
        if telemetry.smcCh0jFresh, let c = telemetry.smcCh0j {
            lastKnownCh0j = c
        }
    }

    public func clearLastHardwareError() {
        lastHardwareError = nil
    }

    public func setLastHardwareError(_ error: String?) {
        lastHardwareError = error
    }

    /// Applies the controller decision to hardware, verifies writes via readback, and handles
    /// runtime fallback (PowerUI for denied Apple Silicon SMC keys, manual discharge for denied AC cutoff).
    public func enforce(
        decision: inout ControllerDecision,
        telemetry: inout BatteryTelemetry,
        config: inout VoltGuardConfig,
        runtimeState: inout ControllerRuntimeState,
        controller: BatteryController,
        forceReapply: Bool,
        reason: String,
        isSleeping: Bool,
        powerWatcherReady: Bool,
        evalNow: Date,
        nowNs: UInt64,
        onConfigChanged: () -> Void
    ) -> String? {
        var hardwareError: String? = nil
        let verifyHardware = forceReapply
            || !hasKnownChargeControlState
            || (lastBclmVerifyNs == 0)
            || ((nowNs &- lastBclmVerifyNs) >= TelemetryService.bclmVerifyIntervalNs)

        func appendError(_ msg: String) {
            hardwareError = hardwareError.map { "\($0); \(msg)" } ?? msg
        }

        func applyBclmIfNeeded(_ target: UInt8, force: Bool) {
            let didLiveRead: Bool
            let currentBclm: UInt8?
            if telemetry.smcBclmFresh, let b = telemetry.smcBclm {
                currentBclm = UInt8(clamping: b)
                didLiveRead = false
            } else if let known = lastKnownBclm {
                currentBclm = UInt8(clamping: known)
                didLiveRead = false
            } else {
                currentBclm = try? smc.readBCLM()
                didLiveRead = (currentBclm != nil)
            }
            if !force && currentBclm == target {
                if didLiveRead, let b = currentBclm {
                    lastKnownBclm = Int(b)
                    telemetry.smcBclm = Int(b)
                    telemetry.smcBclmFresh = true
                    lastHardwareVerifiedAt = evalNow
                    lastBclmVerifyNs = nowNs
                }
                return
            }
            do {
                try smc.writeBCLM(target)
                lastAppliedBclm = Int(target)
                let readback = try smc.readBCLM()
                telemetry.smcBclm = Int(readback)
                telemetry.smcBclmFresh = true
                lastKnownBclm = Int(readback)
                if readback == target {
                    lastHardwareVerifiedAt = evalNow
                    lastBclmVerifyNs = nowNs
                    DaemonLogger.info(
                        "Applied & verified SMC BCLM: \(currentBclm.map(String.init) ?? "?") -> \(target) " +
                        "[reason=\(reason), mode=\(decision.mode.rawValue), uiSoC=\(telemetry.uiSoc)%, rawSoC=\(telemetry.rawSoc)%]"
                    )
                } else {
                    let msg = "SMC BCLM verification mismatch: wrote \(target), read back \(readback)"
                    appendError(msg)
                    DaemonLogger.error("\(msg) [\(reason)]")
                }
            } catch {
                let msg = "Failed writing/verifying SMC BCLM=\(target): \(error.localizedDescription)"
                appendError(msg)
                DaemonLogger.error("\(msg) [\(reason)]")
            }
        }

        func reevaluateController() {
            decision = controller.evaluate(
                telemetry: telemetry,
                config: config,
                state: runtimeState,
                ch0jCapability: ch0jCapability,
                backend: chargeControlBackend,
                supportedNativeLimits: supportedNativeLimits,
                isSleeping: isSleeping,
                now: evalNow,
                calendar: .current
            )
            if decision.updatedConfig != config {
                config = decision.updatedConfig.clamped()
                onConfigChanged()
            }
            runtimeState = decision.updatedState
        }

        func tryFallbackToPowerUI(from failedBackend: ChargeControlBackend, error: Error) -> Bool {
            let pui = powerUI.probe()
            guard pui.supported, !pui.availableLimits.isEmpty else {
                return false
            }
            DaemonLogger.warn("\(failedBackend.displayName) denied by OS (\(error.localizedDescription)); falling back to PowerUI native charge limiting.")
            chargeControlBackend = .appleSiliconPowerUI
            supportedNativeLimits = pui.availableLimits
            reevaluateController()
            return true
        }

        func applyChargeControl(force: Bool, allowPowerUIFallback: Bool) {
            switch chargeControlBackend {
            case .intelBCLM:
                applyBclmIfNeeded(decision.targetBclm, force: force)

            case .appleSiliconCH0B, .appleSiliconCHTE:
                let desiredInhibited = !decision.targetChargingEnabled
                let didLiveRead = verifyHardware || lastKnownChargingInhibited == nil
                let currentInhibited: Bool? = didLiveRead
                    ? (try? smc.readChargingInhibited(backend: chargeControlBackend))
                    : lastKnownChargingInhibited
                if !force && currentInhibited == desiredInhibited {
                    lastKnownChargingInhibited = desiredInhibited
                    telemetry.smcChargingInhibited = desiredInhibited
                    if didLiveRead {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                    }
                    return
                }
                do {
                    try smc.writeChargingInhibited(desiredInhibited, backend: chargeControlBackend)
                    let readback = try smc.readChargingInhibited(backend: chargeControlBackend)
                    lastKnownChargingInhibited = readback
                    lastAppliedBclm = Int(decision.targetBclm)
                    telemetry.smcChargingInhibited = readback
                    if readback == desiredInhibited {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                        DaemonLogger.info(
                            "Applied & verified \(chargeControlBackend.shortBadgeLabel) inhibited=\(readback) " +
                            "[reason=\(reason), mode=\(decision.mode.rawValue), uiSoC=\(telemetry.uiSoc)%]"
                        )
                    } else {
                        let msg = "\(chargeControlBackend.shortBadgeLabel) readback mismatch: wrote inhibited=\(desiredInhibited), read \(readback)"
                        appendError(msg)
                        DaemonLogger.error("\(msg) [\(reason)]")
                    }
                } catch SMCError.notPrivileged where allowPowerUIFallback && tryFallbackToPowerUI(from: chargeControlBackend, error: SMCError.notPrivileged) {
                    applyChargeControl(force: true, allowPowerUIFallback: false)
                } catch {
                    let msg = "Failed writing/verifying \(chargeControlBackend.shortBadgeLabel): \(error.localizedDescription)"
                    appendError(msg)
                    DaemonLogger.error("\(msg) [\(reason)]")
                }

            case .appleSiliconFirmware:
                let desired = SMCFirmwareLimitState(
                    active: decision.targetFirmwareActive,
                    lower: decision.targetFirmwareLower,
                    upper: decision.targetFirmwareUpper
                )
                let didLiveRead = verifyHardware || lastKnownFirmwareLimit == nil
                let current: SMCFirmwareLimitState? = didLiveRead
                    ? (try? smc.readFirmwareChargeLimit())
                    : lastKnownFirmwareLimit
                let matches: Bool = {
                    guard let current else { return false }
                    if !desired.active { return !current.active }
                    return current == desired
                }()
                if !force && matches, let current {
                    lastKnownFirmwareLimit = current
                    telemetry.smcFirmwareUpper = Int(current.upper)
                    telemetry.smcFirmwareLower = Int(current.lower)
                    if didLiveRead {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                    }
                    return
                }
                do {
                    try smc.writeFirmwareChargeLimit(
                        active: desired.active,
                        lower: desired.lower,
                        upper: desired.upper
                    )
                    let readback = try smc.readFirmwareChargeLimit()
                    lastKnownFirmwareLimit = readback
                    lastAppliedBclm = Int(decision.targetBclm)
                    telemetry.smcFirmwareUpper = Int(readback.upper)
                    telemetry.smcFirmwareLower = Int(readback.lower)
                    let verified = (!desired.active && !readback.active) || (desired.active && readback == desired)
                    if verified {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                        DaemonLogger.info(
                            "Applied & verified firmware limit active=\(readback.active) \(readback.lower)%-\(readback.upper)% [reason=\(reason)]"
                        )
                    } else {
                        let msg = "Firmware limit readback mismatch: desired active=\(desired.active) \(desired.lower)-\(desired.upper), got active=\(readback.active) \(readback.lower)-\(readback.upper)"
                        appendError(msg)
                        DaemonLogger.error("\(msg) [\(reason)]")
                    }
                } catch SMCError.notPrivileged where allowPowerUIFallback && tryFallbackToPowerUI(from: chargeControlBackend, error: SMCError.notPrivileged) {
                    applyChargeControl(force: true, allowPowerUIFallback: false)
                } catch {
                    let msg = "Failed writing/verifying firmware limit: \(error.localizedDescription)"
                    appendError(msg)
                    DaemonLogger.error("\(msg) [\(reason)]")
                }

            case .appleSiliconPowerUI:
                let wantActive = decision.targetFirmwareActive && decision.targetFirmwareUpper < 100
                let requestedUpper = Int(decision.targetFirmwareUpper)
                let isInhibitory = !decision.targetChargingEnabled && (
                    decision.mode == .heatProtected
                    || decision.mode == .pausedOnAC
                    || decision.mode == .discharging
                    || decision.mode == .dischargingManualNeeded
                    || (decision.mode == .calibrating
                        && (config.calibration.phase == .dischargingTo15 || config.calibration.phase == .holdingAt15))
                )
                let targetLimit = wantActive
                    ? (isInhibitory
                        ? PowerUIClient.inhibitoryLimit(requestedUpper, available: supportedNativeLimits)
                        : PowerUIClient.snapLimit(requestedUpper, to: supportedNativeLimits))
                    : 100

                let acCutoffWillInhibit = !isSleeping
                    && powerWatcherReady
                    && ch0jCapability == .supported
                    && (adapterCutoffKey != nil)
                    && decision.targetCh0j
                let dischargingOnBattery = !telemetry.externalConnected && (
                    decision.mode == .discharging
                    || (decision.mode == .calibrating && config.calibration.phase == .dischargingTo15)
                )
                let powerUIInhibitionError: String? = {
                    guard isInhibitory && wantActive && !acCutoffWillInhibit && !dischargingOnBattery else {
                        return nil
                    }
                    let minLimit = supportedNativeLimits.min()
                    let isCalHold15 = (decision.mode == .calibrating && config.calibration.phase == .holdingAt15)
                    let cannotEnforce: Bool = {
                        if let minLimit,
                           requestedUpper < minLimit,
                           (!telemetry.hasSocReading || targetLimit > telemetry.uiSoc || isCalHold15) {
                            return true
                        }
                        if telemetry.hasSocReading && targetLimit > telemetry.uiSoc {
                            return true
                        }
                        return false
                    }()
                    guard cannotEnforce else { return nil }
                    let opName: String = {
                        switch decision.mode {
                        case .heatProtected: return "Heat Protection"
                        case .pausedOnAC: return "Pause Charging"
                        case .discharging, .dischargingManualNeeded: return "Discharge"
                        case .calibrating:
                            return isCalHold15 ? "Calibration 15% hold" : "Calibration discharge"
                        default: return decision.mode.displayTitle
                        }
                    }()
                    let floorLabel = "\(minLimit ?? targetLimit)%"
                    if isCalHold15 {
                        return "\(opName) cannot be enforced on wall power: PowerUI minimum native limit is \(floorLabel) (cannot hold at 15%). Applied best-effort \(targetLimit)% cap."
                    }
                    let socLabel = telemetry.hasSocReading ? "\(telemetry.uiSoc)%" : "unknown SoC"
                    return "\(opName) cannot inhibit charging at \(socLabel): PowerUI minimum native limit is \(floorLabel). Applied best-effort \(targetLimit)% cap."
                }()

                let didLiveRead = verifyHardware || lastKnownPowerUIState == nil
                let current: (limit: Int, enabled: Bool)? = didLiveRead
                    ? (try? powerUI.getLimit())
                    : lastKnownPowerUIState
                let matches: Bool = {
                    guard let current else { return false }
                    if !wantActive { return !current.enabled }
                    return current.enabled && current.limit == targetLimit
                }()
                if !force && matches, let current {
                    lastKnownPowerUIState = current
                    lastAppliedBclm = wantActive ? targetLimit : 100
                    if didLiveRead {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                    }
                    if let powerUIInhibitionError {
                        appendError(powerUIInhibitionError)
                    }
                    return
                }
                do {
                    if wantActive {
                        try powerUI.setLimit(targetLimit)
                    } else {
                        try powerUI.disable()
                    }
                    let readback = try powerUI.getLimit()
                    lastKnownPowerUIState = readback
                    lastAppliedBclm = wantActive ? targetLimit : 100
                    let verified = (!wantActive && !readback.enabled) || (wantActive && readback.enabled && readback.limit == targetLimit)
                    if verified {
                        lastHardwareVerifiedAt = evalNow
                        lastBclmVerifyNs = nowNs
                        DaemonLogger.info("Applied & verified PowerUI limit: enabled=\(readback.enabled), limit=\(readback.limit)% [reason=\(reason)]")
                    } else {
                        let msg = "PowerUI limit readback mismatch: desired \(wantActive ? "\(targetLimit)%" : "disabled"), got enabled=\(readback.enabled) limit=\(readback.limit)%"
                        appendError(msg)
                        DaemonLogger.warn("\(msg) [\(reason)]")
                    }
                } catch {
                    let msg = "Failed applying PowerUI native limit: \(error.localizedDescription)"
                    appendError(msg)
                    DaemonLogger.error("\(msg) [\(reason)]")
                }
                if let powerUIInhibitionError {
                    appendError(powerUIInhibitionError)
                }

            case .unsupported:
                appendError("No writable SMC or PowerUI charge-control backend found on this Mac.")
            }
        }

        applyChargeControl(force: forceReapply, allowPowerUIFallback: true)

        func fallbackFromCH0J(to downgradedCapability: CH0JCapability, observedState: CH0JHardwareState) {
            ch0jCapability = downgradedCapability
            ch0jHardwareState = observedState
            reevaluateController()
            applyChargeControl(force: false, allowPowerUIFallback: true)
        }

        let cutoffKey = adapterCutoffKey ?? (chargeControlBackend == .intelBCLM ? .ch0j : nil)
        let cutoffName = cutoffKey?.rawValue ?? "CH0J"
        let currentCh0jBool: Bool = {
            if telemetry.smcCh0jFresh, let raw = telemetry.smcCh0j { return raw != 0 }
            if ch0jHardwareState == .active { return true }
            if ch0jHardwareState == .inactive { return false }
            if ch0jCapability == .supported, let known = lastKnownCh0j { return known != 0 }
            return false
        }()

        let desiredCh0j = (!isSleeping && powerWatcherReady && ch0jCapability == .supported && cutoffKey != nil) ? decision.targetCh0j : false
        if desiredCh0j, let activeCutoffKey = cutoffKey {
            if forceReapply || !currentCh0jBool || ch0jHardwareState != .active {
                let wasPreviouslyActive = (ch0jHardwareState == .active || currentCh0jBool)
                var writeSucceeded = false

                func recoverIfActiveOrAmbiguous(label: String, forceAmbiguous: Bool = false) {
                    guard writeSucceeded || wasPreviouslyActive || forceAmbiguous else { return }
                    ch0jHardwareState = .active
                    ch0jPendingRecovery = true
                    let cleared = clearAdapterCutoff(reason: "\(reason)-\(label)")
                    if cleared {
                        ch0jPendingRecovery = false
                        if ch0jHardwareState == .inactive && ch0jCapability != .notPresent {
                            telemetry.smcCh0j = 0
                            telemetry.smcCh0jFresh = true
                        }
                    } else {
                        appendError("Failed verifying SMC \(cutoffName)=0 after \(label)")
                    }
                }

                do {
                    try smc.writeAdapterCutoff(true, key: activeCutoffKey)
                    writeSucceeded = true
                    let readback = try smc.readAdapterCutoff(key: activeCutoffKey)
                    if readback {
                        ch0jHardwareState = .active
                        ch0jPendingRecovery = false
                        lastKnownCh0j = 1
                        telemetry.smcCh0j = 1
                        telemetry.smcCh0jFresh = true
                        DaemonLogger.info("Applied & verified SMC \(cutoffName)=1 [reason=\(reason), mode=\(decision.mode.rawValue)]")
                    } else {
                        let msg = "SMC \(cutoffName) activation readback mismatch: wrote 1, read back 0; falling back to manual discharge"
                        DaemonLogger.warn("\(msg) [\(reason)]")
                        ch0jPendingRecovery = false
                        lastKnownCh0j = 0
                        telemetry.smcCh0j = 0
                        telemetry.smcCh0jFresh = true
                        fallbackFromCH0J(to: .restrictedByOS, observedState: .inactive)
                    }
                } catch let smcErr as SMCError {
                    if case .keyNotFound = smcErr, !writeSucceeded, !wasPreviouslyActive {
                        DaemonLogger.warn("SMC \(cutoffName) key not present; downgrading capability to notPresent")
                        fallbackFromCH0J(to: .notPresent, observedState: .inactive)
                    } else if case .notPrivileged = smcErr, !writeSucceeded, !wasPreviouslyActive {
                        DaemonLogger.warn("SMC \(cutoffName) write denied by macOS; downgrading capability to restrictedByOS")
                        fallbackFromCH0J(to: .restrictedByOS, observedState: ch0jHardwareState == .inactive ? .inactive : .unknown)
                    } else {
                        let label = writeSucceeded ? "ambiguousActivation" : (wasPreviouslyActive ? "activeWriteFailure" : "ambiguousWriteError")
                        let msg = "SMC \(cutoffName) activation failed with uncertain state (\(smcErr.localizedDescription)); attempting immediate safety clear"
                        appendError(msg)
                        DaemonLogger.error("\(msg) [\(reason)]")
                        recoverIfActiveOrAmbiguous(label: label, forceAmbiguous: true)
                        let targetCap: CH0JCapability = (ch0jCapability == .notPresent) ? .notPresent : .restrictedByOS
                        fallbackFromCH0J(to: targetCap, observedState: ch0jHardwareState)
                    }
                } catch {
                    let msg = "Failed enabling/verifying SMC \(cutoffName): \(error.localizedDescription)"
                    appendError(msg)
                    DaemonLogger.error("\(msg) [\(reason)]")
                    recoverIfActiveOrAmbiguous(
                        label: writeSucceeded ? "ambiguousActivation" : "ambiguousWriteError",
                        forceAmbiguous: true
                    )
                    let targetCap: CH0JCapability = (ch0jCapability == .notPresent) ? .notPresent : .restrictedByOS
                    fallbackFromCH0J(to: targetCap, observedState: ch0jHardwareState)
                }
            }
        } else if currentCh0jBool || ch0jHardwareState == .active || ch0jPendingRecovery {
            let cleared = clearAdapterCutoff(reason: reason)
            if cleared {
                ch0jPendingRecovery = false
                if ch0jHardwareState == .inactive && ch0jCapability != .notPresent {
                    telemetry.smcCh0j = 0
                    telemetry.smcCh0jFresh = true
                }
            } else {
                appendError("Failed verifying SMC \(cutoffName)=0")
            }
        }

        lastHardwareError = hardwareError
        return hardwareError
    }

    /// Clears the active adapter cutoff key (`CH0J`/`CH0I`/`CHIE`) with bounded retries and readback verification.
    @discardableResult
    public func clearAdapterCutoff(reason: String) -> Bool {
        guard let activeKey = adapterCutoffKey ?? (chargeControlBackend == .intelBCLM ? .ch0j : nil) else {
            ch0jHardwareState = .inactive
            ch0jPendingRecovery = false
            return true
        }
        let keyName = activeKey.rawValue
        if ch0jCapability == .notPresent || (ch0jCapability == .restrictedByOS && ch0jHardwareState == .inactive && !ch0jPendingRecovery) {
            ch0jHardwareState = .inactive
            ch0jPendingRecovery = false
            return true
        }

        var needsWrite = (ch0jHardwareState == .active || ch0jPendingRecovery)
        if !needsWrite {
            do {
                let active = try smc.readAdapterCutoff(key: activeKey)
                if !active {
                    ch0jHardwareState = .inactive
                    ch0jPendingRecovery = false
                    lastKnownCh0j = 0
                    return true
                }
                ch0jHardwareState = .active
                lastKnownCh0j = 1
                needsWrite = true
            } catch SMCError.keyNotFound {
                ch0jCapability = .notPresent
                ch0jHardwareState = .inactive
                ch0jPendingRecovery = false
                lastKnownCh0j = nil
                return true
            } catch SMCError.notPrivileged {
                if ch0jHardwareState == .unknown && ch0jCapability == .restrictedByOS {
                    DaemonLogger.warn("SMC \(keyName) read restricted by macOS while state unknown [\(reason)]; attempting clear probe")
                } else {
                    DaemonLogger.warn("SMC \(keyName) read restricted by macOS [\(reason)]; downgrading to restrictedByOS")
                    ch0jCapability = .restrictedByOS
                }
                needsWrite = true
            } catch {
                DaemonLogger.warn("SMC \(keyName) pre-clear read failed [\(reason)]: \(error.localizedDescription); attempting clear")
                needsWrite = true
            }
        }

        guard needsWrite else { return true }

        let wasObservedActive = (ch0jHardwareState == .active || ch0jPendingRecovery)
        for attempt in 1...2 {
            do {
                try smc.writeAdapterCutoff(false, key: activeKey)
                let stillActive = try smc.readAdapterCutoff(key: activeKey)
                if !stillActive {
                    DaemonLogger.info("Cleared & verified SMC \(keyName)=0 [reason=\(reason)]")
                    ch0jHardwareState = .inactive
                    ch0jPendingRecovery = false
                    lastKnownCh0j = 0
                    return true
                }
                ch0jHardwareState = .active
                lastKnownCh0j = 1
                DaemonLogger.warn("SMC \(keyName) readback still active after clear attempt \(attempt) [\(reason)]")
            } catch SMCError.keyNotFound {
                ch0jCapability = .notPresent
                ch0jHardwareState = .inactive
                ch0jPendingRecovery = false
                lastKnownCh0j = nil
                return true
            } catch SMCError.notPrivileged where !wasObservedActive {
                DaemonLogger.warn("SMC \(keyName) clear restricted by macOS while not observed active [\(reason)]; leaving state unknown")
                ch0jCapability = .restrictedByOS
                ch0jHardwareState = .unknown
                return true
            } catch {
                DaemonLogger.error("Failed clearing/verifying SMC \(keyName)=0 attempt \(attempt) [\(reason)]: \(error.localizedDescription)")
            }
        }
        if !wasObservedActive {
            ch0jHardwareState = .unknown
        }
        return false
    }

    public func resetToAppleDefaults() -> SMCClient.HardwareResetResult {
        let resetResult = smc.resetHardwareToAppleDefaults(
            backend: chargeControlBackend,
            adapterKey: adapterCutoffKey,
            ch0jCapability: ch0jCapability,
            powerUI: powerUI
        )
        if resetResult.bclmApplied {
            if chargeControlBackend.isIntelBCLM {
                lastKnownBclm = 100
                lastAppliedBclm = 100
            } else if chargeControlBackend == .appleSiliconFirmware {
                lastKnownFirmwareLimit = SMCFirmwareLimitState(active: false, lower: 95, upper: 100)
                lastAppliedBclm = 100
            } else if chargeControlBackend.usesSoftwareChargingSwitch {
                lastKnownChargingInhibited = false
                lastAppliedBclm = 100
            } else if chargeControlBackend == .appleSiliconPowerUI {
                lastKnownPowerUIState = (limit: 100, enabled: false)
                lastAppliedBclm = 100
            }
            lastHardwareVerifiedAt = Date()
        }
        switch resetResult.ch0jStatus {
        case .verifiedZero:
            lastKnownCh0j = 0
            ch0jHardwareState = .inactive
        case .notPresent:
            ch0jCapability = .notPresent
            lastKnownCh0j = nil
            ch0jHardwareState = .inactive
        case .restrictedUnverified:
            lastKnownCh0j = nil
            ch0jHardwareState = .unknown
        case .failed:
            break
        }
        if !resetResult.succeeded {
            let errMsg = [resetResult.bclmError, resetResult.ch0jError].compactMap { $0 }.joined(separator: "; ")
            lastHardwareError = errMsg.isEmpty ? "Hardware reset could not be verified" : errMsg
        } else {
            lastHardwareError = nil
        }
        return resetResult
    }
}
