import XCTest
@testable import VoltGuardDaemonKit

final class DaemonSmokeTests: XCTestCase {
    func testDaemonConfigurationDefaults() {
        let cfg = DaemonConfiguration()
        XCTAssertEqual(cfg.socketMode, 0o666)
        XCTAssertTrue(cfg.enableSleepAssertions)
        XCTAssertTrue(cfg.enableDarwinNotify)
    }
}
