import Foundation

public enum VoltGuardPaths {
    public static let socketPath = "/var/run/voltguard.sock"
    public static let supportDir = "/Library/Application Support/VoltGuard"
    public static let configPath = "/Library/Application Support/VoltGuard/config.json"
    public static let daemonLogPath = "/var/log/voltguardd.log"
    public static let version = "1.0.0"
}

public enum CH0JCapability: String, Codable, Sendable, Equatable {
    case unknown
    case supported
    case restrictedByOS
    case notPresent
}

public enum CalibrationPhase: String, Codable, Sendable, Equatable {
    case idle
    case chargingTo100
    case holdingAt100First
    case dischargingTo15
    case holdingAt15
    case rechargingTo100
    case holdingAt100Final

    public var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .chargingTo100: return "Step 1/6: Charging to 100%"
        case .holdingAt100First: return "Step 2/6: Holding at 100%"
        case .dischargingTo15: return "Step 3/6: Discharging to 15%"
        case .holdingAt15: return "Step 4/6: Holding at 15%"
        case .rechargingTo100: return "Step 5/6: Recharging to 100%"
        case .holdingAt100Final: return "Step 6/6: Final Hold at 100%"
        }
    }
}

public struct CalibrationState: Codable, Sendable, Equatable {
    public var phase: CalibrationPhase
    public var phaseStartedAt: Date?
    public var holdDurationSeconds: Int
    public var needsManualUnplug: Bool

    public init(
        phase: CalibrationPhase = .idle,
        phaseStartedAt: Date? = nil,
        holdDurationSeconds: Int = 3600,
        needsManualUnplug: Bool = false
    ) {
        self.phase = phase
        self.phaseStartedAt = phaseStartedAt
        self.holdDurationSeconds = holdDurationSeconds
        self.needsManualUnplug = needsManualUnplug
    }

    public var isActive: Bool {
        phase != .idle
    }
}

public enum ScheduleAction: String, Codable, Sendable, Equatable, CaseIterable {
    case setLimit
    case topUp
    case startCalibration
    case enableSailing
    case disableSailing

    public var displayName: String {
        switch self {
        case .setLimit: return "Set Charge Limit"
        case .topUp: return "Top Up to 100%"
        case .startCalibration: return "Start Calibration"
        case .enableSailing: return "Enable Sailing Mode"
        case .disableSailing: return "Disable Sailing Mode"
        }
    }
}

public struct ChargeSchedule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// Calendar weekday numbers: 1 = Sunday ... 7 = Saturday
    public var weekdays: [Int]
    public var hour: Int
    public var minute: Int
    public var action: ScheduleAction
    public var limitValue: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        weekdays: [Int] = [2, 3, 4, 5, 6],
        hour: Int = 8,
        minute: Int = 0,
        action: ScheduleAction = .setLimit,
        limitValue: Int? = 80
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.weekdays = weekdays
        self.hour = hour
        self.minute = minute
        self.action = action
        self.limitValue = limitValue
    }
}

