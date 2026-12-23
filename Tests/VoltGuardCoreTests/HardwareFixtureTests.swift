import Foundation
import XCTest
@testable import VoltGuardCore

/// Hardware fixtures captured read-only from a real `MacBookPro16,1` (x86_64, macOS 26.6.2, Build 25G83)
/// plus representative Apple Silicon macOS 15 and macOS 26+/27 profiles.
final class HardwareFixtureTests: XCTestCase {
    func testMacBookPro16_1CapturedRawSMCBytesDecodeAccurately() throws {
        // Captured from `voltguardd --probe-only` on MacBookPro16,1 (macOS 26.6.2 Build 25G83)
        let bclmBytes: [UInt8] = [0x11]
        let acwBytes: [UInt8] = [0x03]
        let buicBytes: [UInt8] = [0x5E]
        let pstrBytes: [UInt8] = [0x75, 0x74, 0x72, 0x42]
        let pdtrBytes: [UInt8] = [0x01, 0x94, 0x7C, 0x42]
        let ppbrBytes: [UInt8] = [0x9C, 0x01, 0xC7, 0x3E]
        let b0apBytes: [UInt8] = [0x00, 0x00, 0x00, 0x80] // IEEE-754 -0.0f
        let b0acBytes: [UInt8] = [0x00, 0x00]
        let b0avBytes: [UInt8] = [0x2F, 0xE7]
        let id0rBytes: [UInt8] = [0xC2, 0x3A, 0x4C, 0x40]
        let vd0rBytes: [UInt8] = [0xFD, 0x7E, 0x9E, 0x41]
        let tb0tBytes: [UInt8] = [0x24, 0x33]
        let tb1tBytes: [UInt8] = [0x23, 0x80]
        let tb2tBytes: [UInt8] = [0x24, 0x33]
        let bc1vBytes: [UInt8] = [0x0F, 0xF7]
        let bc2vBytes: [UInt8] = [0x0F, 0xF8]
        let bc3vBytes: [UInt8] = [0x0F, 0xF8]

        XCTAssertEqual(bclmBytes[0], 17)
        XCTAssertEqual(acwBytes[0], 3)
        XCTAssertEqual(buicBytes[0], 94)

        let systemW = try SMCClient.decodeFloatLE(pstrBytes, key: "PSTR")
        let adapterW = try SMCClient.decodeFloatLE(pdtrBytes, key: "PDTR")
        let ppbrW = try SMCClient.decodeFloatLE(ppbrBytes, key: "PPBR")
        let rawB0ap = try SMCClient.decodeFloatLE(b0apBytes, key: "B0AP")
        let batteryW = (-rawB0ap == 0.0) ? 0.0 : -rawB0ap
        let batteryCurrent = try SMCClient.decodeInt16BE(b0acBytes, key: "B0AC")
        let batteryVoltage = try SMCClient.decodeUInt16BE(b0avBytes, key: "B0AV")
        let id0r = try SMCClient.decodeFloatLE(id0rBytes, key: "ID0R")
        let vd0r = try SMCClient.decodeFloatLE(vd0rBytes, key: "VD0R")

        XCTAssertEqual(systemW, 60.6, accuracy: 0.1)
        XCTAssertEqual(adapterW, 63.1, accuracy: 0.1)
        XCTAssertGreaterThan(ppbrW, 0.3)
        XCTAssertLessThan(ppbrW, 0.5)
        XCTAssertEqual(batteryW, 0.0, accuracy: 0.001)
        XCTAssertEqual(batteryCurrent, 0)
        XCTAssertEqual(batteryVoltage, 12_263)
        XCTAssertEqual(vd0r * id0r, adapterW, accuracy: 0.5)

        let tb0t = try SMCClient.decodeSP78(tb0tBytes, key: "TB0T")
        let tb1t = try SMCClient.decodeSP78(tb1tBytes, key: "TB1T")
        let tb2t = try SMCClient.decodeSP78(tb2tBytes, key: "TB2T")
        XCTAssertEqual(tb0t, 36.2, accuracy: 0.05)
        XCTAssertEqual(tb1t, 35.5, accuracy: 0.05)
        XCTAssertEqual(tb2t, 36.2, accuracy: 0.05)
        XCTAssertEqual([tb0t, tb1t, tb2t].max() ?? 0, 36.2, accuracy: 0.05)

        let cell1 = Int(try SMCClient.decodeUInt16BE(bc1vBytes, key: "BC1V"))
        let cell2 = Int(try SMCClient.decodeUInt16BE(bc2vBytes, key: "BC2V"))
        let cell3 = Int(try SMCClient.decodeUInt16BE(bc3vBytes, key: "BC3V"))
        XCTAssertEqual([cell1, cell2, cell3], [4087, 4088, 4088])
        XCTAssertEqual(([cell1, cell2, cell3].max() ?? 0) - ([cell1, cell2, cell3].min() ?? 0), 1)
    }

