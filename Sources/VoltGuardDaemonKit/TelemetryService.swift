import Foundation
import VoltGuardCore

/// Owns cached battery telemetry, refresh TTLs, and strategy-aware reads across IOKit and AppleSMC.
/// All methods must be called on `DaemonService.stateQueue`.
public final class TelemetryService {
    public static let fullStatusTTLNs: UInt64 = 1_500_000_000
    public static let fastStatusTTLNs: UInt64 = 2_000_000_000
    public static let mutationReuseTTLNs: UInt64 = 400_000_000
    public static let bclmVerifyIntervalNs: UInt64 = 60_000_000_000

    private let reader: any BatteryReading

    public private(set) var lastTelemetry = BatteryTelemetry()
    public private(set) var lastFastRefreshNs: UInt64 = 0
    public private(set) var lastFullSMCRefreshNs: UInt64 = 0
    public private(set) var lastPowerRefreshNs: UInt64 = 0
    public private(set) var lastThermistors: [String: Double] = [:]

    public init(reader: any BatteryReading = BatteryReader()) {
        self.reader = reader
    }

    public func invalidateFreshness() {
        lastFullSMCRefreshNs = 0
    }

    public func setCurrentTelemetry(_ telemetry: BatteryTelemetry) {
        lastTelemetry = telemetry
    }

    public func canReuseForMutation(nowNs: UInt64) -> Bool {
        lastFastRefreshNs != 0 && (nowNs &- lastFastRefreshNs) < Self.mutationReuseTTLNs
    }

    public func refreshForMenuBarIfNeeded(
        nowNs: UInt64,
        hasDecision: Bool,
        smc: any SMCControlling,
        enforcer: HardwareEnforcer
    ) -> Bool {
        guard !hasDecision || (nowNs &- lastFastRefreshNs) >= Self.fastStatusTTLNs else {
            return false
        }
        var t = reader.readTelemetry(
            smc: smc,
            ch0jCapability: enforcer.ch0jCapability,
            strategy: .fast(
                knownBclm: enforcer.lastKnownBclm,
                knownCh0j: enforcer.lastKnownCh0j,
                cachedThermistors: lastThermistors
            ),
            adapterCutoffKey: enforcer.adapterCutoffKey
        )
        let powerStillFresh = lastPowerRefreshNs != 0 && (nowNs &- lastPowerRefreshNs) < Self.fastStatusTTLNs
        if powerStillFresh {
            t.batteryPowerWatts = lastTelemetry.batteryPowerWatts
            t.systemPowerWatts = lastTelemetry.systemPowerWatts
            t.adapterPowerWatts = lastTelemetry.adapterPowerWatts
        }
        lastTelemetry = t
        lastFastRefreshNs = nowNs
        return true
    }

    public func refreshForMenuBarPowerIfNeeded(
        nowNs: UInt64,
        hasDecision: Bool,
        smc: any SMCControlling,
        enforcer: HardwareEnforcer
    ) -> Bool {
        let isPowerFresh = lastPowerRefreshNs != 0 && (nowNs &- lastPowerRefreshNs) < Self.fastStatusTTLNs
        guard !hasDecision || !isPowerFresh else {
            return false
        }
        let t = reader.readTelemetry(
            smc: smc,
            ch0jCapability: enforcer.ch0jCapability,
            strategy: .powerOnly(
                knownBclm: enforcer.lastKnownBclm,
                knownCh0j: enforcer.lastKnownCh0j,
                cachedThermistors: lastThermistors
            ),
            adapterCutoffKey: enforcer.adapterCutoffKey
        )
        lastTelemetry = t
        lastFastRefreshNs = nowNs
        lastPowerRefreshNs = nowNs
        return true
    }

    public func refreshFullIfNeeded(
        nowNs: UInt64,
        hasDecision: Bool,
        smc: any SMCControlling,
        enforcer: HardwareEnforcer
    ) -> Bool {
        let isFullFresh = lastFullSMCRefreshNs != 0 && (nowNs &- lastFullSMCRefreshNs) < Self.fullStatusTTLNs
        guard !isFullFresh || !hasDecision else {
            return false
        }
        let fresh = reader.readTelemetry(
            smc: smc,
            ch0jCapability: enforcer.ch0jCapability,
            strategy: .full,
            adapterCutoffKey: enforcer.adapterCutoffKey
        )
        recordFullTelemetry(fresh, nowNs: nowNs, enforcer: enforcer)
        return true
    }

    public func readFull(
        nowNs: UInt64,
        smc: any SMCControlling,
        enforcer: HardwareEnforcer
    ) -> BatteryTelemetry {
        let fresh = reader.readTelemetry(
            smc: smc,
            ch0jCapability: enforcer.ch0jCapability,
            strategy: .full,
            adapterCutoffKey: enforcer.adapterCutoffKey
        )
        recordFullTelemetry(fresh, nowNs: nowNs, enforcer: enforcer)
        return fresh
    }

    public func readForControlLoop(
        nowNs: UInt64,
        forceReapply: Bool,
        forceFullSMC: Bool,
        reuseCurrentTelemetry: Bool,
        config: VoltGuardConfig,
        heatPaused: Bool,
        smc: any SMCControlling,
        enforcer: HardwareEnforcer
    ) -> BatteryTelemetry {
        if reuseCurrentTelemetry && lastFastRefreshNs != 0 {
            return lastTelemetry
        }
        if forceFullSMC {
            return readFull(nowNs: nowNs, smc: smc, enforcer: enforcer)
        }

        let verifyHardware = forceReapply
            || !enforcer.hasKnownChargeControlState
            || (enforcer.lastBclmVerifyNs == 0)
            || ((nowNs &- enforcer.lastBclmVerifyNs) >= Self.bclmVerifyIntervalNs)
        let heatCheckThreshold: Double? = config.heatProtectionEnabled
            ? (heatPaused ? config.heatProtectionResumeTempC : config.heatProtectionMaxTempC)
            : nil

        var telemetry = reader.readTelemetry(
            smc: smc,
            ch0jCapability: enforcer.ch0jCapability,
            strategy: .controlLoop(
                knownBclm: enforcer.lastKnownBclm,
                knownCh0j: enforcer.lastKnownCh0j,
                cachedThermistors: lastThermistors,
                heatCheckThresholdC: heatCheckThreshold,
                heatPaused: heatPaused,
                verifyBclm: verifyHardware,
                readBclm: enforcer.chargeControlBackend.isIntelBCLM
            ),
            adapterCutoffKey: enforcer.adapterCutoffKey
        )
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
        enforcer.recordTelemetryVerification(telemetry, nowNs: nowNs)
        return telemetry
    }

    public func recordFullTelemetry(_ telemetry: BatteryTelemetry, nowNs: UInt64, enforcer: HardwareEnforcer) {
        lastTelemetry = telemetry
        lastFastRefreshNs = nowNs
        lastFullSMCRefreshNs = nowNs
        lastPowerRefreshNs = nowNs
        enforcer.recordTelemetryVerification(telemetry, nowNs: nowNs)
        if !telemetry.thermistorTempsC.isEmpty { lastThermistors = telemetry.thermistorTempsC }
    }
}
