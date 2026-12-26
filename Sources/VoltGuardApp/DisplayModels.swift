import Foundation
import ServiceManagement
import SwiftUI
import VoltGuardCore

@MainActor
final class MenuBarDisplayModel: ObservableObject {
    @Published var connectionState: ConnectionState = .connecting
    @Published var uiSoc: Int = 0
    @Published var mode: OperatingMode = .holdingOnAC
    @Published var limitUI: Int = 80
    @Published var limitEnabled: Bool = true
    @Published var percentageText: String = "--"
    @Published var wattsText: String? = nil
    @Published var tooltipText: String = "VoltGuard — Connecting…"
    @Published var accessibilityText: String = "VoltGuard battery monitor connecting"

    var onChange: (() -> Void)?

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?,
        includeWatts: Bool,
        powerMetric: MenuBarPowerMetric
    ) {
        let nextSoc: Int
        let nextMode: OperatingMode
        let nextLimit: Int
        let nextEnabled: Bool
        let nextPct: String
        let nextWatts: String?
        let nextTooltip: String
        let nextA11y: String

        if connectionState.isConnected, let status {
            let t = status.telemetry
            let displayedLimit: Int = {
                guard status.chargeControlBackend == .appleSiliconPowerUI else {
                    return status.config.chargeLimitUI
                }
                if !status.config.enabled || status.mode == .topUp || status.config.chargeLimitUI >= 100 {
                    return 100
                }
                return status.lastAppliedBclm
                    ?? PowerUIClient.snapLimit(status.config.chargeLimitUI, to: status.supportedNativeLimits)
            }()
            nextSoc = t.uiSoc
            nextMode = status.mode
            nextLimit = displayedLimit
            nextEnabled = status.config.enabled
            nextPct = t.hasSocReading ? VoltGuardFormatters.percent(t.uiSoc) : "--"

            if includeWatts {
                switch powerMetric {
                case .auto:
                    if abs(t.batteryPowerWatts) >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true)
                    } else if t.externalConnected, t.adapterPowerWatts >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.adapterPowerWatts)
                    } else if t.systemPowerWatts >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.systemPowerWatts)
                    } else {
                        nextWatts = VoltGuardFormatters.watts(0)
                    }
                case .battery:
                    nextWatts = VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true)
                case .adapter:
                    nextWatts = t.externalConnected ? VoltGuardFormatters.watts(t.adapterPowerWatts) : VoltGuardFormatters.watts(0)
                case .system:
                    nextWatts = VoltGuardFormatters.watts(t.systemPowerWatts)
                }
            } else {
                nextWatts = nil
            }

            let limitDesc = status.config.enabled ? "\(displayedLimit)% limit" : "limiter off"
            nextTooltip = "VoltGuard: \(nextPct), \(status.mode.shortStatusTitle.lowercased()) (\(limitDesc))"
            nextA11y = "VoltGuard, battery \(nextPct), \(status.mode.shortStatusTitle), \(limitDesc)"
        } else if case .connecting = connectionState {
            nextSoc = localFallback?.uiSoc ?? 50
            nextMode = .holdingOnAC
            nextLimit = 80
            nextEnabled = true
            nextPct = (localFallback?.hasSocReading == true) ? VoltGuardFormatters.percent(localFallback!.uiSoc) : "--"
            nextWatts = nil
            nextTooltip = "VoltGuard — Connecting to helper…"
            nextA11y = "VoltGuard connecting to battery helper"
        } else {
            nextSoc = localFallback?.uiSoc ?? 0
            nextMode = .disabled
            nextLimit = 100
            nextEnabled = false
            nextPct = (localFallback?.hasSocReading == true) ? VoltGuardFormatters.percent(localFallback!.uiSoc) : "--"
            nextWatts = nil
            nextTooltip = "VoltGuard — Helper unavailable"
            nextA11y = "VoltGuard helper unavailable"
        }

        var changed = false
        if self.connectionState != connectionState { self.connectionState = connectionState; changed = true }
        if self.uiSoc != nextSoc { self.uiSoc = nextSoc; changed = true }
        if self.mode != nextMode { self.mode = nextMode; changed = true }
        if self.limitUI != nextLimit { self.limitUI = nextLimit; changed = true }
        if self.limitEnabled != nextEnabled { self.limitEnabled = nextEnabled; changed = true }
        if self.percentageText != nextPct { self.percentageText = nextPct; changed = true }
        if self.wattsText != nextWatts { self.wattsText = nextWatts; changed = true }
        if self.tooltipText != nextTooltip { self.tooltipText = nextTooltip; changed = true }
        if self.accessibilityText != nextA11y { self.accessibilityText = nextA11y; changed = true }
        if changed {
            onChange?()
        }
    }
}

