import Foundation

public enum VoltGuardPaths {
    public static let socketPath = "/var/run/voltguard.sock"
    public static let sharedMemoryPath = "/var/run/voltguard.shm"
    public static let statusChangedNotification = "com.voltguard.statusChanged"
    public static let supportDir = "/Library/Application Support/VoltGuard"
    public static let configPath = "/Library/Application Support/VoltGuard/config.json"
    public static let runtimeStatePath = "/Library/Application Support/VoltGuard/runtime-state.json"
    public static let daemonLogPath = "/var/log/voltguardd.log"
    public static let version = "1.3.0"
}

public enum CH0JCapability: String, Codable, Sendable, Equatable {
    case unknown
    case supported
    case restrictedByOS
    case notPresent
}

public enum ChargeControlBackend: String, Codable, Sendable, Equatable {
    case intelBCLM
    case appleSiliconFirmware
    case appleSiliconCHTE
    case appleSiliconCH0B
    case appleSiliconPowerUI
    case unsupported

    public var isIntelBCLM: Bool {
        self == .intelBCLM
    }

    public var usesHardwareOffset: Bool {
        self == .intelBCLM
    }

    public var usesSoftwareChargingSwitch: Bool {
        self == .appleSiliconCHTE || self == .appleSiliconCH0B
    }

    public var enforcesDuringSleep: Bool {
        self == .intelBCLM || self == .appleSiliconFirmware || self == .appleSiliconPowerUI
    }

    public var supportsSailingWindow: Bool {
        self != .appleSiliconPowerUI && self != .unsupported
    }

    public var displayName: String {
        switch self {
        case .intelBCLM: return "Intel SMC (BCLM)"
        case .appleSiliconFirmware: return "Apple Silicon Firmware (bfF0/bfD0/bfE0)"
        case .appleSiliconCHTE: return "Apple Silicon SMC (CHTE)"
        case .appleSiliconCH0B: return "Apple Silicon SMC (CH0B/CH0C)"
        case .appleSiliconPowerUI: return "macOS Native (PowerUI)"
        case .unsupported: return "Unsupported (Read-Only)"
        }
    }

    public var shortBadgeLabel: String {
        switch self {
        case .intelBCLM: return "BCLM"
        case .appleSiliconFirmware: return "FW"
        case .appleSiliconCHTE: return "CHTE"
        case .appleSiliconCH0B: return "CH0B"
        case .appleSiliconPowerUI: return "Native"
        case .unsupported: return "Read-Only"
        }
    }
}

public enum AdapterCutoffKey: String, Codable, Sendable, Equatable {
    case ch0j = "CH0J"
    case ch0i = "CH0I"
    case chie = "CHIE"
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

public enum CalibrationOutcome: String, Codable, Sendable, Equatable {
    case none
    case completed
    case cancelled
    case emergencyAborted
}

public struct CalibrationState: Codable, Sendable, Equatable {
    public var phase: CalibrationPhase
    public var phaseStartedAt: Date?
    public var holdDurationSeconds: Int
    public var holdAccumulatedSeconds: Double
    public var lastHoldTickAt: Date?
    public var needsManualUnplug: Bool
    public var needsManualPlugIn: Bool

    public init(
        phase: CalibrationPhase = .idle,
        phaseStartedAt: Date? = nil,
        holdDurationSeconds: Int = VoltGuardConfig.Limits.defaultCalibrationHoldSeconds,
        holdAccumulatedSeconds: Double = 0,
        lastHoldTickAt: Date? = nil,
        needsManualUnplug: Bool = false,
        needsManualPlugIn: Bool = false
    ) {
        self.phase = phase
        self.phaseStartedAt = phaseStartedAt
        self.holdDurationSeconds = holdDurationSeconds
        self.holdAccumulatedSeconds = holdAccumulatedSeconds
        self.lastHoldTickAt = lastHoldTickAt
        self.needsManualUnplug = needsManualUnplug
        self.needsManualPlugIn = needsManualPlugIn
    }