    func testMacBookPro16_1CapturedIORegistryFixture() {
        let resolved = BatteryReader.resolveCapacities(
            legacyCurrent: 6603,
            legacyCapacity: 7370,
            topAppleRawCurrent: 6603,
            topAppleRawMax: 7370,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: 94,
            batteryDataRawSoc: 90
        )
        XCTAssertEqual(resolved.currentCapacityMah, 6603)
        XCTAssertEqual(resolved.maxCapacityMah, 7370)
        XCTAssertEqual(resolved.uiSoc, 94)
        XCTAssertEqual(resolved.rawSoc, 90)

        let designCapacityMah = 8790
        let healthPct = (Double(resolved.maxCapacityMah) / Double(designCapacityMah)) * 100.0
        XCTAssertEqual(healthPct, 83.8, accuracy: 0.1)

        let tempRaw = 3086
        let tempDeciKelvinC = Double(tempRaw) / 10.0 - 273.15
        XCTAssertEqual(tempDeciKelvinC, 35.45, accuracy: 0.01)
    }

    func testAppleSiliconMacOS15AndMacOS27FixtureProfiles() throws {
        // Profile 1: Apple Silicon macOS 15 using CH0B/CH0C + CH0I and percentage LegacyBatteryInfo
        let macOS15Caps = BatteryReader.resolveCapacities(
            legacyCurrent: 82,
            legacyCapacity: 100,
            topAppleRawCurrent: 5100,
            topAppleRawMax: 6200,
            topNominalChargeCapacity: 6250,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(macOS15Caps.uiSoc, 82)
        XCTAssertEqual(macOS15Caps.currentCapacityMah, 5100)
        XCTAssertEqual(macOS15Caps.maxCapacityMah, 6200)

        let controller = BatteryController()
        let ch0bCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, sailingModeEnabled: true, sailingDifference: 5)
        let ch0bDecision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: macOS15Caps.uiSoc ?? 0, externalConnected: true, isCharging: false),
            config: ch0bCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCH0B
        )
        XCTAssertEqual(ch0bDecision.mode, .sailing)
        XCTAssertFalse(ch0bDecision.targetChargingEnabled)

        // Profile 2: Apple Silicon macOS 26+/27 with BatteryData mAh, firmware window, and PowerUI fallback
        let macOS27Caps = BatteryReader.resolveCapacities(
            legacyCurrent: 76,
            legacyCapacity: 100,
            topAppleRawCurrent: nil,
            topAppleRawMax: nil,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: 4370,
            batteryDataAppleRawMax: 5750,
            batteryDataUISoc: 76,
            batteryDataRawSoc: 74
        )
        XCTAssertEqual(macOS27Caps.uiSoc, 76)
        XCTAssertEqual(macOS27Caps.rawSoc, 74)
        XCTAssertEqual(macOS27Caps.maxCapacityMah, 5750)
        XCTAssertEqual(macOS27Caps.currentCapacityMah, 4370)

        let fwUpper = try SMCClient.decodeUInt32LE([0x50, 0x00, 0x00, 0x00], key: "bfD0")
        let fwLower = try SMCClient.decodeUInt32LE([0x4B, 0x00, 0x00, 0x00], key: "bfE0")
        XCTAssertEqual(fwUpper, 80)
        XCTAssertEqual(fwLower, 75)

        let fwDecision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: macOS27Caps.uiSoc ?? 0, externalConnected: true, isCharging: true),
            config: ch0bCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            backend: .appleSiliconFirmware
        )
        XCTAssertTrue(fwDecision.targetFirmwareActive)
        XCTAssertEqual(fwDecision.targetFirmwareUpper, 80)
        XCTAssertEqual(fwDecision.targetFirmwareLower, 75)
        XCTAssertEqual(PowerUIClient.snapLimit(82, to: [80, 85, 90, 95, 100]), 80)
    }
}