public struct VoltGuardConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// User-desired displayed macOS percentage (20...100). Default 80.
    public var chargeLimitUI: Int
    /// Intel T2 SMC offset: writing (chargeLimitUI - hardwareOffset) stops macOS UI near chargeLimitUI. Default 3 (80 -> 77).
    public var hardwareOffset: Int
    /// Sailing Mode: stops charging at chargeLimitUI and lets battery drop by sailingDifference before charging again.
    public var sailingModeEnabled: Bool
    public var sailingDifference: Int
    /// Heat Protection: pauses charging when battery temp >= maxTempC, resumes when <= resumeTempC.
    public var heatProtectionEnabled: Bool
    public var heatProtectionMaxTempC: Double
    public var heatProtectionResumeTempC: Double
    /// Top Up: temporarily charges to 100%, auto-clears once full & unplugged (or user cancels).
    public var topUpActive: Bool
    /// Pause Charging Now: holds battery at current SoC on wall power until disabled.
    public var pauseChargingActive: Bool
    /// Forced Discharge target (if non-nil, attempts to discharge down to this UI SoC).
    public var dischargeTargetUI: Int?
    /// Calibration Mode state.
    public var calibration: CalibrationState
    /// Recurring schedules.
    public var schedules: [ChargeSchedule]
    /// Re-apply hardware BCLM before sleep and immediately on wake.
    public var enforceOnSleepWake: Bool
    /// Prevent idle sleep while Top Up, Discharge, or Calibration is running.
    public var preventSleepDuringActiveOps: Bool

    public init(
        enabled: Bool = true,
        chargeLimitUI: Int = 80,
        hardwareOffset: Int = 3,
        sailingModeEnabled: Bool = true,
        sailingDifference: Int = 5,
        heatProtectionEnabled: Bool = true,
        heatProtectionMaxTempC: Double = 40.0,
        heatProtectionResumeTempC: Double = 36.0,
        topUpActive: Bool = false,
        pauseChargingActive: Bool = false,
        dischargeTargetUI: Int? = nil,
        calibration: CalibrationState = CalibrationState(),
        schedules: [ChargeSchedule] = [],
        enforceOnSleepWake: Bool = true,
        preventSleepDuringActiveOps: Bool = true
    ) {
        self.enabled = enabled
        self.chargeLimitUI = chargeLimitUI
        self.hardwareOffset = hardwareOffset
        self.sailingModeEnabled = sailingModeEnabled
        self.sailingDifference = sailingDifference
        self.heatProtectionEnabled = heatProtectionEnabled
        self.heatProtectionMaxTempC = heatProtectionMaxTempC
        self.heatProtectionResumeTempC = heatProtectionResumeTempC
        self.topUpActive = topUpActive
        self.pauseChargingActive = pauseChargingActive
        self.dischargeTargetUI = dischargeTargetUI
        self.calibration = calibration
        self.schedules = schedules
        self.enforceOnSleepWake = enforceOnSleepWake
        self.preventSleepDuringActiveOps = preventSleepDuringActiveOps
    }

    public func clamped() -> VoltGuardConfig {
        var copy = self
        copy.chargeLimitUI = max(20, min(100, copy.chargeLimitUI))
        copy.hardwareOffset = max(0, min(5, copy.hardwareOffset))
        copy.sailingDifference = max(2, min(40, copy.sailingDifference))
        copy.heatProtectionMaxTempC = max(32.0, min(55.0, copy.heatProtectionMaxTempC))
        copy.heatProtectionResumeTempC = max(25.0, min(copy.heatProtectionMaxTempC - 1.0, copy.heatProtectionResumeTempC))
        if let target = copy.dischargeTargetUI {
            copy.dischargeTargetUI = max(15, min(95, target))
        }
        return copy
    }

    public var effectiveHardwareLimitForTarget: UInt8 {
        if chargeLimitUI >= 100 { return 100 }
        return UInt8(max(10, min(100, chargeLimitUI - hardwareOffset)))
    }
}

public enum OperatingMode: String, Codable, Sendable, Equatable {
    case disabled
    case onBattery
    case charging
    case holdingOnAC
    case sailing
    case pausedOnAC
    case topUp
    case heatProtected
    case discharging
    case dischargingManualNeeded
    case calibrating

    public var displayTitle: String {
        switch self {
        case .disabled: return "Disabled (Apple Default)"
        case .onBattery: return "Running on Battery"
        case .charging: return "Charging to Limit"
        case .holdingOnAC: return "Running on Wall Power"
        case .sailing: return "Sailing on Wall Power"
        case .pausedOnAC: return "Charging Paused (Wall Power)"
        case .topUp: return "Top Up to 100%"
        case .heatProtected: return "Heat Protection Active"
        case .discharging: return "Discharging"
        case .dischargingManualNeeded: return "Unplug to Discharge"
        case .calibrating: return "Calibrating Battery"
        }
    }
}