    private enum CodingKeys: String, CodingKey {
        case phase, phaseStartedAt, holdDurationSeconds, holdAccumulatedSeconds, lastHoldTickAt
        case needsManualUnplug, needsManualPlugIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.phase = try c.decodeIfPresent(CalibrationPhase.self, forKey: .phase) ?? .idle
        self.phaseStartedAt = try c.decodeIfPresent(Date.self, forKey: .phaseStartedAt)
        self.holdDurationSeconds = try c.decodeIfPresent(Int.self, forKey: .holdDurationSeconds)
            ?? VoltGuardConfig.Limits.defaultCalibrationHoldSeconds
        self.holdAccumulatedSeconds = try c.decodeIfPresent(Double.self, forKey: .holdAccumulatedSeconds) ?? 0
        self.lastHoldTickAt = try c.decodeIfPresent(Date.self, forKey: .lastHoldTickAt)
        self.needsManualUnplug = try c.decodeIfPresent(Bool.self, forKey: .needsManualUnplug) ?? false
        self.needsManualPlugIn = try c.decodeIfPresent(Bool.self, forKey: .needsManualPlugIn) ?? false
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
        case .enableSailing: return "Enable Charge Window"
        case .disableSailing: return "Disable Charge Window"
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
    public var holdDurationSeconds: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        weekdays: [Int] = [2, 3, 4, 5, 6],
        hour: Int = 8,
        minute: Int = 0,
        action: ScheduleAction = .setLimit,
        limitValue: Int? = 80,
        holdDurationSeconds: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.weekdays = weekdays
        self.hour = hour
        self.minute = minute
        self.action = action
        self.limitValue = limitValue
        self.holdDurationSeconds = holdDurationSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, weekdays, hour, minute, action, limitValue, holdDurationSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.weekdays = try c.decode([Int].self, forKey: .weekdays)
        self.hour = try c.decode(Int.self, forKey: .hour)
        self.minute = try c.decode(Int.self, forKey: .minute)
        self.action = try c.decode(ScheduleAction.self, forKey: .action)
        self.limitValue = try c.decodeIfPresent(Int.self, forKey: .limitValue)
        self.holdDurationSeconds = try c.decodeIfPresent(Int.self, forKey: .holdDurationSeconds)
    }
}

public struct VoltGuardConfig: Codable, Sendable, Equatable {
    /// Centralized canonical parameter bounds shared by Core, Daemon, CLI, and App.
    public enum Limits {
        public static let chargeLimitRange: ClosedRange<Int> = 20...100
        public static let hardwareOffsetRange: ClosedRange<Int> = 0...5
        public static let sailingDifferenceRange: ClosedRange<Int> = 5...80
        public static let sailingDifferenceStep: Int = 5
        public static let sailingMinLowerBound: Int = 20
        public static let sailingLowerBoundRange: ClosedRange<Int> = 20...95
        public static let heatMaxTempRange: ClosedRange<Double> = 32.0...55.0
        public static let heatResumeMinTemp: Double = 25.0
        public static let dischargeTargetRange: ClosedRange<Int> = 15...95
        public static let defaultCalibrationHoldSeconds: Int = 1800
        public static let topUpAutoRevertMinutesRange: ClosedRange<Int> = 0...720
        public static let calibrationEmergencyAbortSoc: Int = 8
    }

