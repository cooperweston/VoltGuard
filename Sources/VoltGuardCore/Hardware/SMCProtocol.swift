import Foundation
import IOKit

public enum SMCError: Error, LocalizedError, Sendable {
    case serviceNotFound
    case openFailed(kern_return_t)
    case notPrivileged
    case keyNotFound(String)
    case smcFailure(key: String, kr: kern_return_t, result: UInt8)
    case invalidKey(String)
    case invalidDataSize(key: String, expected: Int, actual: Int)
    case invalidDataType(key: String, type: String)
    case inconsistentDualKey(key1: String, value1: UInt8, key2: String, value2: UInt8)

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "AppleSMC IOKit service not found"
        case .openFailed(let kr):
            return String(format: "Failed to open AppleSMC connection (0x%08x)", kr)
        case .notPrivileged:
            return "AppleSMC access denied (root privileges or entitlement required)"
        case .keyNotFound(let key):
            return "SMC key '\(key)' not found on this Mac"
        case .smcFailure(let key, let kr, let result):
            return String(format: "SMC call for '%@' failed (kr=0x%08x, result=0x%02x)", key, kr, result)
        case .invalidKey(let key):
            return "Invalid 4-character SMC key: '\(key)'"
        case .invalidDataSize(let key, let expected, let actual):
            return "Unexpected SMC data size for '\(key)': expected \(expected), got \(actual)"
        case .invalidDataType(let key, let type):
            return "Unsupported SMC data type '\(type)' for key '\(key)'"
        case .inconsistentDualKey(let key1, let value1, let key2, let value2):
            return String(format: "Inconsistent SMC dual-key state: %@=0x%02x, %@=0x%02x", key1, value1, key2, value2)
        }
    }
}

// MARK: - Exact 80-byte AppleSMC Struct Layout (x86_64 macOS)

internal typealias SMCBytes_t = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

internal struct SMCKeyData_vers_t: Sendable {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

internal struct SMCKeyData_pLimitData_t: Sendable {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

internal struct SMCKeyData_keyInfo_t: Sendable {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var _pad0: UInt8 = 0
    var _pad1: UInt8 = 0
    var _pad2: UInt8 = 0
}

internal struct SMCKeyData_t: Sendable {
    var key: UInt32 = 0
    var vers: SMCKeyData_vers_t = SMCKeyData_vers_t()
    var pLimitData: SMCKeyData_pLimitData_t = SMCKeyData_pLimitData_t()
    var keyInfo: SMCKeyData_keyInfo_t = SMCKeyData_keyInfo_t()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )
}

public struct SMCTelemetrySnapshot: Sendable {
    public var systemW: Double?
    public var adapterW: Double?
    public var batteryW: Double?
    public var thermistors: [String: Double]
    public var cellVoltages: [Int]
    public var bclm: Int?
    public var ch0j: Int?

    public init(
        systemW: Double? = nil,
        adapterW: Double? = nil,
        batteryW: Double? = nil,
        thermistors: [String: Double] = [:],
        cellVoltages: [Int] = [],
        bclm: Int? = nil,
        ch0j: Int? = nil
    ) {
        self.systemW = systemW
        self.adapterW = adapterW
        self.batteryW = batteryW
        self.thermistors = thermistors
        self.cellVoltages = cellVoltages
        self.bclm = bclm
        self.ch0j = ch0j
    }
}

public struct SMCFirmwareLimitState: Sendable, Equatable {
    public var active: Bool
    public var lower: UInt8
    public var upper: UInt8