public struct BatteryTelemetry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var uiSoc: Int
    public var rawSoc: Int
    public var currentCapacityMah: Int
    public var maxCapacityMah: Int
    public var designCapacityMah: Int
    public var healthPercent: Double
    public var cycleCount: Int
    public var designCycleCount: Int
    public var voltageMv: Int
    public var amperageMa: Int
    /// Positive = charging into battery, Negative = discharging from battery, ~0 = bypassed/idle.
    public var batteryPowerWatts: Double
    public var systemPowerWatts: Double
    public var adapterPowerWatts: Double
    public var adapterRatedWatts: Int
    public var adapterName: String
    public var adapterVoltageMv: Int
    public var adapterCurrentMa: Int
    public var cellVoltagesMv: [Int]
    public var cellDeltaMv: Int
    public var temperatureC: Double
    public var thermistorTempsC: [String: Double]
    public var externalConnected: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var timeRemainingMin: Int?
    public var smcBclm: Int?
    public var smcCh0j: Int?

    public init(
        timestamp: Date = Date(),
        uiSoc: Int = 0,
        rawSoc: Int = 0,
        currentCapacityMah: Int = 0,
        maxCapacityMah: Int = 0,
        designCapacityMah: Int = 0,
        healthPercent: Double = 0,
        cycleCount: Int = 0,
        designCycleCount: Int = 1000,
        voltageMv: Int = 0,
        amperageMa: Int = 0,
        batteryPowerWatts: Double = 0,
        systemPowerWatts: Double = 0,
        adapterPowerWatts: Double = 0,
        adapterRatedWatts: Int = 0,
        adapterName: String = "None",
        adapterVoltageMv: Int = 0,
        adapterCurrentMa: Int = 0,
        cellVoltagesMv: [Int] = [],
        cellDeltaMv: Int = 0,
        temperatureC: Double = 0,
        thermistorTempsC: [String: Double] = [:],
        externalConnected: Bool = false,
        isCharging: Bool = false,
        fullyCharged: Bool = false,
        timeRemainingMin: Int? = nil,
        smcBclm: Int? = nil,
        smcCh0j: Int? = nil
    ) {
        self.timestamp = timestamp
        self.uiSoc = uiSoc
        self.rawSoc = rawSoc
        self.currentCapacityMah = currentCapacityMah
        self.maxCapacityMah = maxCapacityMah
        self.designCapacityMah = designCapacityMah
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.voltageMv = voltageMv
        self.amperageMa = amperageMa
        self.batteryPowerWatts = batteryPowerWatts
        self.systemPowerWatts = systemPowerWatts
        self.adapterPowerWatts = adapterPowerWatts
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterName = adapterName
        self.adapterVoltageMv = adapterVoltageMv
        self.adapterCurrentMa = adapterCurrentMa
        self.cellVoltagesMv = cellVoltagesMv
        self.cellDeltaMv = cellDeltaMv
        self.temperatureC = temperatureC
        self.thermistorTempsC = thermistorTempsC
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.timeRemainingMin = timeRemainingMin
        self.smcBclm = smcBclm
        self.smcCh0j = smcCh0j
    }
}

public struct DaemonStatus: Codable, Sendable, Equatable {
    public var daemonVersion: String
    public var daemonPid: Int32
    public var uptimeSeconds: Int
    public var telemetry: BatteryTelemetry
    public var config: VoltGuardConfig
    public var mode: OperatingMode
    public var targetBclm: Int
    public var sailingHolding: Bool
    public var heatPaused: Bool
    public var ch0jCapability: CH0JCapability
    public var ch0jActive: Bool
    public var statusNote: String

    public init(
        daemonVersion: String = VoltGuardPaths.version,
        daemonPid: Int32 = 0,
        uptimeSeconds: Int = 0,
        telemetry: BatteryTelemetry = BatteryTelemetry(),
        config: VoltGuardConfig = VoltGuardConfig(),
        mode: OperatingMode = .holdingOnAC,
        targetBclm: Int = 77,
        sailingHolding: Bool = false,
        heatPaused: Bool = false,
        ch0jCapability: CH0JCapability = .unknown,
        ch0jActive: Bool = false,
        statusNote: String = ""
    ) {
        self.daemonVersion = daemonVersion
        self.daemonPid = daemonPid
        self.uptimeSeconds = uptimeSeconds
        self.telemetry = telemetry
        self.config = config
        self.mode = mode
        self.targetBclm = targetBclm
        self.sailingHolding = sailingHolding
        self.heatPaused = heatPaused
        self.ch0jCapability = ch0jCapability
        self.ch0jActive = ch0jActive
        self.statusNote = statusNote
    }
}
