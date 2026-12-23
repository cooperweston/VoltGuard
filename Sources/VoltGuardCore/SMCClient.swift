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
}

public final class SMCClient: SMCControlling, @unchecked Sendable {
    private static let kSMCUserClientOpen: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCWriteKey: UInt8 = 6
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let kSMCKeyNotFoundResult: UInt8 = 0x84
    private static let kSMCNotWritableResult: UInt8 = 0x85

    private enum FourCC {
        // Battery & telemetry keys (Intel + Apple Silicon)
        static let bclm: UInt32 = 0x4243_4C4D // "BCLM"
        static let bfF0: UInt32 = 0x6266_4630 // "bfF0"
        static let bfD0: UInt32 = 0x6266_4430 // "bfD0"
        static let bfE0: UInt32 = 0x6266_4530 // "bfE0"
        static let ch0b: UInt32 = 0x4348_3042 // "CH0B"
        static let ch0c: UInt32 = 0x4348_3043 // "CH0C"
        static let chte: UInt32 = 0x4348_5445 // "CHTE"
        static let ch0i: UInt32 = 0x4348_3049 // "CH0I"
        static let ch0j: UInt32 = 0x4348_304A // "CH0J"
        static let chie: UInt32 = 0x4348_4945 // "CHIE"
        static let aclc: UInt32 = 0x4143_4C43 // "ACLC"
        static let ac_w: UInt32 = 0x4143_2D57 // "AC-W"
        static let buic: UInt32 = 0x4255_4943 // "BUIC"
        static let tb0t: UInt32 = 0x5442_3054 // "TB0T"
        static let tb1t: UInt32 = 0x5442_3154 // "TB1T"
        static let tb2t: UInt32 = 0x5442_3254 // "TB2T"
        static let pstr: UInt32 = 0x5053_5452 // "PSTR"
        static let pdtr: UInt32 = 0x5044_5452 // "PDTR"
        static let ppbr: UInt32 = 0x5050_4252 // "PPBR"
        static let b0ap: UInt32 = 0x4230_4150 // "B0AP"
        static let b0ac: UInt32 = 0x4230_4143 // "B0AC"
        static let b0av: UInt32 = 0x4230_4156 // "B0AV"
        static let id0r: UInt32 = 0x4944_3052 // "ID0R"
        static let vd0r: UInt32 = 0x5644_3052 // "VD0R"
        static let bc1v: UInt32 = 0x4243_3156 // "BC1V"
        static let bc2v: UInt32 = 0x4243_3256 // "BC2V"
        static let bc3v: UInt32 = 0x4243_3356 // "BC3V"

        // Data types
        static let ui8:  UInt32 = 0x7569_3820 // "ui8 "
        static let ui16: UInt32 = 0x7569_3136 // "ui16"
        static let si16: UInt32 = 0x7369_3136 // "si16"
        static let ui32: UInt32 = 0x7569_3332 // "ui32"
        static let sp78: UInt32 = 0x7370_3738 // "sp78"
        static let flt:  UInt32 = 0x666C_7420 // "flt "
        static let hex_: UInt32 = 0x6865_785F // "hex_"
        static let flag: UInt32 = 0x666C_6167 // "flag"
    }

    private enum CachedKeyInfo {
        case found(SMCKeyData_keyInfo_t)
        case notFound
    }

    public static let keyDataStructSize: Int = MemoryLayout<SMCKeyData_t>.size

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    /// Hardware key metadata (dataSize/dataType) is immutable for a given SMC firmware;
    /// caching eliminates 50% of all AppleSMC kernel calls.
    private var keyInfoCache: [UInt32: CachedKeyInfo] = [:]

    public init() throws {
        precondition(
            MemoryLayout<SMCKeyData_t>.size == 80,
            "SMCKeyData_t size must be exactly 80 bytes, got \(MemoryLayout<SMCKeyData_t>.size)"
        )

        let matching = IOServiceMatching("AppleSMC")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            throw SMCError.serviceNotFound
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else {
            if kr == kIOReturnNotPrivileged {
                throw SMCError.notPrivileged
            }
            throw SMCError.openFailed(kr)
        }
        self.connection = conn
        self.keyInfoCache.reserveCapacity(16)
    }

    deinit {
        lock.lock()
        let conn = connection
        connection = 0
        lock.unlock()
        if conn != 0 {
            IOServiceClose(conn)
        }
    }

    // MARK: - Public Battery Control & Telemetry API

