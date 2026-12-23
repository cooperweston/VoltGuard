import Foundation
import XCTest
@testable import VoltGuardCore
@testable import VoltGuardDaemonKit

final class DaemonCrashRecoveryAndMigrationTests: XCTestCase {
    func testStartupRecoversLeftoverActiveCH0J() throws {
        let smc = SimulatedSMC(
            backend: .intelBCLM,
            bclm: 77,
            ch0jCapability: .supported,
            adapterKey: .ch0j,
            adapterCutoff: true
        )
        let harness = try DaemonTestHarness(smc: smc)
        defer { harness.tearDown() }

        XCTAssertFalse(smc.adapterCutoff, "Startup must clear leftover CH0J=1 when no discharge/calibration is active")
        let resp = try harness.client.send(.getStatus)
        XCTAssertEqual(resp.status?.ch0jActive, false)
    }

    func testStartupUnlinksStaleSocketFile() throws {
        let harness = try DaemonTestHarness(createStaleSocket: true)
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        XCTAssertTrue(resp.ok)
        XCTAssertNotNil(resp.status)
    }

    func testCorruptConfigIsBackedUpAndReplacedWithDefaults() throws {
        let corrupt = Data("{ not valid json !!!".utf8)
        let harness = try DaemonTestHarness(preSeedConfig: corrupt)
        defer { harness.tearDown() }

        let files = try FileManager.default.contentsOfDirectory(atPath: harness.supportDir)
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("config.json.corrupt-") }), "Expected corrupt backup in \(files)")

        let savedData = try Data(contentsOf: URL(fileURLWithPath: harness.configPath))
        let decoded = try VoltGuardCodec.makeDecoder().decode(VoltGuardConfig.self, from: savedData)
        XCTAssertEqual(decoded.chargeLimitUI, 80)
        XCTAssertTrue(decoded.enabled)
    }

    func testCorruptRuntimeStateFallsBackSafely() throws {
        let corruptState = Data("[broken runtime state".utf8)
        let harness = try DaemonTestHarness(preSeedRuntimeState: corruptState)
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.status?.sailingHolding, false)
        XCTAssertEqual(resp.status?.heatPaused, false)
        XCTAssertEqual(resp.status?.lastCalibrationOutcome, CalibrationOutcome.none)
    }

    func testLegacyV1ConfigMigratesAndClampsOutOfRangeFields() throws {
        let legacyConfigJSON = Data("""
        {
          "enabled": true,
          "chargeLimitUI": 140,
          "hardwareOffset": 9,
          "sailingModeEnabled": true,
          "sailingDifference": 2,
          "heatProtectionEnabled": true,
          "heatProtectionMaxTempC": 25.0,
          "heatProtectionResumeTempC": 60.0
        }
        """.utf8)

        let harness = try DaemonTestHarness(preSeedConfig: legacyConfigJSON)
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        let cfg = try XCTUnwrap(resp.status?.config)
        XCTAssertEqual(cfg.chargeLimitUI, 100)
        XCTAssertEqual(cfg.hardwareOffset, 5)
        XCTAssertGreaterThanOrEqual(cfg.sailingDifference, VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound)
        XCTAssertGreaterThanOrEqual(cfg.heatProtectionMaxTempC, VoltGuardConfig.Limits.heatMaxTempRange.lowerBound)
        XCTAssertLessThan(cfg.heatProtectionResumeTempC, cfg.heatProtectionMaxTempC)
    }

    func testLegacyV13RuntimeStateWithRemovedSavingsKeysDecodesCleanly() throws {
        let legacyStateJSON = Data("""
        {
          "sailingHolding": true,
          "heatPaused": false,
          "estimatedCyclesSaved": 14.2,
          "protectedHoursOnAC": 788.5,
          "savingsTrackingSince": "2026-01-01T00:00:00Z",
          "lastCalibrationOutcome": "completed",
          "lastFiredScheduleOccurrences": { "sched-1": "2026-12-20-08-00" }
        }
        """.utf8)

        let sailingConfigJSON = Data("""
        {
          "enabled": true,
          "chargeLimitUI": 80,
          "sailingModeEnabled": true,
          "sailingDifference": 10
        }
        """.utf8)
        let harness = try DaemonTestHarness(
            preSeedConfig: sailingConfigJSON,
            preSeedRuntimeState: legacyStateJSON
        )
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        let status = try XCTUnwrap(resp.status)
        XCTAssertTrue(status.sailingHolding)
        XCTAssertEqual(status.lastCalibrationOutcome, .completed)
        XCTAssertEqual(status.lastFiredScheduleOccurrences["sched-1"], "2026-12-20-08-00")
    }

    func testAtomicConfigSaveReplacesSymlinkWithoutModifyingTarget() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoltGuardAtomicTest-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let victimURL = dir.appendingPathComponent("victim.txt")
        let sentinel = Data("UNTOUCHED".utf8)
        try sentinel.write(to: victimURL)

        let configURL = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: configURL, withDestinationURL: victimURL)

        try ConfigStore.save(VoltGuardConfig(chargeLimitUI: 75), configPath: configURL.path, supportDir: dir.path)
        XCTAssertEqual(try Data(contentsOf: victimURL), sentinel)

        let saved = try VoltGuardCodec.makeDecoder().decode(VoltGuardConfig.self, from: Data(contentsOf: configURL))
        XCTAssertEqual(saved.chargeLimitUI, 75)
    }

    func testConfigStoreSaveCreatesMissingSupportDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoltGuardDirTest-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent("nested", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let cfgPath = dir.appendingPathComponent("config.json").path
        try ConfigStore.save(VoltGuardConfig(chargeLimitUI: 85), configPath: cfgPath, supportDir: dir.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cfgPath))
        let loaded = ConfigStore.loadOrCreateDefault(configPath: cfgPath, supportDir: dir.path)
        XCTAssertEqual(loaded.chargeLimitUI, 85)
    }
}