@MainActor
final class HeaderDisplayModel: ObservableObject {
    struct Snapshot: Equatable {
        var connectionState: ConnectionState = .connecting
        var mode: OperatingMode = .holdingOnAC
        var hasSocReading: Bool = true
        var uiSoc: Int = 0
        var rawSoc: Int = 0
        var liveBclm: Int? = nil
        var targetBclm: Int = 77
        var lastHardwareError: String? = nil
        var hasTemperatureReading: Bool = false
        var temperatureC: Double = 0
        var healthPercent: Double = 0
        var designCapacityMah: Int = 0
        var cycleCount: Int = 0
        var heatProtectionEnabled: Bool = true
        var heatMaxTempC: Double = 40
        var chargeLimitUI: Int = 80
        var limitEnabled: Bool = true
        var sailingModeEnabled: Bool = true
        var sailingLowerBound: Int = 75
        var externalConnected: Bool = false
        var isCharging: Bool = false
        var fullyCharged: Bool = false
        var adapterRatedWatts: Int = 0
        var adapterPowerWatts: Double = 0
        var systemPowerWatts: Double = 0
        var batteryPowerWatts: Double = 0
        var estimatedMinutesToLimit: Int? = nil
        var systemTimeRemainingMin: Int? = nil
        var ch0jCapability: CH0JCapability = .unknown
        var chargeControlBackend: ChargeControlBackend = .intelBCLM
        var adapterCutoffKey: AdapterCutoffKey? = nil
        var lastAppliedBclm: Int? = nil
        var supportedNativeLimits: [Int] = []
        var chargingInhibited: Bool = false
        var firmwareLower: Int? = nil
        var firmwareUpper: Int? = nil
        var cellDeltaMv: Int = 0
        var cellCount: Int = 0
        var localFallbackSoc: Int? = nil
        var localFallbackExternal: Bool = false

        var effectiveChargeLimitUI: Int {
            guard chargeControlBackend == .appleSiliconPowerUI else {
                return chargeLimitUI
            }
            if !limitEnabled || mode == .topUp || chargeLimitUI >= 100 {
                return 100
            }
            return lastAppliedBclm ?? PowerUIClient.snapLimit(chargeLimitUI, to: supportedNativeLimits)
        }
    }

    @Published var snapshot = Snapshot()
    @Published var isBusy: Bool = false
    @Published var errorMessage: String? = nil
    @Published var statusBannerMessage: String? = nil
    @Published var showInlineDiagnostics: Bool = false
    @Published var manualDischargeReachedTarget: Int? = nil

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?
    ) {
        var next = Snapshot()
        next.connectionState = connectionState
        if let local = localFallback, local.hasSocReading {
            next.localFallbackSoc = local.uiSoc
            next.localFallbackExternal = local.externalConnected
        }
        if let status {
            let t = status.telemetry
            let c = status.config
            next.mode = status.mode
            next.hasSocReading = t.hasSocReading
            next.uiSoc = t.uiSoc
            next.rawSoc = t.rawSoc
            next.liveBclm = t.smcBclm
            next.targetBclm = status.targetBclm
            next.lastHardwareError = status.lastHardwareError
            next.hasTemperatureReading = t.hasTemperatureReading
            next.temperatureC = (t.temperatureC * 10.0).rounded() / 10.0
            next.healthPercent = (t.healthPercent * 10.0).rounded() / 10.0
            next.designCapacityMah = t.designCapacityMah
            next.cycleCount = t.cycleCount
            next.heatProtectionEnabled = c.heatProtectionEnabled
            next.heatMaxTempC = c.heatProtectionMaxTempC
            next.chargeLimitUI = c.chargeLimitUI
            next.limitEnabled = c.enabled
            next.sailingModeEnabled = c.sailingModeEnabled
            next.sailingLowerBound = c.sailingLowerBound()
            next.externalConnected = t.externalConnected
            next.isCharging = t.isCharging
            next.fullyCharged = t.fullyCharged
            next.adapterRatedWatts = t.adapterRatedWatts
            next.adapterPowerWatts = (t.adapterPowerWatts * 10.0).rounded() / 10.0
            next.systemPowerWatts = (t.systemPowerWatts * 10.0).rounded() / 10.0
            next.batteryPowerWatts = (t.batteryPowerWatts * 10.0).rounded() / 10.0
            next.ch0jCapability = status.ch0jCapability
            next.chargeControlBackend = status.chargeControlBackend
            next.adapterCutoffKey = status.adapterCutoffKey
            next.lastAppliedBclm = status.lastAppliedBclm
            next.supportedNativeLimits = status.supportedNativeLimits
            next.chargingInhibited = status.chargingInhibited
            next.firmwareLower = t.smcFirmwareLower
            next.firmwareUpper = t.smcFirmwareUpper
            next.cellDeltaMv = t.cellDeltaMv
            next.cellCount = t.cellVoltagesMv.count
            let effectiveLimit = next.effectiveChargeLimitUI
            next.estimatedMinutesToLimit = c.enabled && !c.topUpActive && effectiveLimit < 100
                ? VoltGuardFormatters.estimatedMinutesToLimit(telemetry: t, limitUI: effectiveLimit)
                : nil
            next.systemTimeRemainingMin = t.timeRemainingMin
        }
        if snapshot != next {
            snapshot = next
        }
    }
}