    public var enabled: Bool
    /// User-desired displayed macOS percentage (20...100). Default 80.
    public var chargeLimitUI: Int
    /// Intel T2 SMC offset: writing (chargeLimitUI - hardwareOffset) stops macOS UI near chargeLimitUI. Default 3 (80 -> 77).
    public var hardwareOffset: Int
    /// Sailing Mode (Charge Window): stops charging at chargeLimitUI and resumes charging when battery drops to sailingLowerBound().
    public var sailingModeEnabled: Bool
    /// Legacy/relative window width (5...80%), used when sailingLowerBoundUI is nil.
    public var sailingDifference: Int
    /// Explicit UI percentage (20...95%) at which charging resumes in Sailing Mode; dynamically capped at max(20, chargeLimitUI - 5).
    public var sailingLowerBoundUI: Int?
    /// Heat Protection: pauses charging when battery temp >= maxTempC, resumes when <= resumeTempC.
    public var heatProtectionEnabled: Bool
    public var heatProtectionMaxTempC: Double
    public var heatProtectionResumeTempC: Double
    /// Top Up: temporarily charges to 100%, auto-clears once full & unplugged (or after auto-revert timeout).
    public var topUpActive: Bool
    /// Automatically revert Top Up to normal charge limit after N minutes at 100% on wall power (0 = disabled).
    public var topUpAutoRevertMinutes: Int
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
        sailingLowerBoundUI: Int? = nil,
        heatProtectionEnabled: Bool = true,
        heatProtectionMaxTempC: Double = 40.0,
        heatProtectionResumeTempC: Double = 36.0,
        topUpActive: Bool = false,
        topUpAutoRevertMinutes: Int = 120,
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
        self.sailingLowerBoundUI = sailingLowerBoundUI
        self.heatProtectionEnabled = heatProtectionEnabled
        self.heatProtectionMaxTempC = heatProtectionMaxTempC
        self.heatProtectionResumeTempC = heatProtectionResumeTempC
        self.topUpActive = topUpActive
        self.topUpAutoRevertMinutes = topUpAutoRevertMinutes
        self.pauseChargingActive = pauseChargingActive
        self.dischargeTargetUI = dischargeTargetUI
        self.calibration = calibration
        self.schedules = schedules
        self.enforceOnSleepWake = enforceOnSleepWake
        self.preventSleepDuringActiveOps = preventSleepDuringActiveOps
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, chargeLimitUI, hardwareOffset, sailingModeEnabled, sailingDifference, sailingLowerBoundUI
        case heatProtectionEnabled, heatProtectionMaxTempC, heatProtectionResumeTempC
        case topUpActive, topUpAutoRevertMinutes, pauseChargingActive, dischargeTargetUI
        case calibration, schedules, enforceOnSleepWake, preventSleepDuringActiveOps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.chargeLimitUI = try c.decodeIfPresent(Int.self, forKey: .chargeLimitUI) ?? 80
        self.hardwareOffset = try c.decodeIfPresent(Int.self, forKey: .hardwareOffset) ?? 3
        self.sailingModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .sailingModeEnabled) ?? true
        self.sailingDifference = try c.decodeIfPresent(Int.self, forKey: .sailingDifference) ?? 5
        self.sailingLowerBoundUI = try c.decodeIfPresent(Int.self, forKey: .sailingLowerBoundUI)
        self.heatProtectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .heatProtectionEnabled) ?? true
        self.heatProtectionMaxTempC = try c.decodeIfPresent(Double.self, forKey: .heatProtectionMaxTempC) ?? 40.0
        self.heatProtectionResumeTempC = try c.decodeIfPresent(Double.self, forKey: .heatProtectionResumeTempC) ?? 36.0
        self.topUpActive = try c.decodeIfPresent(Bool.self, forKey: .topUpActive) ?? false
        self.topUpAutoRevertMinutes = try c.decodeIfPresent(Int.self, forKey: .topUpAutoRevertMinutes) ?? 120
        self.pauseChargingActive = try c.decodeIfPresent(Bool.self, forKey: .pauseChargingActive) ?? false
        self.dischargeTargetUI = try c.decodeIfPresent(Int.self, forKey: .dischargeTargetUI)
        self.calibration = try c.decodeIfPresent(CalibrationState.self, forKey: .calibration) ?? CalibrationState()
        self.schedules = try c.decodeIfPresent([ChargeSchedule].self, forKey: .schedules) ?? []
        self.enforceOnSleepWake = try c.decodeIfPresent(Bool.self, forKey: .enforceOnSleepWake) ?? true
        self.preventSleepDuringActiveOps = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringActiveOps) ?? true
    }

    @inline(__always)
    public func clamped() -> VoltGuardConfig {
        let clampedLimit = max(Limits.chargeLimitRange.lowerBound, min(Limits.chargeLimitRange.upperBound, chargeLimitUI))
        let clampedOffset = max(Limits.hardwareOffsetRange.lowerBound, min(Limits.hardwareOffsetRange.upperBound, hardwareOffset))
        let clampedSail = max(Limits.sailingDifferenceRange.lowerBound, min(Limits.sailingDifferenceRange.upperBound, sailingDifference))
        let clampedSailLower: Int? = sailingLowerBoundUI.map {
            max(Limits.sailingLowerBoundRange.lowerBound, min(Limits.sailingLowerBoundRange.upperBound, $0))
        }
        let clampedMaxT = max(Limits.heatMaxTempRange.lowerBound, min(Limits.heatMaxTempRange.upperBound, heatProtectionMaxTempC))
        let clampedResT = max(Limits.heatResumeMinTemp, min(clampedMaxT - 1.0, heatProtectionResumeTempC))
        let clampedRevert = max(Limits.topUpAutoRevertMinutesRange.lowerBound, min(Limits.topUpAutoRevertMinutesRange.upperBound, topUpAutoRevertMinutes))
        let clampedDis: Int? = dischargeTargetUI.map {
            max(Limits.dischargeTargetRange.lowerBound, min(Limits.dischargeTargetRange.upperBound, $0))
        }
        if clampedLimit == chargeLimitUI &&
            clampedOffset == hardwareOffset &&
            clampedSail == sailingDifference &&
            clampedSailLower == sailingLowerBoundUI &&
            clampedMaxT == heatProtectionMaxTempC &&
            clampedResT == heatProtectionResumeTempC &&
            clampedRevert == topUpAutoRevertMinutes &&
            clampedDis == dischargeTargetUI {
            return self
        }
        var copy = self
        copy.chargeLimitUI = clampedLimit
        copy.hardwareOffset = clampedOffset
        copy.sailingDifference = clampedSail
        copy.sailingLowerBoundUI = clampedSailLower
        copy.heatProtectionMaxTempC = clampedMaxT
        copy.heatProtectionResumeTempC = clampedResT
        copy.topUpAutoRevertMinutes = clampedRevert
        copy.dischargeTargetUI = clampedDis
        return copy
    }

    public func maxSailingLowerBound(for limit: Int? = nil) -> Int {
        let upper = max(Limits.chargeLimitRange.lowerBound, min(Limits.chargeLimitRange.upperBound, limit ?? chargeLimitUI))
        return max(Limits.sailingMinLowerBound, upper - Limits.sailingDifferenceRange.lowerBound)
    }

    public func sailingLowerBound(for limit: Int? = nil) -> Int {
        let upper = max(Limits.chargeLimitRange.lowerBound, min(Limits.chargeLimitRange.upperBound, limit ?? chargeLimitUI))
        let maxLower = maxSailingLowerBound(for: upper)
        if let explicit = sailingLowerBoundUI {
            return max(Limits.sailingMinLowerBound, min(maxLower, explicit))
        }
        let diff = max(Limits.sailingDifferenceRange.lowerBound, min(Limits.sailingDifferenceRange.upperBound, sailingDifference))
        return max(Limits.sailingMinLowerBound, min(maxLower, upper - diff))
    }

    /// Next stepped resume-charging percentage for Sailing Mode in `Limits.sailingDifferenceStep` (5%) increments,
    /// bounded cleanly between `Limits.sailingMinLowerBound` (20%) and `maxSailingLowerBound(for:)`.
    public func nextSailingLowerBound(increment: Bool, for limit: Int? = nil) -> Int? {
        let minLower = Limits.sailingMinLowerBound
        let maxLower = maxSailingLowerBound(for: limit)
        let step = Limits.sailingDifferenceStep
        let current = sailingLowerBound(for: limit)
        if increment {
            guard current < maxLower else { return nil }
            return min(maxLower, ((current / step) + 1) * step)
        } else {
            guard current > minLower else { return nil }
            return max(minLower, ((current - 1) / step) * step)
        }
    }

    /// Maximum stepped sailing window width for a given charge limit so the window can reach
    /// `Limits.sailingMinLowerBound` (20%) in `Limits.sailingDifferenceStep` (5%) increments
    /// without dead steps past the 20% floor.
    public func maxSteppedSailingDifference(for limit: Int? = nil) -> Int {
        let upper = max(Limits.chargeLimitRange.lowerBound, min(Limits.chargeLimitRange.upperBound, limit ?? chargeLimitUI))
        let step = Limits.sailingDifferenceStep
        let needed = max(0, upper - Limits.sailingMinLowerBound)
        let roundedUp = ((needed + step - 1) / step) * step
        return max(Limits.sailingDifferenceRange.lowerBound, min(Limits.sailingDifferenceRange.upperBound, roundedUp))
    }

    public func nextSailingDifference(increment: Bool, for limit: Int? = nil) -> Int? {
        let minDiff = Limits.sailingDifferenceRange.lowerBound
        let maxDiff = maxSteppedSailingDifference(for: limit)
        let step = Limits.sailingDifferenceStep
        let current = max(minDiff, min(maxDiff, sailingDifference))
        if increment {
            guard current < maxDiff else { return nil }
            return min(maxDiff, ((current / step) + 1) * step)
        } else {
            guard current > minDiff else { return nil }
            return max(minDiff, ((current - 1) / step) * step)
        }
    }

    public var effectiveHardwareLimitForTarget: UInt8 {
        if chargeLimitUI >= 100 { return 100 }
        return UInt8(max(10, min(100, chargeLimitUI - hardwareOffset)))
    }
}

