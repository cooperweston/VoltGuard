import Foundation
import IOKit
import XCTest
@testable import VoltGuardCore

final class SMCAndBatteryReaderTests: XCTestCase {
    func testSMCKeyDataStructSizeIsExactly80Bytes() {
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.stride, 80)
        XCTAssertEqual(SMCClient.keyDataStructSize, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_keyInfo_t>.size, 12)
    }

    func testSMCKeyDataLayoutOffsetsAndShortResponseValidation() {
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.alignment, 4)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.key), 0)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.vers), 4)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.pLimitData), 12)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.result), 40)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.status), 41)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.bytes), 48)

        XCTAssertThrowsError(try SMCClient.validateResult(key: "BCLM", kr: kIOReturnSuccess, result: 0, outSize: 40)) { error in
            guard case SMCError.invalidDataSize(let key, let expected, let actual) = error else {
                XCTFail("Expected invalidDataSize, got \(error)")
                return
            }
            XCTAssertEqual(key, "BCLM")
            XCTAssertEqual(expected, 80)
            XCTAssertEqual(actual, 40)
        }
        XCTAssertNoThrow(try SMCClient.validateResult(key: "BCLM", kr: kIOReturnSuccess, result: 0, outSize: 80))
    }

    func testSMCResultDistinguishesSuccessFromPermissionAndDeviceErrors() {
        func validate(_ result: UInt8, kr: kern_return_t = kIOReturnSuccess) throws {
            try SMCClient.validateResult(key: "CH0J", kr: kr, result: result, outSize: 80)
        }

        XCTAssertNoThrow(try validate(0))
        for kr in [kIOReturnNotPrivileged, kIOReturnNotPermitted] {
            XCTAssertThrowsError(try validate(0, kr: kr)) { error in
                guard case SMCError.notPrivileged = error else {
                    return XCTFail("Expected permission denial for \(kr), got \(error)")
                }
            }
        }
        XCTAssertThrowsError(try validate(0x85)) { error in
            guard case SMCError.notPrivileged = error else {
                return XCTFail("Expected a non-writable key, got \(error)")
            }
        }
        XCTAssertThrowsError(try validate(0x84)) { error in
            guard case SMCError.keyNotFound("CH0J") = error else {
                return XCTFail("Expected a missing CH0J key, got \(error)")
            }
        }
        XCTAssertThrowsError(try validate(0x01)) { error in
            guard case SMCError.smcFailure("CH0J", kIOReturnSuccess, 0x01) = error else {
                return XCTFail("Expected the original SMC failure, got \(error)")
            }
        }
    }

    func testSMCEndianDecodersAndShortBufferErrors() throws {
        XCTAssertEqual(try SMCClient.decodeUInt16BE([0x0F, 0xA0]), 4000)
        XCTAssertEqual(try SMCClient.decodeInt16BE([0xFF, 0x00]), -256)
        XCTAssertEqual(try SMCClient.decodeUInt32BE([0x00, 0x01, 0x02, 0x03]), 0x0001_0203)
        XCTAssertEqual(try SMCClient.decodeUInt32LE([0x03, 0x02, 0x01, 0x00]), 0x0001_0203)
        XCTAssertEqual(try SMCClient.decodeSP78([0x23, 0x80]), 35.5, accuracy: 0.001)
        XCTAssertEqual(try SMCClient.decodeFloatLE([0x00, 0x00, 0x48, 0x41]), 12.5, accuracy: 0.001)

        XCTAssertThrowsError(try SMCClient.decodeUInt16BE([0x0F], key: "BC1V"))
        XCTAssertThrowsError(try SMCClient.decodeUInt32BE([0x01, 0x02], key: "TEST"))
        XCTAssertThrowsError(try SMCClient.decodeUInt32LE([0x01, 0x02], key: "bfD0"))
        XCTAssertThrowsError(try SMCClient.decodeFloatLE([0x01, 0x02, 0x03], key: "PSTR"))
    }

    func testSMCFourCCConversion() throws {
        XCTAssertEqual(try SMCClient.fourCharCode("BCLM"), 0x4243_4C4D)
        XCTAssertEqual(try SMCClient.fourCharCode("CH0J"), 0x4348_304A)
        XCTAssertEqual(SMCClient.fourCharString(0x4243_4C4D), "BCLM")
        XCTAssertEqual(SMCClient.fourCharString(SMCClient.fourCC(for: .ch0i)), "CH0I")
        XCTAssertEqual(SMCClient.fourCharString(SMCClient.fourCC(for: .ch0j)), "CH0J")
        XCTAssertEqual(SMCClient.fourCharString(SMCClient.fourCC(for: .chie)), "CHIE")
        XCTAssertThrowsError(try SMCClient.fourCharCode("BC"))
        XCTAssertThrowsError(try SMCClient.fourCharCode("BCLMX"))
    }

    func testBatteryReaderResolveCapacitiesIntelAppleSiliconAndMacOS27() {
        let intel = BatteryReader.resolveCapacities(
            legacyCurrent: 6366,
            legacyCapacity: 7355,
            topAppleRawCurrent: 6366,
            topAppleRawMax: 7355,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: 91,
            batteryDataRawSoc: 87
        )
        XCTAssertEqual(intel.maxCapacityMah, 7355)
        XCTAssertEqual(intel.currentCapacityMah, 6366)
        XCTAssertEqual(intel.uiSoc, 91)
        XCTAssertEqual(intel.rawSoc, 87)

        let asLegacy = BatteryReader.resolveCapacities(
            legacyCurrent: 78,
            legacyCapacity: 100,
            topAppleRawCurrent: 4700,
            topAppleRawMax: 6075,
            topNominalChargeCapacity: 6100,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(asLegacy.maxCapacityMah, 6075)
        XCTAssertEqual(asLegacy.currentCapacityMah, 4700)
        XCTAssertEqual(asLegacy.uiSoc, 78)
        XCTAssertEqual(asLegacy.rawSoc, 78)

        let macos27 = BatteryReader.resolveCapacities(
            legacyCurrent: 80,
            legacyCapacity: 100,
            topAppleRawCurrent: nil,
            topAppleRawMax: nil,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: 4600,
            batteryDataAppleRawMax: 5750,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(macos27.maxCapacityMah, 5750)
        XCTAssertEqual(macos27.currentCapacityMah, 4600)
        XCTAssertEqual(macos27.uiSoc, 80)

        let pctOnly = BatteryReader.resolveCapacities(
            legacyCurrent: 65,
            legacyCapacity: 100,
            topAppleRawCurrent: nil,
            topAppleRawMax: nil,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(pctOnly.maxCapacityMah, 0)
        XCTAssertEqual(pctOnly.currentCapacityMah, 0)
        XCTAssertEqual(pctOnly.uiSoc, 65)
    }

    func testBatteryReaderValueCoercionHelpers() {
        XCTAssertEqual(BatteryReader.intValue(NSNumber(value: 42)), 42)
        XCTAssertEqual(BatteryReader.intValue(17), 17)
        XCTAssertNil(BatteryReader.intValue("not-a-number"))
        XCTAssertEqual(BatteryReader.signedIntValue(NSNumber(value: Int64(-1500))), -1500)
        XCTAssertEqual(BatteryReader.doubleValue(NSNumber(value: 36.25)), 36.25)
        XCTAssertNil(BatteryReader.doubleValue(Double.nan))
        XCTAssertNil(BatteryReader.doubleValue(Double.infinity))
        XCTAssertEqual(BatteryReader.boolValue(true), true)
        XCTAssertEqual(BatteryReader.boolValue(NSNumber(value: 1)), true)
        XCTAssertEqual(BatteryReader.boolValue(NSNumber(value: 0)), false)
    }

    func testLiveBatteryReaderSanityCheck() throws {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        try XCTSkipIf(battery == IO_OBJECT_NULL, "No AppleSmartBattery service on this host.")
        defer { IOObjectRelease(battery) }

        let reader = BatteryReader()
        let smc = try? SMCClient()
        let telemetry = reader.readTelemetry(smc: smc, ch0jCapability: .unknown)

        XCTAssertTrue(telemetry.isSampleValid)
        XCTAssertTrue(telemetry.hasSocReading)
        XCTAssertGreaterThanOrEqual(telemetry.temperatureC, 10.0)
        XCTAssertLessThanOrEqual(telemetry.temperatureC, 90.0)
        XCTAssertGreaterThanOrEqual(telemetry.uiSoc, 0)
        XCTAssertLessThanOrEqual(telemetry.uiSoc, 100)
        XCTAssertGreaterThan(telemetry.voltageMv, 0)
        XCTAssertGreaterThan(telemetry.designCapacityMah, 0)

        let fastTelemetry = reader.readTelemetry(
            smc: nil,
            ch0jCapability: .unknown,
            strategy: .fast(knownBclm: telemetry.smcBclm, knownCh0j: nil, cachedThermistors: telemetry.thermistorTempsC)
        )
        XCTAssertTrue(fastTelemetry.isSampleValid)
        XCTAssertTrue(fastTelemetry.hasSocReading)
        XCTAssertEqual(fastTelemetry.uiSoc, telemetry.uiSoc)
        XCTAssertGreaterThan(fastTelemetry.voltageMv, 0)
        XCTAssertGreaterThanOrEqual(fastTelemetry.temperatureC, 10.0)
        XCTAssertLessThanOrEqual(fastTelemetry.temperatureC, 90.0)
    }

    // MARK: - Real SMCClient Dual-Key CH0B+CH0C & Adapter Cutoff Snapshot Tests

    private final class FakeSMCRegisterBank: @unchecked Sendable {
        private let lock = NSLock()
        var values: [UInt32: UInt8]
        var failWriteKeys: Set<UInt32> = []
        var stickyWriteIgnoreKeys: Set<UInt32> = []
        private(set) var readKeys: [UInt32] = []
        private(set) var writes: [(key: UInt32, value: UInt8)] = []

        init(values: [UInt32: UInt8]) {
            self.values = values
        }

        func handle(_ input: SMCKeyData_t) -> (kern_return_t, SMCKeyData_t, Int) {
            lock.lock()
            defer { lock.unlock() }
            var out = SMCKeyData_t()
            out.key = input.key
            let size = MemoryLayout<SMCKeyData_t>.size

            switch input.data8 {
            case SMCClient.kSMCGetKeyInfo:
                guard values[input.key] != nil else {
                    out.result = SMCClient.kSMCKeyNotFoundResult
                    return (kIOReturnSuccess, out, size)
                }
                out.keyInfo.dataSize = 1
                out.keyInfo.dataType = SMCClient.FourCC.ui8
                out.result = 0
                return (kIOReturnSuccess, out, size)

            case SMCClient.kSMCReadKey:
                guard let v = values[input.key] else {
                    out.result = SMCClient.kSMCKeyNotFoundResult
                    return (kIOReturnSuccess, out, size)
                }
                readKeys.append(input.key)
                out.keyInfo.dataSize = 1
                out.keyInfo.dataType = SMCClient.FourCC.ui8
                out.bytes.0 = v
                out.result = 0
                return (kIOReturnSuccess, out, size)

            case SMCClient.kSMCWriteKey:
                guard values[input.key] != nil else {
                    out.result = SMCClient.kSMCKeyNotFoundResult
                    return (kIOReturnSuccess, out, size)
                }
                writes.append((key: input.key, value: input.bytes.0))
                if failWriteKeys.contains(input.key) {
                    out.result = SMCClient.kSMCNotWritableResult
                    return (kIOReturnSuccess, out, size)
                }
                if !stickyWriteIgnoreKeys.contains(input.key) {
                    values[input.key] = input.bytes.0
                }
                out.result = 0
                return (kIOReturnSuccess, out, size)

            default:
                out.result = 0x01
                return (kIOReturnSuccess, out, size)
            }
        }
    }

    func testSMCClientCH0BDualKeyReadWriteRollbackAndResetVerification() throws {
        let bank = FakeSMCRegisterBank(values: [
            SMCClient.FourCC.ch0b: 0x00,
            SMCClient.FourCC.ch0c: 0x00,
        ])
        let smc = SMCClient { bank.handle($0) }

        // Both clear -> false
        XCTAssertEqual(try smc.readChargingInhibited(backend: .appleSiliconCH0B), false)

        // Dual-key write true writes both CH0B and CH0C = 0x02
        try smc.writeChargingInhibited(true, backend: .appleSiliconCH0B)
        XCTAssertEqual(bank.values[SMCClient.FourCC.ch0b], 0x02)
        XCTAssertEqual(bank.values[SMCClient.FourCC.ch0c], 0x02)
        XCTAssertEqual(try smc.readChargingInhibited(backend: .appleSiliconCH0B), true)

        // Split state (CH0B=0x00, CH0C=0x02) must throw inconsistentDualKey instead of reporting false
        bank.values[SMCClient.FourCC.ch0b] = 0x00
        bank.values[SMCClient.FourCC.ch0c] = 0x02
        XCTAssertThrowsError(try smc.readChargingInhibited(backend: .appleSiliconCH0B)) { error in
            guard case SMCError.inconsistentDualKey(let k1, let v1, let k2, let v2) = error else {
                return XCTFail("Expected inconsistentDualKey, got \(error)")
            }
            XCTAssertEqual(k1, "CH0B")
            XCTAssertEqual(v1, 0x00)
            XCTAssertEqual(k2, "CH0C")
            XCTAssertEqual(v2, 0x02)
        }

        // Rollback: start both clear (0x00), fail CH0C write -> CH0B must be rolled back to 0x00
        bank.values[SMCClient.FourCC.ch0b] = 0x00
        bank.values[SMCClient.FourCC.ch0c] = 0x00
        bank.failWriteKeys = [SMCClient.FourCC.ch0c]
        XCTAssertThrowsError(try smc.writeChargingInhibited(true, backend: .appleSiliconCH0B)) { error in
            guard case SMCError.notPrivileged = error else {
                return XCTFail("Expected notPrivileged from CH0C write failure, got \(error)")
            }
        }
        XCTAssertEqual(bank.values[SMCClient.FourCC.ch0b], 0x00, "CH0B must be rolled back when CH0C write fails")
        XCTAssertEqual(bank.values[SMCClient.FourCC.ch0c], 0x00)

        // Reset verification: if CH0C stays non-zero after reset write, resetHardwareToAppleDefaults must fail
        bank.failWriteKeys = []
        bank.values[SMCClient.FourCC.ch0b] = 0x02
        bank.values[SMCClient.FourCC.ch0c] = 0x02
        bank.stickyWriteIgnoreKeys = [SMCClient.FourCC.ch0c]
        let reset = smc.resetHardwareToAppleDefaults(
            backend: .appleSiliconCH0B,
            adapterKey: nil,
            ch0jCapability: .notPresent,
            powerUI: nil
        )
        XCTAssertFalse(reset.bclmApplied, "Reset must fail verification when CH0C remains non-zero")
        XCTAssertFalse(reset.succeeded)
        XCTAssertTrue(reset.bclmError?.contains("CH0C") == true, "Expected CH0C error, got: \(String(describing: reset.bclmError))")
    }

    func testSMCClientReadTelemetrySnapshotReadsRequestedAdapterCutoffKey() {
        let bank = FakeSMCRegisterBank(values: [
            SMCClient.FourCC.ch0i: 0x01,
            SMCClient.FourCC.chie: 0x08,
            SMCClient.FourCC.ch0j: 0x00,
        ])
        let smc = SMCClient { bank.handle($0) }

        let snapCH0I = smc.readTelemetrySnapshot(
            includeSystemPower: false,
            includeAdapterPower: false,
            includeBatteryPower: false,
            includeThermistors: false,
            includeCells: false,
            includeBCLM: false,
            includeCH0J: true,
            adapterCutoffKey: .ch0i
        )
        XCTAssertEqual(snapCH0I.ch0j, 0x01)
        XCTAssertEqual(bank.readKeys.last, SMCClient.FourCC.ch0i)

        let snapCHIE = smc.readTelemetrySnapshot(
            includeSystemPower: false,
            includeAdapterPower: false,
            includeBatteryPower: false,
            includeThermistors: false,
            includeCells: false,
            includeBCLM: false,
            includeCH0J: true,
            adapterCutoffKey: .chie
        )
        XCTAssertEqual(snapCHIE.ch0j, 0x08)
        XCTAssertEqual(bank.readKeys.last, SMCClient.FourCC.chie)

        let snapCH0J = smc.readTelemetrySnapshot(
            includeSystemPower: false,
            includeAdapterPower: false,
            includeBatteryPower: false,
            includeThermistors: false,
            includeCells: false,
            includeBCLM: false,
            includeCH0J: true,
            adapterCutoffKey: .ch0j
        )
        XCTAssertEqual(snapCH0J.ch0j, 0x00)
        XCTAssertEqual(bank.readKeys.last, SMCClient.FourCC.ch0j)
    }
}