/// Scoped state for Charge Limit, Controls, Schedules, and Settings views.
/// Omits high-frequency watt and uptime fields to reduce unnecessary view updates.
@MainActor
final class ConfigDisplayModel: ObservableObject {
    @Published var connectionState: ConnectionState = .connecting
    @Published var config: VoltGuardConfig = VoltGuardConfig()
    @Published var mode: OperatingMode = .holdingOnAC
    @Published var ch0jCapability: CH0JCapability = .unknown
    @Published var chargeControlBackend: ChargeControlBackend = .intelBCLM
    @Published var adapterCutoffKey: AdapterCutoffKey? = nil
    @Published var supportedNativeLimits: [Int] = []
    @Published var sailingHolding: Bool = false
    @Published var heatPaused: Bool = false
    @Published var uiSoc: Int = 0
    @Published var externalConnected: Bool = false
    @Published var roundedTempC: Double = 0
    @Published var launchAtLoginStatus: SMAppService.Status = .notRegistered
    @Published var showPercentageInMenuBar: Bool = true
    @Published var showWattsInMenuBar: Bool = false
    @Published var menuBarPowerMetric: MenuBarPowerMetric = .auto
    @Published var sliderLimit: Double = 80
    @Published var isEditingLimitSlider: Bool = false
    @Published var pendingLimitCommit: Int? = nil
    @Published var lastFiredScheduleOccurrences: [String: String] = [:]
    @Published var installingUpdate = false
    @Published var availableUpdate: ReleaseUpdateInfo? = nil
    @Published var isCheckingForUpdates: Bool = false
    @Published var lastUpdateCheckMessage: String? = nil
    @Published var updateBannerDismissed: Bool = false
    @Published var automaticallyCheckForUpdates: Bool = true

    var isConnected: Bool { connectionState.isConnected }

    var launchAtLoginEnabled: Bool {
        launchAtLoginStatus == .enabled || launchAtLoginStatus == .requiresApproval
    }

    var effectivePreviewBclm: Int {
        let limit = Int(sliderLimit.rounded())
        if limit >= 100 { return 100 }
        return max(10, min(100, limit - config.hardwareOffset))
    }