/// Partial configuration update applied atomically by the daemon without overwriting unrelated
/// runtime-owned config fields (such as calibration phase or auto-cleared flags).
public struct ConfigPatch: Codable, Sendable, Equatable {
    public var expectedRevision: UInt64?
    public var enabled: Bool?
    public var chargeLimitUI: Int?
    public var hardwareOffset: Int?
    public var sailingModeEnabled: Bool?
    public var sailingDifference: Int?
    public var sailingLowerBoundUI: Int?
    public var heatProtectionEnabled: Bool?
    public var heatProtectionMaxTempC: Double?
    public var heatProtectionResumeTempC: Double?
    public var topUpAutoRevertMinutes: Int?
    public var enforceOnSleepWake: Bool?
    public var preventSleepDuringActiveOps: Bool?

    public init(
        expectedRevision: UInt64? = nil,
        enabled: Bool? = nil,
        chargeLimitUI: Int? = nil,
        hardwareOffset: Int? = nil,
        sailingModeEnabled: Bool? = nil,
        sailingDifference: Int? = nil,
        sailingLowerBoundUI: Int? = nil,
        heatProtectionEnabled: Bool? = nil,
        heatProtectionMaxTempC: Double? = nil,
        heatProtectionResumeTempC: Double? = nil,
        topUpAutoRevertMinutes: Int? = nil,
        enforceOnSleepWake: Bool? = nil,
        preventSleepDuringActiveOps: Bool? = nil
    ) {
        self.expectedRevision = expectedRevision
        self.enabled = enabled
        self.chargeLimitUI = chargeLimitUI
        self.hardwareOffset = hardwareOffset
        self.sailingModeEnabled = sailingModeEnabled
        self.sailingDifference = sailingDifference
        self.sailingLowerBoundUI = sailingLowerBoundUI
        self.heatProtectionEnabled = heatProtectionEnabled
        self.heatProtectionMaxTempC = heatProtectionMaxTempC
        self.heatProtectionResumeTempC = heatProtectionResumeTempC
        self.topUpAutoRevertMinutes = topUpAutoRevertMinutes
        self.enforceOnSleepWake = enforceOnSleepWake
        self.preventSleepDuringActiveOps = preventSleepDuringActiveOps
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
        case .holdingOnAC: return "Running on Power Adapter"
        case .sailing: return "Charge Window Active"
        case .pausedOnAC: return "Charging Paused"
        case .topUp: return "Charging to 100%"
        case .heatProtected: return "Heat Protection Active"
        case .discharging: return "Discharging"
        case .dischargingManualNeeded: return "Unplug to Discharge"
        case .calibrating: return "Calibrating Battery"
        }
    }
}

