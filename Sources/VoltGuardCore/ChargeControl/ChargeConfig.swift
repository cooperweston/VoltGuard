import Foundation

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
    /// bounded between `Limits.sailingMinLowerBound` (20%) and `maxSailingLowerBound(for:)`.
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
    /// `Limits.sailingMinLowerBound` (20%) in 5% increments without dead steps past the 20% floor.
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
