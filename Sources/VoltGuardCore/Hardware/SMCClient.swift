import Foundation
import IOKit

public final class SMCClient: SMCControlling, @unchecked Sendable {
    internal static let kSMCUserClientOpen: UInt32 = 2
    internal static let kSMCReadKey: UInt8 = 5
    internal static let kSMCWriteKey: UInt8 = 6
    internal static let kSMCGetKeyInfo: UInt8 = 9
    internal static let kSMCKeyNotFoundResult: UInt8 = 0x84
    internal static let kSMCNotWritableResult: UInt8 = 0x85

    internal enum FourCC {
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
    }

    internal enum CachedKeyInfo {
        case found(SMCKeyData_keyInfo_t)
        case notFound
    }

    public static let keyDataStructSize: Int = MemoryLayout<SMCKeyData_t>.size

    internal let lock = NSLock()
    private var connection: io_connect_t = 0
    private let testCallHandler: (@Sendable (SMCKeyData_t) -> (kern_return_t, SMCKeyData_t, Int))?
    // SMC key metadata (dataSize/dataType) is fixed for a given firmware version,
    // so caching avoids redundant GetKeyInfo kernel calls.
    internal var keyInfoCache: [UInt32: CachedKeyInfo] = [:]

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
        self.testCallHandler = nil
        self.keyInfoCache.reserveCapacity(16)
    }

    internal init(
        testCallHandler: @escaping @Sendable (SMCKeyData_t) -> (kern_return_t, SMCKeyData_t, Int)
    ) {
        self.connection = 0
        self.testCallHandler = testCallHandler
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

    // MARK: - Intel BCLM & CH0J API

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

    // MARK: - Telemetry Batch Reads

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
            includeCH0J: includeCH0J,
            adapterCutoffKey: nil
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
        readTelemetrySnapshot(
            includeSystemPower: includeSystemPower,
            includeAdapterPower: includeAdapterPower,
            includeBatteryPower: includeBatteryPower,
            includeThermistors: includeThermistors,
            includeCells: includeCells,
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J,
            adapterCutoffKey: nil
        )
    }

    public func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool,
        adapterCutoffKey: AdapterCutoffKey?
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
            // Negate so positive means charging into the battery.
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
        if includeCH0J {
            let cutoffKey = adapterCutoffKey ?? .ch0j
            let code = Self.fourCC(for: cutoffKey)
            if let (_, size, bytes) = try? readKeyRawLocked(code: code, keyName: cutoffKey.rawValue), size >= 1 {
                snap.ch0j = Int(bytes.0)
            }
        }
        return snap
    }

    // MARK: - Locked Helpers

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
        // Fallback for Apple Silicon Macs missing PowerTelemetryData / PDTR.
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

    internal func callSMCLocked(_ input: SMCKeyData_t) -> (kern_return_t, SMCKeyData_t, Int) {
        if let testCallHandler {
            return testCallHandler(input)
        }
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

    internal func getKeyInfoLocked(code: UInt32, keyName: String) throws -> SMCKeyData_keyInfo_t {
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

    internal func isKeyReadableLocked(code: UInt32, keyName: String, minSize: Int = 1, exactSize: Int? = nil) -> Bool {
        guard case .usable(let dataSize, _, _) = probeKeyLocked(code: code, keyName: keyName) else {
            return false
        }
        if let exactSize {
            return dataSize == exactSize
        }
        return dataSize >= minSize
    }

    internal func probeKeyLocked(code: UInt32, keyName: String) -> SMCKeyProbeStatus {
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

    internal func writeSingleByteKeyLocked(code: UInt32, keyName: String, value: UInt8) throws {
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

    internal func writeUInt32LEKeyLocked(code: UInt32, keyName: String, value: UInt32) throws {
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

    internal func readKeyRawLocked(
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
}
