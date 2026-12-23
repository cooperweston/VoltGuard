import AppKit
import Foundation
import IOKit.ps
import notify
import ServiceManagement
import VoltGuardCore

@MainActor
final class VoltGuardViewModel {
    let menuBarModel = MenuBarDisplayModel()
    let headerModel = HeaderDisplayModel()
    let configModel = ConfigDisplayModel()
    let telemetryModel = TelemetryDisplayModel()
    let notificationManager = NotificationManager()

    var onOpenSettings: ((SettingsSection) -> Void)?

    // Authoritative confirmed status received from daemon (never mutated optimistically).
    var confirmedStatus: DaemonStatus?
    var localFallbackTelemetry: BatteryTelemetry?
    var connectionState: ConnectionState = .connecting
    var consecutiveFailures: Int = 0
    var lastConfirmedAt: Date?

    var isPopoverVisible: Bool = false
    var isSettingsWindowVisible: Bool = false
    var inFlightPollCount: Int = 0

    var mutationGeneration: UInt64 = 0
    var activeCommandError: Bool = false
    var sliderDebounceTask: Task<Void, Never>?

    // Disables macOS App Nap while the popover or Settings window is visible.
    private var visibleActivityToken: NSObjectProtocol?

    private var isLiveScrolling: Bool = false
    private var hasDeferredUpdate: Bool = false
    private var scrollSafetyTask: Task<Void, Never>?
    var updateCheckTask: Task<Void, Never>?

    let ipcConnection = VoltGuardIPCConnection()
    let ipcQueue = DispatchQueue(label: "com.voltguard.app.ipc", qos: .userInteractive)
    let localBatteryReader = BatteryReader()

    nonisolated(unsafe) var pollTask: Task<Void, Never>?
    var bannerClearTask: Task<Void, Never>?
    var pushDebounceTask: Task<Void, Never>?
    nonisolated(unsafe) var powerSourceRunLoopSource: CFRunLoopSource?
    nonisolated(unsafe) var notifyToken: Int32 = 0
    nonisolated(unsafe) var hasNotifyToken: Bool = false
    var lastPowerWakeupNs: UInt64 = 0

    static let showPercentageDefaultsKey = "showPercentageInMenuBar"
    static let showWattsDefaultsKey = "showWattsInMenuBar"
    static let powerMetricDefaultsKey = "menuBarPowerMetric"
    static let autoCheckUpdatesDefaultsKey = "automaticallyCheckForUpdates"
    static let dismissedUpdateTagDefaultsKey = "dismissedUpdateTag"
    static let legacyLaunchAgentLabel = "com.voltguard.app"