public struct BatteryTelemetry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var isSampleValid: Bool
    public var hasSocReading: Bool
    public var uiSoc: Int
    public var rawSoc: Int
    public var currentCapacityMah: Int
    public var maxCapacityMah: Int
    public var designCapacityMah: Int
    public var healthPercent: Double
    public var cycleCount: Int
    public var designCycleCount: Int
    public var designCycleCountReported: Bool
    public var voltageMv: Int
    public var amperageMa: Int
    /// Positive = charging into battery, Negative = discharging from battery, ~0 = not charging/idle.
    public var batteryPowerWatts: Double
    public var systemPowerWatts: Double
    public var adapterPowerWatts: Double
    public var adapterRatedWatts: Int
    public var adapterName: String
    public var adapterVoltageMv: Int
    public var adapterCurrentMa: Int
    public var cellVoltagesMv: [Int]
    public var cellDeltaMv: Int
    public var cellSourceIsSMC: Bool
    public var temperatureC: Double
    public var hasTemperatureReading: Bool
    public var temperatureIsFresh: Bool
    public var thermistorTempsC: [String: Double]
    public var externalConnected: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var timeRemainingMin: Int?
    public var smcBclm: Int?
    public var smcCh0j: Int?
    public var smcBclmFresh: Bool
    public var smcCh0jFresh: Bool
    public var smcChargingInhibited: Bool?
    public var smcFirmwareUpper: Int?
    public var smcFirmwareLower: Int?

    public init(
        timestamp: Date = Date(),
        isSampleValid: Bool = true,
        hasSocReading: Bool = true,
        uiSoc: Int = 0,
        rawSoc: Int = 0,
        currentCapacityMah: Int = 0,
        maxCapacityMah: Int = 0,
        designCapacityMah: Int = 0,
        healthPercent: Double = 0,
        cycleCount: Int = 0,
        designCycleCount: Int = 1000,
        designCycleCountReported: Bool = true,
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
        cellSourceIsSMC: Bool = false,
        temperatureC: Double = 0,
        hasTemperatureReading: Bool? = nil,
        temperatureIsFresh: Bool? = nil,
        thermistorTempsC: [String: Double] = [:],
        externalConnected: Bool = false,
        isCharging: Bool = false,
        fullyCharged: Bool = false,
        timeRemainingMin: Int? = nil,
        smcBclm: Int? = nil,
        smcCh0j: Int? = nil,
        smcBclmFresh: Bool = false,
        smcCh0jFresh: Bool = false,
        smcChargingInhibited: Bool? = nil,
        smcFirmwareUpper: Int? = nil,
        smcFirmwareLower: Int? = nil
    ) {
        self.timestamp = timestamp
        self.isSampleValid = isSampleValid
        self.hasSocReading = hasSocReading
        self.uiSoc = uiSoc
        self.rawSoc = rawSoc
        self.currentCapacityMah = currentCapacityMah
        self.maxCapacityMah = maxCapacityMah
        self.designCapacityMah = designCapacityMah
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.designCycleCountReported = designCycleCountReported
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
        self.cellSourceIsSMC = cellSourceIsSMC
        self.temperatureC = temperatureC
        let resolvedHasTemp = hasTemperatureReading ?? (temperatureC > 0 || !thermistorTempsC.isEmpty)
        self.hasTemperatureReading = resolvedHasTemp
        self.temperatureIsFresh = temperatureIsFresh ?? resolvedHasTemp
        self.thermistorTempsC = thermistorTempsC
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.timeRemainingMin = timeRemainingMin
        self.smcBclm = smcBclm
        self.smcCh0j = smcCh0j
        self.smcBclmFresh = smcBclmFresh
        self.smcCh0jFresh = smcCh0jFresh
        self.smcChargingInhibited = smcChargingInhibited
        self.smcFirmwareUpper = smcFirmwareUpper
        self.smcFirmwareLower = smcFirmwareLower
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, isSampleValid, hasSocReading, uiSoc, rawSoc
        case currentCapacityMah, maxCapacityMah, designCapacityMah, healthPercent
        case cycleCount, designCycleCount, designCycleCountReported
        case voltageMv, amperageMa, batteryPowerWatts, systemPowerWatts, adapterPowerWatts
        case adapterRatedWatts, adapterName, adapterVoltageMv, adapterCurrentMa
        case cellVoltagesMv, cellDeltaMv, cellSourceIsSMC, temperatureC, hasTemperatureReading, temperatureIsFresh, thermistorTempsC
        case externalConnected, isCharging, fullyCharged, timeRemainingMin, smcBclm, smcCh0j
        case smcBclmFresh, smcCh0jFresh
        case smcChargingInhibited, smcFirmwareUpper, smcFirmwareLower
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.isSampleValid = try c.decodeIfPresent(Bool.self, forKey: .isSampleValid) ?? true
        self.hasSocReading = try c.decodeIfPresent(Bool.self, forKey: .hasSocReading) ?? true
        self.uiSoc = try c.decodeIfPresent(Int.self, forKey: .uiSoc) ?? 0
        self.rawSoc = try c.decodeIfPresent(Int.self, forKey: .rawSoc) ?? 0
        self.currentCapacityMah = try c.decodeIfPresent(Int.self, forKey: .currentCapacityMah) ?? 0
        self.maxCapacityMah = try c.decodeIfPresent(Int.self, forKey: .maxCapacityMah) ?? 0
        self.designCapacityMah = try c.decodeIfPresent(Int.self, forKey: .designCapacityMah) ?? 0
        self.healthPercent = try c.decodeIfPresent(Double.self, forKey: .healthPercent) ?? 0
        self.cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount) ?? 0
        self.designCycleCount = try c.decodeIfPresent(Int.self, forKey: .designCycleCount) ?? 1000
        self.designCycleCountReported = try c.decodeIfPresent(Bool.self, forKey: .designCycleCountReported) ?? true
        self.voltageMv = try c.decodeIfPresent(Int.self, forKey: .voltageMv) ?? 0
        self.amperageMa = try c.decodeIfPresent(Int.self, forKey: .amperageMa) ?? 0
        self.batteryPowerWatts = try c.decodeIfPresent(Double.self, forKey: .batteryPowerWatts) ?? 0
        self.systemPowerWatts = try c.decodeIfPresent(Double.self, forKey: .systemPowerWatts) ?? 0
        self.adapterPowerWatts = try c.decodeIfPresent(Double.self, forKey: .adapterPowerWatts) ?? 0
        self.adapterRatedWatts = try c.decodeIfPresent(Int.self, forKey: .adapterRatedWatts) ?? 0
        self.adapterName = try c.decodeIfPresent(String.self, forKey: .adapterName) ?? "None"
        self.adapterVoltageMv = try c.decodeIfPresent(Int.self, forKey: .adapterVoltageMv) ?? 0
        self.adapterCurrentMa = try c.decodeIfPresent(Int.self, forKey: .adapterCurrentMa) ?? 0
        self.cellVoltagesMv = try c.decodeIfPresent([Int].self, forKey: .cellVoltagesMv) ?? []
        self.cellDeltaMv = try c.decodeIfPresent(Int.self, forKey: .cellDeltaMv) ?? 0
        self.cellSourceIsSMC = try c.decodeIfPresent(Bool.self, forKey: .cellSourceIsSMC) ?? false
        let decodedTemp = try c.decodeIfPresent(Double.self, forKey: .temperatureC) ?? 0
        let decodedThermistors = try c.decodeIfPresent([String: Double].self, forKey: .thermistorTempsC) ?? [:]
        self.temperatureC = decodedTemp
        self.thermistorTempsC = decodedThermistors
        self.hasTemperatureReading = try c.decodeIfPresent(Bool.self, forKey: .hasTemperatureReading)
            ?? (decodedTemp > 0 || !decodedThermistors.isEmpty)
        self.temperatureIsFresh = try c.decodeIfPresent(Bool.self, forKey: .temperatureIsFresh)
            ?? self.hasTemperatureReading
        self.externalConnected = try c.decodeIfPresent(Bool.self, forKey: .externalConnected) ?? false
        self.isCharging = try c.decodeIfPresent(Bool.self, forKey: .isCharging) ?? false
        self.fullyCharged = try c.decodeIfPresent(Bool.self, forKey: .fullyCharged) ?? false
        self.timeRemainingMin = try c.decodeIfPresent(Int.self, forKey: .timeRemainingMin)
        self.smcBclm = try c.decodeIfPresent(Int.self, forKey: .smcBclm)
        self.smcCh0j = try c.decodeIfPresent(Int.self, forKey: .smcCh0j)
        self.smcBclmFresh = try c.decodeIfPresent(Bool.self, forKey: .smcBclmFresh) ?? false
        self.smcCh0jFresh = try c.decodeIfPresent(Bool.self, forKey: .smcCh0jFresh) ?? false
        self.smcChargingInhibited = try c.decodeIfPresent(Bool.self, forKey: .smcChargingInhibited)
        self.smcFirmwareUpper = try c.decodeIfPresent(Int.self, forKey: .smcFirmwareUpper)
        self.smcFirmwareLower = try c.decodeIfPresent(Int.self, forKey: .smcFirmwareLower)
    }
}

