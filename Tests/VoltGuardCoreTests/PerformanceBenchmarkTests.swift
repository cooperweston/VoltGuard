import Foundation
import XCTest
@testable import VoltGuardCore

final class PerformanceBenchmarkTests: XCTestCase {
    private func makeBenchmarkStatus() -> DaemonStatus {
        let schedule = CoreTestSupport.makeSampleSchedule(name: "Weekday 80%")
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5,
            heatProtectionEnabled: true,
            schedules: [schedule]
        )
        let telemetry = BatteryTelemetry(
            timestamp: CoreTestSupport.baseDate,
            uiSoc: 78,
            rawSoc: 75,
            currentCapacityMah: 6051,
            maxCapacityMah: 7370,
            designCapacityMah: 8790,
            healthPercent: 83.8,
            cycleCount: 214,
            voltageMv: 12_263,
            amperageMa: 0,
            batteryPowerWatts: 0.0,
            systemPowerWatts: 60.6,
            adapterPowerWatts: 63.1,
            adapterRatedWatts: 94,
            adapterName: "96W USB-C Power Adapter",
            cellVoltagesMv: [4087, 4088, 4088],
            cellDeltaMv: 1,
            temperatureC: 36.2,
            thermistorTempsC: ["TB0T": 36.2, "TB1T": 35.5, "TB2T": 36.2],
            externalConnected: true,
            smcBclm: 77,
            smcCh0j: 0
        )
        return DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: 50482,
            uptimeSeconds: 2040,
            configRevision: 7,
            telemetry: telemetry,
            config: config,
            mode: .holdingOnAC,
            targetBclm: 77,
            ch0jCapability: .restrictedByOS,
            statusNote: "Holding at 80% on wall power (BCLM 77)."
        )
    }

    func testVoltGuardCodecRoundTripLatencyBound() throws {
        let response = IPCResponse(ok: true, status: makeBenchmarkStatus(), message: "OK")
        let iterations = 200
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            let encoded = VoltGuardCodec.encodeResponse(response)
            let decoded = try VoltGuardCodec.decodeResponse(from: encoded)
            XCTAssertTrue(decoded.ok)
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let meanMs = elapsedMs / Double(iterations)
        XCTAssertLessThan(meanMs, 5.0, "Codec encode+decode mean (\(meanMs) ms) exceeded 5 ms regression bound")
    }

    func testVoltGuardCodecEncodePerformanceMeasure() {
        let response = IPCResponse(ok: true, status: makeBenchmarkStatus(), message: "OK")
        measure {
            for _ in 0..<50 {
                _ = VoltGuardCodec.encodeResponse(response)
            }
        }
    }

    func testBatteryControllerEvaluatePerformanceBound() {
        let controller = BatteryController()
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5,
            heatProtectionEnabled: true,
            schedules: [CoreTestSupport.makeSampleSchedule()]
        )
        let telemetry = CoreTestSupport.makeTelemetry(uiSoc: 78, temperatureC: 36.2)
        let state = ControllerRuntimeState()
        let calendar = CoreTestSupport.utcCalendar()
        let iterations = 500
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            _ = controller.evaluate(
                telemetry: telemetry,
                config: config,
                state: state,
                ch0jCapability: .restrictedByOS,
                now: CoreTestSupport.baseDate,
                calendar: calendar
            )
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let meanMs = elapsedMs / Double(iterations)
        XCTAssertLessThan(meanMs, 2.0, "BatteryController.evaluate mean (\(meanMs) ms) exceeded 2 ms regression bound")
    }
}