    public init(active: Bool, lower: UInt8, upper: UInt8) {
        self.active = active
        self.lower = lower
        self.upper = upper
    }
}

public enum SMCKeyProbeStatus: Sendable, Equatable {
    case usable(dataSize: Int, dataType: String, rawBytes: [UInt8])
    case zeroSizePlaceholder(dataType: String)
    case restrictedByOS
    case notPresent
    case error(String)
}

public protocol SMCControlling: AnyObject, Sendable {
    func readBCLM() throws -> UInt8
    func writeBCLM(_ value: UInt8) throws
    func probeCH0J() -> CH0JCapability
    func readCH0J() throws -> UInt8
    func writeCH0J(_ enabled: Bool) throws
    func detectChargeControlBackend(powerUI: (any PowerUIControlling)?) -> (backend: ChargeControlBackend, supportedNativeLimits: [Int])
    func probeAdapterCutoff(backend: ChargeControlBackend) -> (capability: CH0JCapability, key: AdapterCutoffKey?)
    func readAdapterCutoff(key: AdapterCutoffKey) throws -> Bool
    func writeAdapterCutoff(_ inhibited: Bool, key: AdapterCutoffKey) throws
    func readChargingInhibited(backend: ChargeControlBackend) throws -> Bool
    func writeChargingInhibited(_ inhibited: Bool, backend: ChargeControlBackend) throws
    func readFirmwareChargeLimit() throws -> SMCFirmwareLimitState
    func writeFirmwareChargeLimit(active: Bool, lower: UInt8, upper: UInt8) throws
    @discardableResult
    func resetToAppleDefaults(ch0jCapability: CH0JCapability) -> SMCClient.HardwareResetResult
    @discardableResult
    func resetHardwareToAppleDefaults(
        backend: ChargeControlBackend,
        adapterKey: AdapterCutoffKey?,
        ch0jCapability: CH0JCapability,
        powerUI: (any PowerUIControlling)?
    ) -> SMCClient.HardwareResetResult
    func probeAllDiagnosticKeys() -> [(key: String, status: SMCKeyProbeStatus)]
    func readThermistors() -> [String: Double]
    func readPowerMetrics() -> (systemW: Double?, adapterW: Double?, batteryW: Double?)
    func readCellVoltages() -> [Int]
    func readTelemetrySnapshot(
        includePower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot
    func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot
    func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> SMCTelemetrySnapshot
}

public extension SMCControlling {
    func detectChargeControlBackend(powerUI: (any PowerUIControlling)?) -> (backend: ChargeControlBackend, supportedNativeLimits: [Int]) {
        if (try? readBCLM()) != nil {
            return (.intelBCLM, [])
        }
        if let pui = powerUI?.probe(), pui.supported, !pui.availableLimits.isEmpty {
            return (.appleSiliconPowerUI, pui.availableLimits)
        }
        return (.unsupported, [])
    }

    func probeAdapterCutoff(backend: ChargeControlBackend) -> (capability: CH0JCapability, key: AdapterCutoffKey?) {
        if backend == .intelBCLM {
            let cap = probeCH0J()
            return (cap, cap == .notPresent ? nil : .ch0j)
        }
        return (.notPresent, nil)
    }

    func readAdapterCutoff(key: AdapterCutoffKey) throws -> Bool {
        if key == .ch0j {
            return try readCH0J() != 0
        }
        throw SMCError.keyNotFound(key.rawValue)
    }

    func writeAdapterCutoff(_ inhibited: Bool, key: AdapterCutoffKey) throws {
        if key == .ch0j {
            try writeCH0J(inhibited)
            return
        }
        throw SMCError.keyNotFound(key.rawValue)
    }

    func readChargingInhibited(backend: ChargeControlBackend) throws -> Bool {
        throw SMCError.keyNotFound(backend.shortBadgeLabel)
    }

    func writeChargingInhibited(_ inhibited: Bool, backend: ChargeControlBackend) throws {
        throw SMCError.keyNotFound(backend.shortBadgeLabel)
    }

    func readFirmwareChargeLimit() throws -> SMCFirmwareLimitState {
        throw SMCError.keyNotFound("bfF0")
    }

    func writeFirmwareChargeLimit(active: Bool, lower: UInt8, upper: UInt8) throws {
        throw SMCError.keyNotFound("bfF0")
    }

    @discardableResult
    func resetHardwareToAppleDefaults(
        backend: ChargeControlBackend,
        adapterKey: AdapterCutoffKey?,
        ch0jCapability: CH0JCapability,
        powerUI: (any PowerUIControlling)?
    ) -> SMCClient.HardwareResetResult {
        resetToAppleDefaults(ch0jCapability: ch0jCapability)
    }

    func probeAllDiagnosticKeys() -> [(key: String, status: SMCKeyProbeStatus)] {
        []
    }

    func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot {
        readTelemetrySnapshot(
            includePower: includeSystemPower || includeAdapterPower || includeBatteryPower,
            includeThermistors: includeThermistors,
            includeCells: includeCells,
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J
        )
    }

    func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> SMCTelemetrySnapshot {
        readTelemetrySnapshot(
            includeSystemPower: includeSystemPower,
            includeAdapterPower: includeAdapterPower,
            includeBatteryPower: includeBatteryPower,
            includeThermistors: includeThermistors,
            includeCells: includeCells,
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J
        )
    }
}