public struct DaemonStatus: Codable, Sendable, Equatable {
    public var daemonVersion: String
    public var daemonPid: Int32
    public var uptimeSeconds: Int
    public var configRevision: UInt64
    public var telemetry: BatteryTelemetry
    public var config: VoltGuardConfig
    public var mode: OperatingMode
    public var targetBclm: Int
    public var lastAppliedBclm: Int?
    public var lastHardwareError: String?
    public var lastPersistenceError: String?
    public var lastHardwareVerifiedAt: Date?
    public var sailingHolding: Bool
    public var heatPaused: Bool
    public var ch0jCapability: CH0JCapability
    public var ch0jActive: Bool
    public var statusNote: String
    public var lastCalibrationOutcome: CalibrationOutcome
    public var lastCalibrationEndedAt: Date?
    public var lastFiredScheduleOccurrences: [String: String]
    public var estimatedCyclesSaved: Double
    public var protectedHoursOnAC: Double
    public var savingsTrackingSince: Date?
    public var chargeControlBackend: ChargeControlBackend
    public var adapterCutoffKey: AdapterCutoffKey?
    public var chargingInhibited: Bool
    public var supportedNativeLimits: [Int]

    public init(
        daemonVersion: String = VoltGuardPaths.version,
        daemonPid: Int32 = 0,
        uptimeSeconds: Int = 0,
        configRevision: UInt64 = 0,
        telemetry: BatteryTelemetry = BatteryTelemetry(),
        config: VoltGuardConfig = VoltGuardConfig(),
        mode: OperatingMode = .holdingOnAC,
        targetBclm: Int = 77,
        lastAppliedBclm: Int? = nil,
        lastHardwareError: String? = nil,
        lastPersistenceError: String? = nil,
        lastHardwareVerifiedAt: Date? = nil,
        sailingHolding: Bool = false,
        heatPaused: Bool = false,
        ch0jCapability: CH0JCapability = .unknown,
        ch0jActive: Bool = false,
        statusNote: String = "",
        lastCalibrationOutcome: CalibrationOutcome = .none,
        lastCalibrationEndedAt: Date? = nil,
        lastFiredScheduleOccurrences: [String: String] = [:],
        estimatedCyclesSaved: Double = 0,
        protectedHoursOnAC: Double = 0,
        savingsTrackingSince: Date? = nil,
        chargeControlBackend: ChargeControlBackend = .intelBCLM,
        adapterCutoffKey: AdapterCutoffKey? = nil,
        chargingInhibited: Bool = false,
        supportedNativeLimits: [Int] = []
    ) {
        self.daemonVersion = daemonVersion
        self.daemonPid = daemonPid
        self.uptimeSeconds = uptimeSeconds
        self.configRevision = configRevision
        self.telemetry = telemetry
        self.config = config
        self.mode = mode
        self.targetBclm = targetBclm
        self.lastAppliedBclm = lastAppliedBclm
        self.lastHardwareError = lastHardwareError
        self.lastPersistenceError = lastPersistenceError
        self.lastHardwareVerifiedAt = lastHardwareVerifiedAt
        self.sailingHolding = sailingHolding
        self.heatPaused = heatPaused
        self.ch0jCapability = ch0jCapability
        self.ch0jActive = ch0jActive
        self.statusNote = statusNote
        self.lastCalibrationOutcome = lastCalibrationOutcome
        self.lastCalibrationEndedAt = lastCalibrationEndedAt
        self.lastFiredScheduleOccurrences = lastFiredScheduleOccurrences
        self.estimatedCyclesSaved = estimatedCyclesSaved
        self.protectedHoursOnAC = protectedHoursOnAC
        self.savingsTrackingSince = savingsTrackingSince
        self.chargeControlBackend = chargeControlBackend
        self.adapterCutoffKey = adapterCutoffKey
        self.chargingInhibited = chargingInhibited
        self.supportedNativeLimits = supportedNativeLimits
    }

