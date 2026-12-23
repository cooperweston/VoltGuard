import Foundation
import XCTest
@testable import VoltGuardCore

final class IPCProtocolAndCodecTests: XCTestCase {
    func testVoltGuardCodecMatchesFoundationISO8601() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_797_832_773)
        let schedule = CoreTestSupport.makeSampleSchedule()
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5,
            sailingLowerBoundUI: 20,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 41.5,
            heatProtectionResumeTempC: 36.5,
            topUpActive: false,
            pauseChargingActive: false,
            dischargeTargetUI: 45,
            calibration: CalibrationState(
                phase: .holdingAt100First,
                phaseStartedAt: fixedDate,
                holdDurationSeconds: 1800,
                needsManualUnplug: true
            ),
            schedules: [schedule],
            enforceOnSleepWake: true,
            preventSleepDuringActiveOps: true
        )
        let telemetry = BatteryTelemetry(
            timestamp: fixedDate,
            uiSoc: 78,
            rawSoc: 75,
            currentCapacityMah: 5506,
            maxCapacityMah: 7387,
            designCapacityMah: 8790,
            healthPercent: 84.03868,
            cycleCount: 427,
            designCycleCount: 1000,
            voltageMv: 11921,
            amperageMa: -125,
            batteryPowerWatts: -1.49,
            systemPowerWatts: 59.25,
            adapterPowerWatts: 75.875,
            adapterRatedWatts: 94,
            adapterName: "96W USB-C Power Adapter",
            adapterVoltageMv: 20000,
            adapterCurrentMa: 4700,
            cellVoltagesMv: [3973, 3974, 3973],
            cellDeltaMv: 1,
            temperatureC: 38.25,
            thermistorTempsC: ["TB0T": 38.25, "TB1T": 37.125, "TB2T": 38.0],
            externalConnected: true,
            isCharging: false,
            fullyCharged: false,
            timeRemainingMin: 145,
            smcBclm: 77,
            smcCh0j: 0
        )
        let status = DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: 50103,
            uptimeSeconds: 3286,
            telemetry: telemetry,
            config: config,
            mode: .sailing,
            targetBclm: 72,
            sailingHolding: true,
            heatPaused: false,
            ch0jCapability: .restrictedByOS,
            ch0jActive: false,
            statusNote: "Sailing on wall power (75%–80%, currently 78%)."
        )
        let response = IPCResponse(ok: true, error: nil, status: status, message: "OK\nLine2")

        let encoded = VoltGuardCodec.encodeResponse(response)
        XCTAssertFalse(encoded.contains(0x0A), "Wire frames must be compact single-line JSON")

        let foundationDecoder = JSONDecoder()
        foundationDecoder.dateDecodingStrategy = .iso8601
        let decodedByFoundation = try foundationDecoder.decode(IPCResponse.self, from: encoded)
        XCTAssertEqual(decodedByFoundation, response)

        let foundationEncoder = JSONEncoder()
        foundationEncoder.dateEncodingStrategy = .iso8601
        let foundationEncoded = try foundationEncoder.encode(response)
        let decodedByCodec = try VoltGuardCodec.decodeResponse(from: foundationEncoded)
        XCTAssertEqual(decodedByCodec, response)

        let commands: [IPCCommand] = [
            .getStatus,
            .getMenuBarStatus,
            .getMenuBarPowerStatus,
            .updateConfig(config),
            .setChargeLimit(80),
            .setTopUp(true),
            .setTopUp(false),
            .setPauseCharging(true),
            .setPauseCharging(false),
            .startDischarge(40),
            .stopDischarge,
            .startCalibration(holdSeconds: 1800),
            .stopCalibration,
            .resetToDefaults,
            .probeHardware,
            .patchConfig(ConfigPatch(expectedRevision: 4, enabled: true, chargeLimitUI: 75, sailingModeEnabled: true, sailingDifference: 8, sailingLowerBoundUI: 25, topUpAutoRevertMinutes: 60)),
            .upsertSchedule(schedule),
            .toggleSchedule(id: schedule.id, enabled: false),
            .deleteSchedule(id: schedule.id),
        ]
        for cmd in commands {
            let line = try VoltGuardCodec.encodeCommandLine(cmd)
            XCTAssertEqual(line.last, 0x0A)
            let trimmed = Data(line.dropLast())
            XCTAssertFalse(trimmed.contains(0x0A))
            XCTAssertEqual(try VoltGuardCodec.decodeCommand(from: trimmed), cmd)
            XCTAssertEqual(try foundationDecoder.decode(IPCCommand.self, from: trimmed), cmd)
            XCTAssertEqual(try VoltGuardCodec.decodeCommand(from: foundationEncoder.encode(cmd)), cmd)
        }
    }

    func testCommandReadAndMutationClassification() {
        let reads: [IPCCommand] = [.getStatus, .getMenuBarStatus, .getMenuBarPowerStatus]
        for cmd in reads {
            XCTAssertTrue(cmd.isIdempotentRead)
            XCTAssertFalse(cmd.isMutating)
        }
        XCTAssertTrue(IPCCommand.probeHardware.isIdempotentRead)
        XCTAssertTrue(IPCCommand.probeHardware.isMutating)

        let mutations: [IPCCommand] = [
            .setChargeLimit(80),
            .setTopUp(true),
            .setPauseCharging(true),
            .startDischarge(40),
            .stopDischarge,
            .startCalibration(holdSeconds: 1800),
            .stopCalibration,
            .resetToDefaults,
            .deleteSchedule(id: UUID()),
        ]
        for cmd in mutations {
            XCTAssertFalse(cmd.isIdempotentRead)
            XCTAssertTrue(cmd.isMutating)
        }
    }

    func testCodecRejectsTrailingDataAndRoundTripsExtendedStatus() throws {
        let concatenated = Data("{\"getStatus\":{}}{\"stopDischarge\":{}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeCommand(from: concatenated))

        let endedAt = Date(timeIntervalSince1970: 1_700_005_000)
        let lastTick = Date(timeIntervalSince1970: 1_700_004_900)
        let status = DaemonStatus(
            configRevision: 42,
            telemetry: BatteryTelemetry(
                timestamp: endedAt,
                isSampleValid: true,
                hasSocReading: true,
                uiSoc: 78,
                rawSoc: 75,
                temperatureC: 33.4,
                hasTemperatureReading: true,
                smcBclm: 77,
                smcCh0j: 0,
                smcBclmFresh: true,
                smcCh0jFresh: true
            ),
            config: VoltGuardConfig(
                calibration: CalibrationState(
                    phase: .holdingAt100First,
                    phaseStartedAt: lastTick,
                    holdDurationSeconds: 1800,
                    holdAccumulatedSeconds: 425.5,
                    lastHoldTickAt: lastTick
                )
            ),
            lastCalibrationOutcome: .completed,
            lastCalibrationEndedAt: endedAt,
            lastFiredScheduleOccurrences: ["sched-1": "2026-12-21-08-00"]
        )
        let encoded = VoltGuardCodec.encodeResponse(IPCResponse(ok: true, status: status, message: "OK"))
        let decoded = try VoltGuardCodec.decodeResponse(from: encoded)
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.status?.configRevision, 42)
        XCTAssertEqual(decoded.status?.telemetry.hasTemperatureReading, true)
        XCTAssertEqual(decoded.status?.telemetry.smcBclmFresh, true)
        XCTAssertEqual(decoded.status?.telemetry.smcCh0jFresh, true)
        XCTAssertEqual(decoded.status?.config.calibration.holdAccumulatedSeconds ?? -1, 425.5, accuracy: 0.01)
        XCTAssertEqual(decoded.status?.config.calibration.lastHoldTickAt, lastTick)
        XCTAssertEqual(decoded.status?.lastCalibrationOutcome, .completed)
        XCTAssertEqual(decoded.status?.lastCalibrationEndedAt, endedAt)
        XCTAssertEqual(decoded.status?.lastFiredScheduleOccurrences["sched-1"], "2026-12-21-08-00")
    }

    func testCodecGuardsOverflowPidDerivedFieldsAndRequiredScheduleKeys() throws {
        let overflowPidJSON = Data("{\"ok\":true,\"status\":{\"daemonPid\":999999999999}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: overflowPidJSON))

        let legacyTelemetryJSON = Data("{\"ok\":true,\"status\":{\"telemetry\":{\"temperatureC\":34.5}}}".utf8)
        let decodedLegacy = try VoltGuardCodec.decodeResponse(from: legacyTelemetryJSON)
        XCTAssertEqual(decodedLegacy.status?.telemetry.hasTemperatureReading, true)
        XCTAssertEqual(decodedLegacy.status?.telemetry.temperatureC ?? 0, 34.5, accuracy: 0.01)

        let incompleteScheduleJSON = Data("{\"ok\":true,\"status\":{\"config\":{\"schedules\":[{\"name\":\"Broken\"}]}}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: incompleteScheduleJSON))
    }

    func testCodecRejectsMalformedUTF8AndUnescapedControlCharsAndRoundTripsNewFields() throws {
        let rawControl = Data("{\"ok\":true,\"message\":\"line1\nline2\"}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: rawControl))

        var badUTF8 = Data("{\"ok\":true,\"message\":\"".utf8)
        badUTF8.append(contentsOf: [0xFF, 0xFE])
        badUTF8.append(Data("\"}".utf8))
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: badUTF8))

        let surrogateJSON = Data("{\"ok\":true,\"message\":\"Hi \\uD83D\\uDD0B\"}".utf8)
        let decodedSurrogate = try VoltGuardCodec.decodeResponse(from: surrogateJSON)
        XCTAssertEqual(decodedSurrogate.message, "Hi 🔋")

        let status = DaemonStatus(
            telemetry: BatteryTelemetry(
                temperatureC: 35.0,
                hasTemperatureReading: true,
                temperatureIsFresh: false
            ),
            lastPersistenceError: "Disk full"
        )
        let encoded = VoltGuardCodec.encodeResponse(IPCResponse(ok: true, status: status))
        let decoded = try VoltGuardCodec.decodeResponse(from: encoded)
        XCTAssertEqual(decoded.status?.telemetry.temperatureIsFresh, false)
        XCTAssertEqual(decoded.status?.lastPersistenceError, "Disk full")
    }

    func testCodecParsesFractionalAndStandardISO8601Dates() throws {
        let standard = VoltGuardCodec.parseISO8601String("2026-12-23T05:30:00Z")
        let fractional = VoltGuardCodec.parseISO8601String("2026-12-23T05:30:00.123Z")
        XCTAssertNotNil(standard)
        XCTAssertNotNil(fractional)
        XCTAssertNil(VoltGuardCodec.parseISO8601String("not-a-date"))
    }

    func testIPCBufferDrainResetsStartIndexAndCompactsPartialSlices() {
        var writeBuffer = Data()
        let responsePayload = Data(repeating: 0x41, count: 1500)
        for _ in 0..<2000 {
            writeBuffer.append(responsePayload)
            writeBuffer.consumeLeadingBytes(responsePayload.count)
        }
        XCTAssertTrue(writeBuffer.isEmpty)
        XCTAssertEqual(writeBuffer.startIndex, 0)

        var readBuffer = Data()
        let linePayload = Data("{\"getStatus\":{}}\n".utf8)
        for _ in 0..<2000 {
            readBuffer.append(linePayload)
            let frame = readBuffer.popNewlineFrame()
            XCTAssertEqual(frame, Data("{\"getStatus\":{}}".utf8))
        }
        XCTAssertTrue(readBuffer.isEmpty)
        XCTAssertEqual(readBuffer.startIndex, 0)

        var pipelined = Data("{\"seq\":0}".utf8)
        let suffixAndNext = Data("\n{\"seq\":1}".utf8)
        for _ in 0..<1000 {
            pipelined.append(suffixAndNext)
            let frame = pipelined.popNewlineFrame()
            XCTAssertNotNil(frame)
            XCTAssertLessThan(pipelined.startIndex, 4096)
        }
        XCTAssertEqual(String(data: pipelined, encoding: .utf8), "{\"seq\":1}")
    }

    func testAppleSiliconFieldsCodecRoundTrip() throws {
        let status = DaemonStatus(
            daemonPid: getpid(),
            uptimeSeconds: 42,
            configRevision: 11,
            telemetry: BatteryTelemetry(
                uiSoc: 78,
                rawSoc: 78,
                smcChargingInhibited: true,
                smcFirmwareUpper: 80,
                smcFirmwareLower: 75
            ),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80),
            mode: .sailing,
            targetBclm: 75,
            sailingHolding: true,
            ch0jCapability: .supported,
            chargeControlBackend: .appleSiliconFirmware,
            adapterCutoffKey: .chie,
            chargingInhibited: true,
            supportedNativeLimits: [80, 85, 90, 95, 100]
        )

        let resp = IPCResponse(ok: true, status: status)
        let encoded = VoltGuardCodec.encodeResponse(resp)
        let decoded = try VoltGuardCodec.decodeResponse(from: encoded)
        XCTAssertEqual(decoded.status?.chargeControlBackend, .appleSiliconFirmware)
        XCTAssertEqual(decoded.status?.adapterCutoffKey, .chie)
        XCTAssertEqual(decoded.status?.chargingInhibited, true)
        XCTAssertEqual(decoded.status?.supportedNativeLimits, [80, 85, 90, 95, 100])
        XCTAssertEqual(decoded.status?.telemetry.smcChargingInhibited, true)
        XCTAssertEqual(decoded.status?.telemetry.smcFirmwareUpper, 80)
        XCTAssertEqual(decoded.status?.telemetry.smcFirmwareLower, 75)
    }
}
