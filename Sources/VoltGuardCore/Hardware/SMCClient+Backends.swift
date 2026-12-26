import Foundation
import IOKit

extension SMCClient {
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
            let (_, sizeB, bytesB) = try readKeyRawLocked(code: FourCC.ch0b, keyName: "CH0B")
            guard sizeB >= 1 else {
                throw SMCError.invalidDataSize(key: "CH0B", expected: 1, actual: sizeB)
            }
            let (_, sizeC, bytesC) = try readKeyRawLocked(code: FourCC.ch0c, keyName: "CH0C")
            guard sizeC >= 1 else {
                throw SMCError.invalidDataSize(key: "CH0C", expected: 1, actual: sizeC)
            }
            let ch0bInhibited = bytesB.0 != 0
            let ch0cInhibited = bytesC.0 != 0
            if ch0bInhibited != ch0cInhibited {
                throw SMCError.inconsistentDualKey(
                    key1: "CH0B",
                    value1: bytesB.0,
                    key2: "CH0C",
                    value2: bytesC.0
                )
            }
            return ch0bInhibited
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
            let previousCH0B = (try? readKeyRawLocked(code: FourCC.ch0b, keyName: "CH0B"))
                .flatMap { $0.size >= 1 ? $0.bytes.0 : nil } ?? (inhibited ? 0x00 : 0x02)
            try writeSingleByteKeyLocked(code: FourCC.ch0b, keyName: "CH0B", value: byte)
            do {
                try writeSingleByteKeyLocked(code: FourCC.ch0c, keyName: "CH0C", value: byte)
            } catch {
                _ = try? writeSingleByteKeyLocked(code: FourCC.ch0b, keyName: "CH0B", value: previousCH0B)
                throw error
            }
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

    // MARK: - Encoding, Decoding & Result Validation

    internal static func fourCC(for key: AdapterCutoffKey) -> UInt32 {
        switch key {
        case .ch0j: return FourCC.ch0j
        case .ch0i: return FourCC.ch0i
        case .chie: return FourCC.chie
        }
    }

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