    public func readBCLM() throws -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        let (_, size, bytes) = try readKeyRawLocked(code: FourCC.bclm, keyName: "BCLM")
        guard size >= 1 else {
            throw SMCError.invalidDataSize(key: "BCLM", expected: 1, actual: size)
        }
        return bytes.0
    }

    public func writeBCLM(_ value: UInt8) throws {
        let clamped = max(UInt8(10), min(UInt8(100), value))
        var input = SMCKeyData_t()
        input.key = FourCC.bclm
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = 1
        input.keyInfo.dataType = FourCC.ui8
        input.bytes.0 = clamped

        lock.lock()
        let (kr, output, outSize) = callSMCLocked(input)
        lock.unlock()
        try Self.validateResult(key: "BCLM", kr: kr, result: output.result, outSize: outSize)
    }

    public func probeCH0J() -> CH0JCapability {
        var input = SMCKeyData_t()
        input.key = FourCC.ch0j
        input.data8 = Self.kSMCGetKeyInfo

        lock.lock()
        let (kr, output, outSize) = callSMCLocked(input)
        let validSize = (outSize == MemoryLayout<SMCKeyData_t>.size)
        if kr == kIOReturnSuccess && validSize && output.result == 0 && output.keyInfo.dataSize > 0 {
            keyInfoCache[FourCC.ch0j] = .found(output.keyInfo)
        } else if validSize && output.result == Self.kSMCKeyNotFoundResult {
            keyInfoCache[FourCC.ch0j] = .notFound
        }
        lock.unlock()

        if kr == kIOReturnNotPrivileged || kr == kIOReturnNotPermitted || (validSize && output.result == Self.kSMCNotWritableResult) {
            return .restrictedByOS
        }
        if validSize && output.result == Self.kSMCKeyNotFoundResult {
            return .notPresent
        }
        if kr == kIOReturnSuccess && validSize && output.result == 0 {
            return output.keyInfo.dataSize > 0 ? .supported : .notPresent
        }
        return .restrictedByOS
    }

    public func readCH0J() throws -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        let (_, size, bytes) = try readKeyRawLocked(code: FourCC.ch0j, keyName: "CH0J")
        guard size >= 1 else {
            throw SMCError.invalidDataSize(key: "CH0J", expected: 1, actual: size)
        }
        return bytes.0
    }

    public func writeCH0J(_ enabled: Bool) throws {
        try writeAdapterCutoff(enabled, key: .ch0j)
    }

    // MARK: - Multi-Backend Apple Silicon Detection & Control

    public func detectChargeControlBackend(powerUI: (any PowerUIControlling)?) -> (backend: ChargeControlBackend, supportedNativeLimits: [Int]) {
        lock.lock()
        let bclmUsable = isKeyReadableLocked(code: FourCC.bclm, keyName: "BCLM", minSize: 1)
        let fwUsable = !bclmUsable
            && isKeyReadableLocked(code: FourCC.bfF0, keyName: "bfF0", exactSize: 1)
            && isKeyReadableLocked(code: FourCC.bfD0, keyName: "bfD0", exactSize: 4)
            && isKeyReadableLocked(code: FourCC.bfE0, keyName: "bfE0", exactSize: 4)
        let ch0bUsable = !bclmUsable && !fwUsable
            && isKeyReadableLocked(code: FourCC.ch0b, keyName: "CH0B", minSize: 1)
            && isKeyReadableLocked(code: FourCC.ch0c, keyName: "CH0C", minSize: 1)
        let chteUsable = !bclmUsable && !fwUsable && !ch0bUsable
            && isKeyReadableLocked(code: FourCC.chte, keyName: "CHTE", exactSize: 4)
        lock.unlock()

        if bclmUsable { return (.intelBCLM, []) }
        if fwUsable { return (.appleSiliconFirmware, []) }
        if ch0bUsable { return (.appleSiliconCH0B, []) }
        if chteUsable { return (.appleSiliconCHTE, []) }

        if let pui = powerUI?.probe(), pui.supported, !pui.availableLimits.isEmpty {
            return (.appleSiliconPowerUI, pui.availableLimits)
        }
        return (.unsupported, [])
    }

    public func probeAdapterCutoff(backend: ChargeControlBackend) -> (capability: CH0JCapability, key: AdapterCutoffKey?) {
        if backend == .intelBCLM {
            let cap = probeCH0J()
            return (cap, cap == .notPresent ? nil : .ch0j)
        }

        let candidates: [(AdapterCutoffKey, UInt32)] = [
            (.ch0i, FourCC.ch0i),
            (.ch0j, FourCC.ch0j),
            (.chie, FourCC.chie),
        ]
        var restrictedKey: AdapterCutoffKey? = nil
        lock.lock()
        defer { lock.unlock() }
        for (key, code) in candidates {
            let status = probeKeyLocked(code: code, keyName: key.rawValue)
            switch status {
            case .usable(let dataSize, _, _) where dataSize >= 1:
                return (.supported, key)
            case .restrictedByOS:
                if restrictedKey == nil { restrictedKey = key }
            default:
                continue
            }
        }
        if let restrictedKey {
            return (.restrictedByOS, restrictedKey)
        }
        return (.notPresent, nil)
    }

    public func readAdapterCutoff(key: AdapterCutoffKey) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let code = Self.fourCC(for: key)
        let (_, size, bytes) = try readKeyRawLocked(code: code, keyName: key.rawValue)
        guard size >= 1 else {
            throw SMCError.invalidDataSize(key: key.rawValue, expected: 1, actual: size)
        }
        return bytes.0 != 0
    }

    public func writeAdapterCutoff(_ inhibited: Bool, key: AdapterCutoffKey) throws {
        lock.lock()
        defer { lock.unlock() }
        let code = Self.fourCC(for: key)
        let info = try getKeyInfoLocked(code: code, keyName: key.rawValue)
        guard info.dataSize >= 1 && info.dataSize <= 32 else {
            throw SMCError.invalidDataSize(key: key.rawValue, expected: 1, actual: Int(info.dataSize))
        }
        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = info.dataSize
        input.keyInfo.dataType = info.dataType
        // CHIE uses 0x08 to cut adapter power on Tahoe firmware; CH0I/CH0J use 0x01.
        input.bytes.0 = inhibited ? (key == .chie ? 0x08 : 0x01) : 0x00

        let (kr, output, outSize) = callSMCLocked(input)
        try Self.validateResult(key: key.rawValue, kr: kr, result: output.result, outSize: outSize)
    }

    public func readChargingInhibited(backend: ChargeControlBackend) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch backend {
        case .appleSiliconCH0B:
            let (_, size, bytes) = try readKeyRawLocked(code: FourCC.ch0b, keyName: "CH0B")
            guard size >= 1 else {
                throw SMCError.invalidDataSize(key: "CH0B", expected: 1, actual: size)
            }
            return bytes.0 != 0
        case .appleSiliconCHTE:
            let (_, size, bytes) = try readKeyRawLocked(code: FourCC.chte, keyName: "CHTE")
            guard size >= 4 else {
                throw SMCError.invalidDataSize(key: "CHTE", expected: 4, actual: size)
            }
            return bytes.0 != 0 || bytes.1 != 0 || bytes.2 != 0 || bytes.3 != 0
        default:
            throw SMCError.keyNotFound(backend.shortBadgeLabel)
        }
    }

    public func writeChargingInhibited(_ inhibited: Bool, backend: ChargeControlBackend) throws {
        lock.lock()
        defer { lock.unlock() }
        switch backend {
        case .appleSiliconCH0B:
            let byte: UInt8 = inhibited ? 0x02 : 0x00
            try writeSingleByteKeyLocked(code: FourCC.ch0b, keyName: "CH0B", value: byte)
            try writeSingleByteKeyLocked(code: FourCC.ch0c, keyName: "CH0C", value: byte)
        case .appleSiliconCHTE:
            let info = try getKeyInfoLocked(code: FourCC.chte, keyName: "CHTE")
            guard info.dataSize == 4 else {
                throw SMCError.invalidDataSize(key: "CHTE", expected: 4, actual: Int(info.dataSize))
            }
            var input = SMCKeyData_t()
            input.key = FourCC.chte
            input.data8 = Self.kSMCWriteKey
            input.keyInfo.dataSize = info.dataSize
            input.keyInfo.dataType = info.dataType
            input.bytes.0 = inhibited ? 0x01 : 0x00
            input.bytes.1 = 0x00
            input.bytes.2 = 0x00
            input.bytes.3 = 0x00
            let (kr, output, outSize) = callSMCLocked(input)
            try Self.validateResult(key: "CHTE", kr: kr, result: output.result, outSize: outSize)
        default:
            throw SMCError.keyNotFound(backend.shortBadgeLabel)
        }
    }

    public func readFirmwareChargeLimit() throws -> SMCFirmwareLimitState {
        lock.lock()
        defer { lock.unlock() }
        let (_, actSize, actBytes) = try readKeyRawLocked(code: FourCC.bfF0, keyName: "bfF0")
        guard actSize == 1 else {
            throw SMCError.invalidDataSize(key: "bfF0", expected: 1, actual: actSize)
        }
        let (_, upperSize, upperBytes) = try readKeyRawLocked(code: FourCC.bfD0, keyName: "bfD0")
        guard upperSize == 4 else {
            throw SMCError.invalidDataSize(key: "bfD0", expected: 4, actual: upperSize)
        }
        let (_, lowerSize, lowerBytes) = try readKeyRawLocked(code: FourCC.bfE0, keyName: "bfE0")
        guard lowerSize == 4 else {
            throw SMCError.invalidDataSize(key: "bfE0", expected: 4, actual: lowerSize)
        }
        let upperVal = try Self.decodeUInt32LE([upperBytes.0, upperBytes.1, upperBytes.2, upperBytes.3], key: "bfD0")
        let lowerVal = try Self.decodeUInt32LE([lowerBytes.0, lowerBytes.1, lowerBytes.2, lowerBytes.3], key: "bfE0")
        return SMCFirmwareLimitState(
            active: actBytes.0 == 0x02,
            lower: UInt8(clamping: lowerVal),
            upper: UInt8(clamping: upperVal)
        )
    }

    public func writeFirmwareChargeLimit(active: Bool, lower: UInt8, upper: UInt8) throws {
        lock.lock()
        defer { lock.unlock() }
        guard active else {
            try writeSingleByteKeyLocked(code: FourCC.bfF0, keyName: "bfF0", value: 0x00)
            return
        }
        guard lower >= 10 && upper <= 100 && lower < upper else {
            throw SMCError.smcFailure(key: "bfF0", kr: kIOReturnBadArgument, result: 0)
        }
        // Firmware-required write order: deactivate -> upper (LE ui32) -> lower (LE ui32) -> activate.
        try writeSingleByteKeyLocked(code: FourCC.bfF0, keyName: "bfF0", value: 0x00)
        try writeUInt32LEKeyLocked(code: FourCC.bfD0, keyName: "bfD0", value: UInt32(upper))
        try writeUInt32LEKeyLocked(code: FourCC.bfE0, keyName: "bfE0", value: UInt32(lower))
        try writeSingleByteKeyLocked(code: FourCC.bfF0, keyName: "bfF0", value: 0x02)
    }

    public func probeAllDiagnosticKeys() -> [(key: String, status: SMCKeyProbeStatus)] {
        let keys: [(String, UInt32)] = [
            ("BCLM", FourCC.bclm),
            ("bfF0", FourCC.bfF0),
            ("bfD0", FourCC.bfD0),
            ("bfE0", FourCC.bfE0),
            ("CH0B", FourCC.ch0b),
            ("CH0C", FourCC.ch0c),
            ("CHTE", FourCC.chte),
            ("CH0I", FourCC.ch0i),
            ("CH0J", FourCC.ch0j),
            ("CHIE", FourCC.chie),
            ("ACLC", FourCC.aclc),
            ("AC-W", FourCC.ac_w),
            ("BUIC", FourCC.buic),
            ("PSTR", FourCC.pstr),
            ("PDTR", FourCC.pdtr),
            ("PPBR", FourCC.ppbr),
            ("B0AP", FourCC.b0ap),
            ("B0AC", FourCC.b0ac),
            ("B0AV", FourCC.b0av),
            ("ID0R", FourCC.id0r),
            ("VD0R", FourCC.vd0r),
            ("TB0T", FourCC.tb0t),
            ("TB1T", FourCC.tb1t),
            ("TB2T", FourCC.tb2t),
            ("BC1V", FourCC.bc1v),
            ("BC2V", FourCC.bc2v),
            ("BC3V", FourCC.bc3v),
        ]
        lock.lock()
        defer { lock.unlock() }
        return keys.map { name, code in
            (key: name, status: probeKeyLocked(code: code, keyName: name))
        }
    }

    public enum CH0JResetStatus: String, Sendable, Equatable {
        case verifiedZero
        case notPresent
        case restrictedUnverified
        case failed
    }

    public struct HardwareResetResult: Sendable, Equatable {
        public var bclmApplied: Bool
        public var ch0jCleared: Bool
        public var ch0jStatus: CH0JResetStatus
        public var bclmError: String?
        public var ch0jError: String?

        public var succeeded: Bool {
            bclmApplied && ch0jCleared
        }

        public init(
            bclmApplied: Bool,
            ch0jCleared: Bool,
            ch0jStatus: CH0JResetStatus? = nil,
            bclmError: String? = nil,
            ch0jError: String? = nil
        ) {
            self.bclmApplied = bclmApplied
            self.ch0jCleared = ch0jCleared
            self.ch0jStatus = ch0jStatus ?? (ch0jCleared ? .verifiedZero : .failed)
            self.bclmError = bclmError
            self.ch0jError = ch0jError
        }
    }

    @discardableResult
    public func resetToAppleDefaults(ch0jCapability: CH0JCapability = .unknown) -> HardwareResetResult {
        resetHardwareToAppleDefaults(
            backend: .intelBCLM,
            adapterKey: .ch0j,
            ch0jCapability: ch0jCapability,
            powerUI: nil
        )
    }

    @discardableResult
    public func resetHardwareToAppleDefaults(
        backend: ChargeControlBackend,
        adapterKey: AdapterCutoffKey?,
        ch0jCapability: CH0JCapability = .unknown,
        powerUI: (any PowerUIControlling)? = nil
    ) -> HardwareResetResult {
        var ch0jCleared = false
        var ch0jStatus: CH0JResetStatus = .failed
        var ch0jError: String? = nil

        let effectiveKey = adapterKey ?? (backend == .intelBCLM ? .ch0j : nil)
        if ch0jCapability == .notPresent || effectiveKey == nil {
            ch0jCleared = true
            ch0jStatus = .notPresent
        } else if let key = effectiveKey {
            let keyName = key.rawValue
            do {
                let current = try readAdapterCutoff(key: key)
                if !current {
                    ch0jCleared = true
                    ch0jStatus = .verifiedZero
                } else {
                    // Hardware is actively holding adapter cutoff != 0: MUST write 0 and verify readback.
                    do {
                        try writeAdapterCutoff(false, key: key)
                        let readback = try readAdapterCutoff(key: key)
                        if !readback {
                            ch0jCleared = true
                            ch0jStatus = .verifiedZero
                        } else {
                            ch0jCleared = false
                            ch0jStatus = .failed
                            ch0jError = "\(keyName) readback after reset remained active (expected 0)"
                        }
                    } catch {
                        ch0jCleared = false
                        ch0jStatus = .failed
                        ch0jError = "\(keyName) is active and could not be cleared: \(error.localizedDescription)"
                    }
                }
            } catch SMCError.keyNotFound {
                ch0jCleared = true
                ch0jStatus = .notPresent
            } catch let readErr {
                // Initial read failed (restricted or transient error): attempt bounded clear + readback.
                do {
                    try writeAdapterCutoff(false, key: key)
                    let readback = try readAdapterCutoff(key: key)
                    if !readback {
                        ch0jCleared = true
                        ch0jStatus = .verifiedZero
                    } else {
                        ch0jCleared = false
                        ch0jStatus = .failed
                        ch0jError = "\(keyName) readback after reset remained active (expected 0)"
                    }
                } catch SMCError.keyNotFound {
                    ch0jCleared = true
                    ch0jStatus = .notPresent
                } catch SMCError.notPrivileged {
                    if ch0jCapability == .supported {
                        ch0jCleared = false
                        ch0jStatus = .failed
                        ch0jError = SMCError.notPrivileged.localizedDescription
                    } else {
                        // macOS blocks both reading and writing this cutoff key on this host; report unverified explicitly.
                        ch0jCleared = true
                        ch0jStatus = .restrictedUnverified
                    }
                } catch {
                    ch0jCleared = false
                    ch0jStatus = .failed
                    ch0jError = "\(keyName) read failed (\(readErr.localizedDescription)); clear failed (\(error.localizedDescription))"
                }
            }
        }

        var chargeResetApplied = false
        var chargeResetError: String? = nil
        switch backend {
        case .intelBCLM:
            do {
                try writeBCLM(100)
                let readback = try readBCLM()
                if readback == 100 {
                    chargeResetApplied = true
                } else {
                    chargeResetError = "BCLM readback after reset was \(readback)% (expected 100%)"
                }
            } catch {
                chargeResetError = error.localizedDescription
            }
        case .appleSiliconFirmware:
            do {
                try writeFirmwareChargeLimit(active: false, lower: 95, upper: 100)
                let readback = try readFirmwareChargeLimit()
                if !readback.active {
                    chargeResetApplied = true
                } else {
                    chargeResetError = "Firmware limit bfF0 remained active after reset"
                }
            } catch {
                chargeResetError = error.localizedDescription
            }
        case .appleSiliconCH0B, .appleSiliconCHTE:
            do {
                try writeChargingInhibited(false, backend: backend)
                let readback = try readChargingInhibited(backend: backend)
                if !readback {
                    chargeResetApplied = true
                } else {
                    chargeResetError = "\(backend.shortBadgeLabel) remained inhibited after reset"
                }
            } catch {
                chargeResetError = error.localizedDescription
            }
        case .appleSiliconPowerUI:
            guard let powerUI else {
                chargeResetError = "PowerUI client unavailable during reset"
                break
            }
            do {
                try powerUI.disable()
                let state = try powerUI.getLimit()
                if !state.enabled {
                    chargeResetApplied = true
                } else {
                    chargeResetError = "PowerUI native limit remained enabled after reset"
                }
            } catch {
                chargeResetError = error.localizedDescription
            }
        case .unsupported:
            chargeResetApplied = true
        }

        return HardwareResetResult(
            bclmApplied: chargeResetApplied,
            ch0jCleared: ch0jCleared,
            ch0jStatus: ch0jStatus,
            bclmError: chargeResetError,
            ch0jError: ch0jError
        )
    }

    public func readThermistors() -> [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        return readThermistorsLocked()
    }

    public func readPowerMetrics() -> (systemW: Double?, adapterW: Double?, batteryW: Double?) {
        lock.lock()
        defer { lock.unlock() }
        return readPowerMetricsLocked()
    }

    public func readCellVoltages() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return readCellVoltagesLocked()
    }

    /// Reads any subset of SMC telemetry keys under a single lock acquisition with cached key info.
    public func readTelemetrySnapshot(
        includePower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot {
        readTelemetrySnapshot(
            includeSystemPower: includePower,
            includeAdapterPower: includePower,
            includeBatteryPower: includePower,
            includeThermistors: includeThermistors,
            includeCells: includeCells,
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J
        )
    }

    public func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }

        var snap = SMCTelemetrySnapshot()
        if includeSystemPower {
            snap.systemW = (try? readFloatValueLocked(code: FourCC.pstr, keyName: "PSTR")).flatMap { $0.isFinite ? $0 : nil }
        }
        if includeAdapterPower {
            snap.adapterW = readAdapterPowerWattsLocked()
        }
        if includeBatteryPower {
            // On MacBookPro16,1 B0AP is negative when charging and positive when discharging.
            // Negate so returned batteryW is positive when charging and negative when discharging.
            snap.batteryW = (try? readFloatValueLocked(code: FourCC.b0ap, keyName: "B0AP")).flatMap { raw in
                guard raw.isFinite else { return nil }
                let negated = -raw
                return negated == 0.0 ? 0.0 : negated
            }
        }
        if includeThermistors {
            snap.thermistors = readThermistorsLocked()
        }
        if includeCells {
            snap.cellVoltages = readCellVoltagesLocked()
        }
        if includeBCLM, let (_, size, bytes) = try? readKeyRawLocked(code: FourCC.bclm, keyName: "BCLM"), size >= 1 {
            snap.bclm = Int(bytes.0)
        }
        if includeCH0J, let (_, size, bytes) = try? readKeyRawLocked(code: FourCC.ch0j, keyName: "CH0J"), size >= 1 {
            snap.ch0j = Int(bytes.0)
        }
        return snap
    }

    // MARK: - Locked Batch Helpers

    private func readThermistorsLocked() -> [String: Double] {
        var temps: [String: Double] = Dictionary(minimumCapacity: 3)
        if let v = try? readTemperatureLocked(code: FourCC.tb0t, keyName: "TB0T"), v.isFinite, v >= 0.0, v <= 110.0 {
            temps["TB0T"] = v
        }
        if let v = try? readTemperatureLocked(code: FourCC.tb1t, keyName: "TB1T"), v.isFinite, v >= 0.0, v <= 110.0 {
            temps["TB1T"] = v
        }
        if let v = try? readTemperatureLocked(code: FourCC.tb2t, keyName: "TB2T"), v.isFinite, v >= 0.0, v <= 110.0 {
            temps["TB2T"] = v
        }
        return temps
    }

    private func readPowerMetricsLocked() -> (systemW: Double?, adapterW: Double?, batteryW: Double?) {
        let systemW = (try? readFloatValueLocked(code: FourCC.pstr, keyName: "PSTR")).flatMap { $0.isFinite ? $0 : nil }
        let adapterW = readAdapterPowerWattsLocked()
        // On MacBookPro16,1 B0AP is negative when charging and positive when discharging.
        // Negate so returned batteryW is positive when charging and negative when discharging.
        let batteryW: Double? = (try? readFloatValueLocked(code: FourCC.b0ap, keyName: "B0AP")).flatMap { raw in
            guard raw.isFinite else { return nil }
            let negated = -raw
            return negated == 0.0 ? 0.0 : negated
        }
        return (systemW: systemW, adapterW: adapterW, batteryW: batteryW)
    }

    private func readAdapterPowerWattsLocked() -> Double? {
        if let pdtr = (try? readFloatValueLocked(code: FourCC.pdtr, keyName: "PDTR")).flatMap({ $0.isFinite ? $0 : nil }) {
            return pdtr
        }
        // Fallback for Apple Silicon Macs missing PowerTelemetryData / PDTR (e.g., M4 Pro on macOS 15).
        if let v = try? readFloatValueLocked(code: FourCC.vd0r, keyName: "VD0R"),
           let i = try? readFloatValueLocked(code: FourCC.id0r, keyName: "ID0R"),
           v.isFinite, i.isFinite, v >= 0, i >= 0 {
            return v * i
        }
        return nil
    }

    private func readCellVoltagesLocked() -> [Int] {
        var voltages: [Int] = []
        voltages.reserveCapacity(3)
        if let mv = try? readUInt16Locked(code: FourCC.bc1v, keyName: "BC1V"), mv > 0 {
            voltages.append(Int(mv))
        }
        if let mv = try? readUInt16Locked(code: FourCC.bc2v, keyName: "BC2V"), mv > 0 {
            voltages.append(Int(mv))
        }
        if let mv = try? readUInt16Locked(code: FourCC.bc3v, keyName: "BC3V"), mv > 0 {
            voltages.append(Int(mv))
        }
        return voltages
    }

    // MARK: - Low-Level SMC Helpers (caller holds lock)

    @inline(__always)
    private func callSMCLocked(_ input: SMCKeyData_t) -> (kern_return_t, SMCKeyData_t, Int) {
        guard connection != 0 else {
            return (kIOReturnNotOpen, SMCKeyData_t(), 0)
        }

        var inStruct = input
        var outStruct = SMCKeyData_t()
        var outSize = MemoryLayout<SMCKeyData_t>.size

        let kr = IOConnectCallStructMethod(
            connection,
            Self.kSMCUserClientOpen,
            &inStruct,
            MemoryLayout<SMCKeyData_t>.size,
            &outStruct,
            &outSize
        )
        return (kr, outStruct, outSize)
    }

    private func getKeyInfoLocked(code: UInt32, keyName: String) throws -> SMCKeyData_keyInfo_t {
        if let cached = keyInfoCache[code] {
            switch cached {
            case .found(let info):
                return info
            case .notFound:
                throw SMCError.keyNotFound(keyName)
            }
        }

        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.kSMCGetKeyInfo

        let (kr, output, outSize) = callSMCLocked(input)
        if outSize == MemoryLayout<SMCKeyData_t>.size && output.result == Self.kSMCKeyNotFoundResult {
            keyInfoCache[code] = .notFound
            throw SMCError.keyNotFound(keyName)
        }
        try Self.validateResult(key: keyName, kr: kr, result: output.result, outSize: outSize)
        guard output.keyInfo.dataSize > 0 else {
            // macOS 27 Beta 4+ exposes zero-size placeholders for gated legacy keys; never cache as usable.
            throw SMCError.invalidDataSize(key: keyName, expected: 1, actual: 0)
        }
        keyInfoCache[code] = .found(output.keyInfo)
        return output.keyInfo
    }

    private func isKeyReadableLocked(code: UInt32, keyName: String, minSize: Int = 1, exactSize: Int? = nil) -> Bool {
        guard case .usable(let dataSize, _, _) = probeKeyLocked(code: code, keyName: keyName) else {
            return false
        }
        if let exactSize {
            return dataSize == exactSize
        }
        return dataSize >= minSize
    }

    private func probeKeyLocked(code: UInt32, keyName: String) -> SMCKeyProbeStatus {
        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.kSMCGetKeyInfo
        let (kr, output, outSize) = callSMCLocked(input)
        let validSize = (outSize == MemoryLayout<SMCKeyData_t>.size)
        if kr == kIOReturnNotPrivileged || kr == kIOReturnNotPermitted || (validSize && output.result == Self.kSMCNotWritableResult) {
            return .restrictedByOS
        }
        if validSize && output.result == Self.kSMCKeyNotFoundResult {
            keyInfoCache[code] = .notFound
            return .notPresent
        }
        guard kr == kIOReturnSuccess && validSize && output.result == 0 else {
            return .error(String(format: "GetKeyInfo failed (kr=0x%08x, result=0x%02x)", kr, output.result))
        }
        let size = Int(output.keyInfo.dataSize)
        let typeStr = Self.fourCharString(output.keyInfo.dataType)
        guard size > 0 else {
            return .zeroSizePlaceholder(dataType: typeStr)
        }
        guard size <= 32 else {
            return .error("Unexpected dataSize \(size)")
        }
        keyInfoCache[code] = .found(output.keyInfo)

        var readInput = SMCKeyData_t()
        readInput.key = code
        readInput.keyInfo.dataSize = output.keyInfo.dataSize
        readInput.data8 = Self.kSMCReadKey
        let (rkr, rout, rsize) = callSMCLocked(readInput)
        let rValidSize = (rsize == MemoryLayout<SMCKeyData_t>.size)
        if rkr == kIOReturnNotPrivileged || rkr == kIOReturnNotPermitted || (rValidSize && rout.result == Self.kSMCNotWritableResult) {
            return .restrictedByOS
        }
        guard rkr == kIOReturnSuccess && rValidSize && rout.result == 0 else {
            return .error(String(format: "ReadKey failed (kr=0x%08x, result=0x%02x)", rkr, rout.result))
        }
        let bytes = withUnsafeBytes(of: rout.bytes) { raw in
            Array(raw.prefix(size))
        }
        return .usable(dataSize: size, dataType: typeStr, rawBytes: bytes)
    }

    private func writeSingleByteKeyLocked(code: UInt32, keyName: String, value: UInt8) throws {
        let info = try getKeyInfoLocked(code: code, keyName: keyName)
        guard info.dataSize >= 1 && info.dataSize <= 32 else {
            throw SMCError.invalidDataSize(key: keyName, expected: 1, actual: Int(info.dataSize))
        }
        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = info.dataSize
        input.keyInfo.dataType = info.dataType
        input.bytes.0 = value
        let (kr, output, outSize) = callSMCLocked(input)
        try Self.validateResult(key: keyName, kr: kr, result: output.result, outSize: outSize)
    }

    private func writeUInt32LEKeyLocked(code: UInt32, keyName: String, value: UInt32) throws {
        let info = try getKeyInfoLocked(code: code, keyName: keyName)
        guard info.dataSize == 4 else {
            throw SMCError.invalidDataSize(key: keyName, expected: 4, actual: Int(info.dataSize))
        }
        let encoded = Self.encodeUInt32LE(value)
        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = info.dataSize
        input.keyInfo.dataType = info.dataType
        input.bytes.0 = encoded.0
        input.bytes.1 = encoded.1
        input.bytes.2 = encoded.2
        input.bytes.3 = encoded.3
        let (kr, output, outSize) = callSMCLocked(input)
        try Self.validateResult(key: keyName, kr: kr, result: output.result, outSize: outSize)
    }

    private static func fourCC(for key: AdapterCutoffKey) -> UInt32 {
        switch key {
        case .ch0j: return FourCC.ch0j
        case .ch0i: return FourCC.ch0i
        case .chie: return FourCC.chie
        }
    }

    private func readKeyRawLocked(
        code: UInt32,
        keyName: String
    ) throws -> (dataType: UInt32, size: Int, bytes: SMCBytes_t) {
        let info = try getKeyInfoLocked(code: code, keyName: keyName)
        let size = Int(info.dataSize)
        guard size > 0 && size <= 32 else {
            throw SMCError.invalidDataSize(key: keyName, expected: 1, actual: size)
        }

        var input = SMCKeyData_t()
        input.key = code
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.kSMCReadKey

        let (kr, output, outSize) = callSMCLocked(input)
        try Self.validateResult(key: keyName, kr: kr, result: output.result, outSize: outSize)
        return (dataType: info.dataType, size: size, bytes: output.bytes)
    }

    private func readTemperatureLocked(code: UInt32, keyName: String) throws -> Double {
        let (dataType, size, bytes) = try readKeyRawLocked(code: code, keyName: keyName)
        switch dataType {
        case FourCC.sp78:
            guard size >= 2 else { throw SMCError.invalidDataSize(key: keyName, expected: 2, actual: size) }
            let raw = (UInt16(bytes.0) << 8) | UInt16(bytes.1)
            return Double(Int16(bitPattern: raw)) / 256.0
        case FourCC.flt:
            guard size >= 4 else { throw SMCError.invalidDataSize(key: keyName, expected: 4, actual: size) }
            let bits = UInt32(bytes.0)
                | (UInt32(bytes.1) << 8)
                | (UInt32(bytes.2) << 16)
                | (UInt32(bytes.3) << 24)
            return Double(Float(bitPattern: bits))
        default:
            if size == 2 {
                let raw = (UInt16(bytes.0) << 8) | UInt16(bytes.1)
                return Double(Int16(bitPattern: raw)) / 256.0
            }
            throw SMCError.invalidDataType(key: keyName, type: Self.fourCharString(dataType))
        }
    }

    private func readFloatValueLocked(code: UInt32, keyName: String) throws -> Double {
        let (dataType, size, bytes) = try readKeyRawLocked(code: code, keyName: keyName)
        switch dataType {
        case FourCC.flt:
            guard size >= 4 else { throw SMCError.invalidDataSize(key: keyName, expected: 4, actual: size) }
            let bits = UInt32(bytes.0)
                | (UInt32(bytes.1) << 8)
                | (UInt32(bytes.2) << 16)
                | (UInt32(bytes.3) << 24)
            return Double(Float(bitPattern: bits))
        case FourCC.sp78:
            guard size >= 2 else { throw SMCError.invalidDataSize(key: keyName, expected: 2, actual: size) }
            let raw = (UInt16(bytes.0) << 8) | UInt16(bytes.1)
            return Double(Int16(bitPattern: raw)) / 256.0
        case FourCC.si16:
            guard size >= 2 else { throw SMCError.invalidDataSize(key: keyName, expected: 2, actual: size) }
            let raw = (UInt16(bytes.0) << 8) | UInt16(bytes.1)
            return Double(Int16(bitPattern: raw))
        case FourCC.ui16:
            guard size >= 2 else { throw SMCError.invalidDataSize(key: keyName, expected: 2, actual: size) }
            return Double((UInt16(bytes.0) << 8) | UInt16(bytes.1))
        case FourCC.ui32:
            guard size >= 4 else { throw SMCError.invalidDataSize(key: keyName, expected: 4, actual: size) }
            let val = (UInt32(bytes.0) << 24)
                | (UInt32(bytes.1) << 16)
                | (UInt32(bytes.2) << 8)
                | UInt32(bytes.3)
            return Double(val)
        default:
            if size == 4 {
                let bits = UInt32(bytes.0)
                    | (UInt32(bytes.1) << 8)
                    | (UInt32(bytes.2) << 16)
                    | (UInt32(bytes.3) << 24)
                return Double(Float(bitPattern: bits))
            }
            throw SMCError.invalidDataType(key: keyName, type: Self.fourCharString(dataType))
        }
    }

    private func readUInt16Locked(code: UInt32, keyName: String) throws -> UInt16 {
        let (_, size, bytes) = try readKeyRawLocked(code: code, keyName: keyName)
        guard size >= 2 else {
            throw SMCError.invalidDataSize(key: keyName, expected: 2, actual: size)
        }
        return (UInt16(bytes.0) << 8) | UInt16(bytes.1)
    }

    // MARK: - Encoding & Decoding

    internal static func fourCharCode(_ string: String) throws -> UInt32 {
        let utf8 = string.utf8
        guard utf8.count == 4 else {
            throw SMCError.invalidKey(string)
        }
        var result: UInt32 = 0
        for byte in utf8 {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    internal static func fourCharString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    internal static func decodeUInt16BE(_ bytes: [UInt8], key: String = "") throws -> UInt16 {
        guard bytes.count >= 2 else {
            throw SMCError.invalidDataSize(key: key, expected: 2, actual: bytes.count)
        }
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    internal static func decodeInt16BE(_ bytes: [UInt8], key: String = "") throws -> Int16 {
        let raw = try decodeUInt16BE(bytes, key: key)
        return Int16(bitPattern: raw)
    }

    internal static func decodeUInt32BE(_ bytes: [UInt8], key: String = "") throws -> UInt32 {
        guard bytes.count >= 4 else {
            throw SMCError.invalidDataSize(key: key, expected: 4, actual: bytes.count)
        }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    internal static func decodeUInt32LE(_ bytes: [UInt8], key: String = "") throws -> UInt32 {
        guard bytes.count >= 4 else {
            throw SMCError.invalidDataSize(key: key, expected: 4, actual: bytes.count)
        }
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
    }

    internal static func encodeUInt32LE(_ value: UInt32) -> (UInt8, UInt8, UInt8, UInt8) {
        (
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        )
    }

    internal static func decodeSP78(_ bytes: [UInt8], key: String = "") throws -> Double {
        let signed = try decodeInt16BE(bytes, key: key)
        return Double(signed) / 256.0
    }

    internal static func decodeFloatLE(_ bytes: [UInt8], key: String = "") throws -> Double {
        guard bytes.count >= 4 else {
            throw SMCError.invalidDataSize(key: key, expected: 4, actual: bytes.count)
        }
        let bits = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        return Double(Float(bitPattern: bits))
    }

    internal static func validateResult(key: String, kr: kern_return_t, result: UInt8, outSize: Int? = nil) throws {
        if kr == kIOReturnNotPrivileged || kr == kIOReturnNotPermitted {
            throw SMCError.notPrivileged
        }
        guard kr == kIOReturnSuccess else {
            throw SMCError.smcFailure(key: key, kr: kr, result: result)
        }
        if let outSize, outSize != MemoryLayout<SMCKeyData_t>.size {
            throw SMCError.invalidDataSize(key: key, expected: MemoryLayout<SMCKeyData_t>.size, actual: outSize)
        }
        if result == Self.kSMCNotWritableResult {
            throw SMCError.notPrivileged
        }
        if result == Self.kSMCKeyNotFoundResult {
            throw SMCError.keyNotFound(key)
        }
        guard result == 0 else {
            throw SMCError.smcFailure(key: key, kr: kr, result: result)
        }
    }
}
