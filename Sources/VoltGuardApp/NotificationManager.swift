import Foundation
import UserNotifications
import VoltGuardCore

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var isAvailable: Bool = false
    @Published private(set) var lastError: String? = nil

    /// Wired by AppDelegate to open the popover when the user clicks a delivered VoltGuard notification.
    var onNotificationClicked: (() -> Void)?

    private var lastNotifiedMode: OperatingMode?
    private var lastNotifiedManualUnplug: Bool = false
    private var lastNotifiedManualPlugIn: Bool = false
    private var lastNotifiedTopUpFull: Bool = false

    override init() {
        // UNUserNotificationCenter requires a proper .app bundle with bundleIdentifier.
        let isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        self.isAvailable = isBundledApp
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
            refreshAuthorizationStatus()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show banners and play sound even while the Settings window or popover is active.
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.onNotificationClicked?()
        }
        completionHandler()
    }

    func refreshAuthorizationStatus() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.authorizationStatus = status
            }
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.authorizationStatus = status
            }
            guard status == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                let errMsg = error?.localizedDescription
                Task { @MainActor [weak self] in
                    if let errMsg {
                        self?.lastError = "Notification permission error: \(errMsg)"
                    } else if granted {
                        self?.lastError = nil
                    }
                    self?.refreshAuthorizationStatus()
                }
            }
        }
    }

    /// Evaluates state transitions between consecutive confirmed daemon snapshots and posts
    /// concise, actionable macOS user notifications when attention is genuinely needed.
    func processTransition(from previous: DaemonStatus?, to current: DaemonStatus) {
        guard isAvailable else { return }

        guard let prev = previous else {
            lastNotifiedMode = current.mode
            lastNotifiedManualUnplug = current.config.calibration.needsManualUnplug
            lastNotifiedManualPlugIn = current.config.calibration.needsManualPlugIn
            lastNotifiedTopUpFull = current.config.topUpActive && (current.telemetry.fullyCharged || current.telemetry.uiSoc >= 100)
            return
        }

        // 1. Forced discharge completed (reached target while discharging)
        if let prevTarget = prev.config.dischargeTargetUI,
           current.config.dischargeTargetUI == nil,
           current.telemetry.hasSocReading,
           current.telemetry.uiSoc <= prevTarget {
            post(
                id: "discharge-complete",
                title: "Discharge Target Reached",
                body: current.telemetry.externalConnected
                    ? "Battery reached \(current.telemetry.uiSoc)%. Normal charge limit restored."
                    : "Battery reached \(current.telemetry.uiSoc)%. Reconnect your power adapter to hold at your limit."
            )
        }

        // 2. Manual discharge requires unplugging power adapter
        if current.mode == .dischargingManualNeeded && lastNotifiedMode != .dischargingManualNeeded {
            let target = current.config.dischargeTargetUI ?? 50
            post(
                id: "discharge-unplug",
                title: "Unplug Power Adapter",
                body: "Disconnect your charger to discharge the battery down to \(target)%."
            )
        }

        // 3. Calibration manual unplug / reconnect / completion
        let cal = current.config.calibration
        let prevCal = prev.config.calibration
        if cal.needsManualUnplug && !lastNotifiedManualUnplug {
            post(
                id: "calibration-unplug",
                title: "Calibration: Unplug Power Adapter",
                body: "Step 3 of 6 requires discharging to 15%. Disconnect your power adapter to continue."
            )
        }
        if cal.needsManualPlugIn && !lastNotifiedManualPlugIn {
            post(
                id: "calibration-plugin",
                title: "Calibration: Reconnect Power Adapter",
                body: "Connect your power adapter now to continue calibration and recharge to 100%."
            )
        }
        if prevCal.isActive && !cal.isActive {
            switch current.lastCalibrationOutcome {
            case .completed:
                post(
                    id: "calibration-complete",
                    title: "Battery Calibration Complete",
                    body: "Calibration finished and your \(current.config.chargeLimitUI)% charge limit has been restored."
                )
            case .emergencyAborted:
                post(
                    id: "calibration-aborted",
                    title: "Calibration Stopped — Low Battery",
                    body: "Battery dropped to \(current.telemetry.uiSoc)% while unplugged. Connect power to recharge."
                )
            case .cancelled, .none:
                break
            }
        }

        // 4. Heat protection triggered / resumed
        if current.heatPaused && !prev.heatPaused {
            let tempText = VoltGuardFormatters.temperature(current.telemetry.temperatureC)
            post(
                id: "heat-paused",
                title: "Heat Protection Active",
                body: "Charging paused because battery temperature reached \(tempText)."
            )
        } else if !current.heatPaused && prev.heatPaused && current.config.enabled && current.config.heatProtectionEnabled {
            post(
                id: "heat-resumed",
                title: "Heat Protection Cleared",
                body: "Battery cooled down and normal charging control has resumed."
            )
        }

        // 5. Top Up reached 100% (latch once per Top Up session to prevent 99% <-> 100% oscillation spam)
        if !current.config.topUpActive {
            lastNotifiedTopUpFull = false
        } else if (current.telemetry.fullyCharged || current.telemetry.uiSoc >= 100) && !lastNotifiedTopUpFull {
            lastNotifiedTopUpFull = true
            post(
                id: "topup-complete",
                title: "Battery Charged to 100%",
                body: "Top Up is complete. Unplug or cancel to restore your \(current.config.chargeLimitUI)% limit."
            )
        }

        lastNotifiedMode = current.mode
        lastNotifiedManualUnplug = cal.needsManualUnplug
        lastNotifiedManualPlugIn = cal.needsManualPlugIn
    }

    private func post(id: String, title: String, body: String) {
        guard isAvailable else { return }
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: "com.voltguard.\(id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let errMsg = error?.localizedDescription else { return }
            Task { @MainActor [weak self] in
                self?.lastError = "Failed to deliver notification: \(errMsg)"
            }
        }
    }
}