    private enum CodingKeys: String, CodingKey {
        case daemonVersion, daemonPid, uptimeSeconds, configRevision
        case telemetry, config, mode, targetBclm, lastAppliedBclm, lastHardwareError, lastPersistenceError, lastHardwareVerifiedAt
        case sailingHolding, heatPaused, ch0jCapability, ch0jActive, statusNote
        case lastCalibrationOutcome, lastCalibrationEndedAt, lastFiredScheduleOccurrences
        case estimatedCyclesSaved, protectedHoursOnAC, savingsTrackingSince
        case chargeControlBackend, adapterCutoffKey, chargingInhibited, supportedNativeLimits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.daemonVersion = try c.decodeIfPresent(String.self, forKey: .daemonVersion) ?? VoltGuardPaths.version
        self.daemonPid = try c.decodeIfPresent(Int32.self, forKey: .daemonPid) ?? 0
        self.uptimeSeconds = try c.decodeIfPresent(Int.self, forKey: .uptimeSeconds) ?? 0
        self.configRevision = try c.decodeIfPresent(UInt64.self, forKey: .configRevision) ?? 0
        self.telemetry = try c.decodeIfPresent(BatteryTelemetry.self, forKey: .telemetry) ?? BatteryTelemetry()
        self.config = try c.decodeIfPresent(VoltGuardConfig.self, forKey: .config) ?? VoltGuardConfig()
        self.mode = try c.decodeIfPresent(OperatingMode.self, forKey: .mode) ?? .holdingOnAC
        self.targetBclm = try c.decodeIfPresent(Int.self, forKey: .targetBclm) ?? 77
        self.lastAppliedBclm = try c.decodeIfPresent(Int.self, forKey: .lastAppliedBclm)
        self.lastHardwareError = try c.decodeIfPresent(String.self, forKey: .lastHardwareError)
        self.lastPersistenceError = try c.decodeIfPresent(String.self, forKey: .lastPersistenceError)
        self.lastHardwareVerifiedAt = try c.decodeIfPresent(Date.self, forKey: .lastHardwareVerifiedAt)
        self.sailingHolding = try c.decodeIfPresent(Bool.self, forKey: .sailingHolding) ?? false
        self.heatPaused = try c.decodeIfPresent(Bool.self, forKey: .heatPaused) ?? false
        self.ch0jCapability = try c.decodeIfPresent(CH0JCapability.self, forKey: .ch0jCapability) ?? .unknown
        self.ch0jActive = try c.decodeIfPresent(Bool.self, forKey: .ch0jActive) ?? false
        self.statusNote = try c.decodeIfPresent(String.self, forKey: .statusNote) ?? ""
        self.lastCalibrationOutcome = try c.decodeIfPresent(CalibrationOutcome.self, forKey: .lastCalibrationOutcome) ?? .none
        self.lastCalibrationEndedAt = try c.decodeIfPresent(Date.self, forKey: .lastCalibrationEndedAt)
        self.lastFiredScheduleOccurrences = try c.decodeIfPresent([String: String].self, forKey: .lastFiredScheduleOccurrences) ?? [:]
        self.estimatedCyclesSaved = try c.decodeIfPresent(Double.self, forKey: .estimatedCyclesSaved) ?? 0
        self.protectedHoursOnAC = try c.decodeIfPresent(Double.self, forKey: .protectedHoursOnAC) ?? 0
        self.savingsTrackingSince = try c.decodeIfPresent(Date.self, forKey: .savingsTrackingSince)
        self.chargeControlBackend = try c.decodeIfPresent(ChargeControlBackend.self, forKey: .chargeControlBackend) ?? .intelBCLM
        self.adapterCutoffKey = try c.decodeIfPresent(AdapterCutoffKey.self, forKey: .adapterCutoffKey)
        self.chargingInhibited = try c.decodeIfPresent(Bool.self, forKey: .chargingInhibited) ?? false
        self.supportedNativeLimits = try c.decodeIfPresent([Int].self, forKey: .supportedNativeLimits) ?? []
    }
}