    static var legacyLaunchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(legacyLaunchAgentLabel).plist")
    }

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.showPercentageDefaultsKey) == nil {
            configModel.showPercentageInMenuBar = true
        } else {
            configModel.showPercentageInMenuBar = defaults.bool(forKey: Self.showPercentageDefaultsKey)
        }
        configModel.showWattsInMenuBar = defaults.bool(forKey: Self.showWattsDefaultsKey)
        if let rawMetric = defaults.string(forKey: Self.powerMetricDefaultsKey),
           let parsed = MenuBarPowerMetric(rawValue: rawMetric) {
            configModel.menuBarPowerMetric = parsed
        }
        if defaults.object(forKey: Self.autoCheckUpdatesDefaultsKey) == nil {
            configModel.automaticallyCheckForUpdates = true
        } else {
            configModel.automaticallyCheckForUpdates = defaults.bool(forKey: Self.autoCheckUpdatesDefaultsKey)
        }
        refreshLaunchAtLoginStatus()

        localFallbackTelemetry = localBatteryReader.readTelemetry(
            smc: nil,
            ch0jCapability: .unknown,
            strategy: .fast(knownBclm: nil, knownCh0j: nil, cachedThermistors: [:])
        )
        pushToActiveModels(forceAll: true)

        installPowerSourceNotification()
        installDaemonPushNotification()
        startPolling()
        if configModel.automaticallyCheckForUpdates {
            startPeriodicUpdateChecks()
        }
    }

    deinit {
        pollTask?.cancel()
        updateCheckTask?.cancel()
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            powerSourceRunLoopSource = nil
        }
        if hasNotifyToken {
            notify_cancel(notifyToken)
            hasNotifyToken = false
        }
        ipcConnection.closeConnection()
    }

    var config: VoltGuardConfig { confirmedStatus?.config ?? configModel.config }
    var currentStatus: DaemonStatus? { confirmedStatus }
    var isDaemonConnected: Bool { connectionState.isConnected }
    var showPercentageInMenuBar: Bool { configModel.showPercentageInMenuBar }
    var showWattsInMenuBar: Bool { configModel.showWattsInMenuBar }
    var menuBarPowerMetric: MenuBarPowerMetric { configModel.menuBarPowerMetric }

    func setPopoverVisible(_ visible: Bool, showDiagnostics: Bool = false) {
        if visible {
            headerModel.showInlineDiagnostics = showDiagnostics
        } else {
            headerModel.showInlineDiagnostics = false
            configModel.isEditingLimitSlider = false
        }
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        updateActivityAssertion()
        if visible {
            isLiveScrolling = false
            hasDeferredUpdate = false
            pushToActiveModels(forceAll: true)
            restartPolling(immediate: true)
        } else {
            isLiveScrolling = false
            hasDeferredUpdate = false
            scrollSafetyTask?.cancel()
            restartPolling(immediate: false)
        }
    }

    func setSettingsWindowVisible(_ visible: Bool) {
        guard isSettingsWindowVisible != visible else { return }
        isSettingsWindowVisible = visible
        updateActivityAssertion()
        if visible {
            refreshLaunchAtLoginStatus()
            notificationManager.refreshAuthorizationStatus()
            pushToActiveModels(forceAll: true)
            restartPolling(immediate: true)
        } else {
            restartPolling(immediate: false)
        }
    }

    private func updateActivityAssertion() {
        let needsActive = isPopoverVisible || isSettingsWindowVisible
        if needsActive && visibleActivityToken == nil {
            visibleActivityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "VoltGuard UI visible"
            )
        } else if !needsActive, let token = visibleActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            visibleActivityToken = nil
        }
    }

    func openSettings(section: SettingsSection = .general) {
        onOpenSettings?(section)
    }

    func setShowPercentageInMenuBar(_ show: Bool) {
        guard configModel.showPercentageInMenuBar != show else { return }
        configModel.showPercentageInMenuBar = show
        UserDefaults.standard.set(show, forKey: Self.showPercentageDefaultsKey)
        menuBarModel.onChange?()
    }

    func setShowWattsInMenuBar(_ show: Bool) {
        guard configModel.showWattsInMenuBar != show else { return }
        configModel.showWattsInMenuBar = show
        UserDefaults.standard.set(show, forKey: Self.showWattsDefaultsKey)
        menuBarModel.update(
            connectionState: connectionState,
            status: confirmedStatus,
            localFallback: localFallbackTelemetry,
            includeWatts: show,
            powerMetric: configModel.menuBarPowerMetric
        )
        if !isPopoverVisible && !isSettingsWindowVisible {
            restartPolling(immediate: false)
        }
    }

    func setMenuBarPowerMetric(_ metric: MenuBarPowerMetric) {
        guard configModel.menuBarPowerMetric != metric else { return }
        configModel.menuBarPowerMetric = metric
        UserDefaults.standard.set(metric.rawValue, forKey: Self.powerMetricDefaultsKey)
        menuBarModel.update(
            connectionState: connectionState,
            status: confirmedStatus,
            localFallback: localFallbackTelemetry,
            includeWatts: configModel.showWattsInMenuBar,
            powerMetric: metric
        )
    }

    func beginLiveScroll() {
        isLiveScrolling = true
        scrollSafetyTask?.cancel()
        scrollSafetyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.endLiveScroll()
        }
    }

    func endLiveScroll() {
        scrollSafetyTask?.cancel()
        scrollSafetyTask = nil
        guard isLiveScrolling else { return }
        isLiveScrolling = false
        if hasDeferredUpdate {
            hasDeferredUpdate = false
            pushToActiveModels(forceAll: false)
        }
    }

    func pushToActiveModels(forceAll: Bool) {
        menuBarModel.update(
            connectionState: connectionState,
            status: confirmedStatus,
            localFallback: localFallbackTelemetry,
            includeWatts: configModel.showWattsInMenuBar,
            powerMetric: configModel.menuBarPowerMetric
        )
        guard isPopoverVisible || isSettingsWindowVisible || forceAll else { return }

        if isLiveScrolling && !forceAll {
            hasDeferredUpdate = true
            return
        }

        headerModel.update(
            connectionState: connectionState,
            status: confirmedStatus,
            localFallback: localFallbackTelemetry
        )
        configModel.update(
            connectionState: connectionState,
            status: confirmedStatus
        )
        if isSettingsWindowVisible || headerModel.showInlineDiagnostics || forceAll {
            telemetryModel.update(
                connectionState: connectionState,
                status: confirmedStatus,
                localFallback: localFallbackTelemetry
            )
        }
    }
}