    func update(connectionState: ConnectionState, status: DaemonStatus?) {
        if self.connectionState != connectionState {
            self.connectionState = connectionState
        }
        guard let status else { return }

        if config != status.config { config = status.config }
        if mode != status.mode { mode = status.mode }
        if ch0jCapability != status.ch0jCapability { ch0jCapability = status.ch0jCapability }
        if chargeControlBackend != status.chargeControlBackend { chargeControlBackend = status.chargeControlBackend }
        if adapterCutoffKey != status.adapterCutoffKey { adapterCutoffKey = status.adapterCutoffKey }
        if supportedNativeLimits != status.supportedNativeLimits { supportedNativeLimits = status.supportedNativeLimits }
        if sailingHolding != status.sailingHolding { sailingHolding = status.sailingHolding }
        if heatPaused != status.heatPaused { heatPaused = status.heatPaused }
        if uiSoc != status.telemetry.uiSoc { uiSoc = status.telemetry.uiSoc }
        if externalConnected != status.telemetry.externalConnected { externalConnected = status.telemetry.externalConnected }

        let nextTemp = (status.telemetry.temperatureC * 10.0).rounded() / 10.0
        if roundedTempC != nextTemp { roundedTempC = nextTemp }
        if lastFiredScheduleOccurrences != status.lastFiredScheduleOccurrences {
            lastFiredScheduleOccurrences = status.lastFiredScheduleOccurrences
        }

        if !isEditingLimitSlider {
            if let pending = pendingLimitCommit {
                if status.config.chargeLimitUI == pending {
                    pendingLimitCommit = nil
                    sliderLimit = Double(pending)
                }
            } else {
                let nextSlider = Double(status.config.chargeLimitUI)
                if sliderLimit != nextSlider { sliderLimit = nextSlider }
            }
        }
    }
}

@MainActor
final class TelemetryDisplayModel: ObservableObject {
    struct Snapshot: Equatable {
        var connectionState: ConnectionState = .connecting
        var telemetry: BatteryTelemetry = BatteryTelemetry(timestamp: Date(timeIntervalSinceReferenceDate: 0))
        var heatProtectionEnabled: Bool = true
        var heatMaxTempC: Double = 40.0
        var ch0jCapability: CH0JCapability = .unknown
        var chargeControlBackend: ChargeControlBackend = .intelBCLM
        var adapterCutoffKey: AdapterCutoffKey? = nil
        var supportedNativeLimits: [Int] = []
        var targetBclm: Int? = nil
        var lastAppliedBclm: Int? = nil
        var lastHardwareError: String? = nil
        var daemonVersion: String? = nil
        var daemonPid: Int32 = 0
        var uptimeSeconds: Int = 0
        var chargeLimitUI: Int = 80
        var limitEnabled: Bool = true
        var topUpActive: Bool = false
        var isReadOnlyFallback: Bool = false

        var effectiveChargeLimitUI: Int {
            guard chargeControlBackend == .appleSiliconPowerUI else {
                return chargeLimitUI
            }
            if !limitEnabled || topUpActive || chargeLimitUI >= 100 {
                return 100
            }
            return lastAppliedBclm ?? PowerUIClient.snapLimit(chargeLimitUI, to: supportedNativeLimits)
        }
    }

    @Published var snapshot = Snapshot()
    @Published var lastUpdatedAt: Date? = nil
    @Published var isBusy: Bool = false

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?
    ) {
        var next = Snapshot()
        next.connectionState = connectionState
        if connectionState.isConnected, let status {
            var t = status.telemetry
            let ts = t.timestamp
            t.timestamp = Date(timeIntervalSinceReferenceDate: 0)
            next.telemetry = t
            next.heatProtectionEnabled = status.config.heatProtectionEnabled
            next.heatMaxTempC = status.config.heatProtectionMaxTempC
            next.ch0jCapability = status.ch0jCapability
            next.chargeControlBackend = status.chargeControlBackend
            next.adapterCutoffKey = status.adapterCutoffKey
            next.supportedNativeLimits = status.supportedNativeLimits
            next.targetBclm = status.targetBclm
            next.lastAppliedBclm = status.lastAppliedBclm
            next.lastHardwareError = status.lastHardwareError
            next.daemonVersion = status.daemonVersion
            next.daemonPid = status.daemonPid
            next.uptimeSeconds = status.uptimeSeconds
            next.chargeLimitUI = status.config.chargeLimitUI
            next.limitEnabled = status.config.enabled
            next.topUpActive = status.config.topUpActive
            next.isReadOnlyFallback = false
            lastUpdatedAt = ts
        } else if let fallback = localFallback {
            var t = fallback
            let ts = t.timestamp
            t.timestamp = Date(timeIntervalSinceReferenceDate: 0)
            next.telemetry = t
            next.daemonVersion = status?.daemonVersion
            next.targetBclm = status?.targetBclm
            next.lastAppliedBclm = status?.lastAppliedBclm
            next.isReadOnlyFallback = true
            lastUpdatedAt = ts
        }
        if snapshot != next {
            snapshot = next
        }
    }
}
