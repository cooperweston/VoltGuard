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

public final class SMCClient: @unchecked Sendable {
    private static let kSMCUserClientOpen: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCWriteKey: UInt8 = 6
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let kSMCKeyNotFoundResult: UInt8 = 0x84

    public static let keyDataStructSize: Int = MemoryLayout<SMCKeyData_t>.size

    private let lock = NSLock()
    private var connection: io_connect_t = 0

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
        let (_, bytes) = try readKeyBytes("BCLM")
        guard bytes.count >= 1 else {
            throw SMCError.invalidDataSize(key: "BCLM", expected: 1, actual: bytes.count)
        }
        return bytes[0]
    }

    public func writeBCLM(_ value: UInt8) throws {
        let clamped = max(UInt8(10), min(UInt8(100), value))
        var input = SMCKeyData_t()
        input.key = try Self.fourCharCode("BCLM")
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = 1
        input.keyInfo.dataType = try Self.fourCharCode("ui8 ")
        input.bytes.0 = clamped

        let (kr, output) = callSMC(input)
        try Self.validateResult(key: "BCLM", kr: kr, result: output.result)
    }

    public func probeCH0J() -> CH0JCapability {
        guard let keyCode = try? Self.fourCharCode("CH0J") else {
            return .notPresent
        }
        var input = SMCKeyData_t()
        input.key = keyCode
        input.data8 = Self.kSMCGetKeyInfo

        let (kr, output) = callSMC(input)
        if kr == kIOReturnNotPrivileged {
            return .restrictedByOS
        }
        if output.result == Self.kSMCKeyNotFoundResult {
            return .notPresent
        }
        if kr == kIOReturnSuccess && output.result == 0 {
            return .supported
        }
        return .restrictedByOS
    }

    public func readCH0J() throws -> UInt8 {
        let (_, bytes) = try readKeyBytes("CH0J")
        guard bytes.count >= 1 else {
            throw SMCError.invalidDataSize(key: "CH0J", expected: 1, actual: bytes.count)
        }
        return bytes[0]
    }

    public func writeCH0J(_ enabled: Bool) throws {
        let info = try getKeyInfo("CH0J")
        guard info.dataSize >= 1 && info.dataSize <= 32 else {
            throw SMCError.invalidDataSize(key: "CH0J", expected: 1, actual: Int(info.dataSize))
        }

        var input = SMCKeyData_t()
        input.key = try Self.fourCharCode("CH0J")
        input.data8 = Self.kSMCWriteKey
        input.keyInfo.dataSize = info.dataSize
        input.keyInfo.dataType = info.dataType
        input.bytes.0 = enabled ? 1 : 0

        let (kr, output) = callSMC(input)
        try Self.validateResult(key: "CH0J", kr: kr, result: output.result)
    }

    public func resetToAppleDefaults() {
        try? writeCH0J(false)
        try? writeBCLM(100)
    }

    public func readThermistors() -> [String: Double] {
        var temps: [String: Double] = [:]
        for key in ["TB0T", "TB1T", "TB2T"] {
            if let value = try? readTemperature(key), value.isFinite, value >= 0.0, value <= 110.0 {
                temps[key] = value
            }
        }
        return temps
    }

    public func readPowerMetrics() -> (systemW: Double?, adapterW: Double?, batteryW: Double?) {
        let systemW = (try? readFloatValue("PSTR")).flatMap { $0.isFinite ? $0 : nil }
        let adapterW = (try? readFloatValue("PDTR")).flatMap { $0.isFinite ? $0 : nil }
        // On MacBookPro16,1 B0AP is negative when charging and positive when discharging.
        // Negate so returned batteryW is positive when charging and negative when discharging.
        let batteryW: Double? = (try? readFloatValue("B0AP")).flatMap { raw in
            guard raw.isFinite else { return nil }
            let negated = -raw
            return negated == 0.0 ? 0.0 : negated
        }
        return (systemW: systemW, adapterW: adapterW, batteryW: batteryW)
    }

    public func readCellVoltages() -> [Int] {
        var voltages: [Int] = []
        for key in ["BC1V", "BC2V", "BC3V"] {
            if let mv = try? readUInt16(key), mv > 0 {
                voltages.append(Int(mv))
            }
        }
        return voltages
    }

    // MARK: - Low-Level SMC Helpers

    private func callSMC(_ input: SMCKeyData_t) -> (kern_return_t, SMCKeyData_t) {
        lock.lock()
        defer { lock.unlock() }

        guard connection != 0 else {
            return (kIOReturnNotOpen, SMCKeyData_t())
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
        return (kr, outStruct)
    }

    private func getKeyInfo(_ key: String) throws -> SMCKeyData_keyInfo_t {
        var input = SMCKeyData_t()
        input.key = try Self.fourCharCode(key)
        input.data8 = Self.kSMCGetKeyInfo

        let (kr, output) = callSMC(input)
        try Self.validateResult(key: key, kr: kr, result: output.result)
        return output.keyInfo
    }

    private func readKeyBytes(_ key: String) throws -> (dataType: UInt32, bytes: [UInt8]) {
        let info = try getKeyInfo(key)
        let size = Int(info.dataSize)
        guard size > 0 && size <= 32 else {
            throw SMCError.invalidDataSize(key: key, expected: 1, actual: size)
        }

        var input = SMCKeyData_t()
        input.key = try Self.fourCharCode(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.kSMCReadKey

        let (kr, output) = callSMC(input)
        try Self.validateResult(key: key, kr: kr, result: output.result)

        let rawBytes = Self.extractBytes(output.bytes, count: size)
        return (dataType: info.dataType, bytes: rawBytes)
    }

    private func readTemperature(_ key: String) throws -> Double {
        let (dataType, bytes) = try readKeyBytes(key)
        let typeStr = Self.fourCharString(dataType)
        switch typeStr {
        case "sp78":
            return try Self.decodeSP78(bytes, key: key)
        case "flt ":
            return try Self.decodeFloatLE(bytes, key: key)
        default:
            if bytes.count == 2 {
                return try Self.decodeSP78(bytes, key: key)
            }
            throw SMCError.invalidDataType(key: key, type: typeStr)
        }
    }

    private func readFloatValue(_ key: String) throws -> Double {
        let (dataType, bytes) = try readKeyBytes(key)
        let typeStr = Self.fourCharString(dataType)
        switch typeStr {
        case "flt ":
            return try Self.decodeFloatLE(bytes, key: key)
        case "sp78":
            return try Self.decodeSP78(bytes, key: key)
        case "si16":
            return Double(try Self.decodeInt16BE(bytes, key: key))
        case "ui16":
            return Double(try Self.decodeUInt16BE(bytes, key: key))
        case "ui32":
            return Double(try Self.decodeUInt32BE(bytes, key: key))
        default:
            if bytes.count == 4 {
                return try Self.decodeFloatLE(bytes, key: key)
            }
            throw SMCError.invalidDataType(key: key, type: typeStr)
        }
    }

    private func readUInt16(_ key: String) throws -> UInt16 {
        let (_, bytes) = try readKeyBytes(key)
        return try Self.decodeUInt16BE(bytes, key: key)
    }

    // MARK: - Encoding & Decoding

    internal static func fourCharCode(_ string: String) throws -> UInt32 {
        let utf8 = Array(string.utf8)
        guard utf8.count == 4 else {
            throw SMCError.invalidKey(string)
        }
        return (UInt32(utf8[0]) << 24)
            | (UInt32(utf8[1]) << 16)
            | (UInt32(utf8[2]) << 8)
            | UInt32(utf8[3])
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

    private static func extractBytes(_ tuple: SMCBytes_t, count: Int) -> [UInt8] {
        var copy = tuple
        return withUnsafeBytes(of: &copy) { raw in
            let n = min(count, raw.count)
            return Array(raw.prefix(n))
        }
    }

    private static func validateResult(key: String, kr: kern_return_t, result: UInt8) throws {
        if kr == kIOReturnNotPrivileged {
            throw SMCError.notPrivileged
        }
        if result == Self.kSMCKeyNotFoundResult {
            throw SMCError.keyNotFound(key)
        }
        guard kr == kIOReturnSuccess && result == 0 else {
            throw SMCError.smcFailure(key: key, kr: kr, result: result)
        }
    }
}
