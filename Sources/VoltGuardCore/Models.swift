import Foundation

public enum VoltGuardPaths {
    public static let socketPath = "/var/run/voltguard.sock"
    public static let statusChangedNotification = "com.voltguard.statusChanged"
    public static let supportDir = "/Library/Application Support/VoltGuard"
    public static let configPath = "/Library/Application Support/VoltGuard/config.json"
    public static let runtimeStatePath = "/Library/Application Support/VoltGuard/runtime-state.json"
    public static let daemonLogPath = "/var/log/voltguardd.log"
    public static let version = "1.3.1"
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
        self.chargeControlBackend = try c.decodeIfPresent(ChargeControlBackend.self, forKey: .chargeControlBackend) ?? .intelBCLM
        self.adapterCutoffKey = try c.decodeIfPresent(AdapterCutoffKey.self, forKey: .adapterCutoffKey)
        self.chargingInhibited = try c.decodeIfPresent(Bool.self, forKey: .chargingInhibited) ?? false
        self.supportedNativeLimits = try c.decodeIfPresent([Int].self, forKey: .supportedNativeLimits) ?? []
    }
}
