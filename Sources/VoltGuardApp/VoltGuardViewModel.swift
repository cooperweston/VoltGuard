import AppKit
import Foundation
import IOKit.ps
import notify
import ServiceManagement
import SwiftUI
import VoltGuardCore

// MARK: - Fine-Grained Observable Display Models

@MainActor
final class MenuBarDisplayModel: ObservableObject {
    @Published var connectionState: ConnectionState = .connecting
    @Published var uiSoc: Int = 0
    @Published var mode: OperatingMode = .holdingOnAC
    @Published var limitUI: Int = 80
    @Published var limitEnabled: Bool = true
    @Published var percentageText: String = "--"
    @Published var wattsText: String? = nil
    @Published var tooltipText: String = "VoltGuard — Connecting…"
    @Published var accessibilityText: String = "VoltGuard battery monitor connecting"

    var onChange: (() -> Void)?

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?,
        includeWatts: Bool,
        powerMetric: MenuBarPowerMetric
    ) {
        let nextSoc: Int
        let nextMode: OperatingMode
        let nextLimit: Int
        let nextEnabled: Bool
        let nextPct: String
        let nextWatts: String?
        let nextTooltip: String
        let nextA11y: String

        if connectionState.isConnected, let status {
            let t = status.telemetry
            nextSoc = t.uiSoc
            nextMode = status.mode
            nextLimit = status.config.chargeLimitUI
            nextEnabled = status.config.enabled
            nextPct = t.hasSocReading ? VoltGuardFormatters.percent(t.uiSoc) : "--"

            if includeWatts {
                switch powerMetric {
                case .auto:
                    if abs(t.batteryPowerWatts) >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true)
                    } else if t.externalConnected, t.adapterPowerWatts >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.adapterPowerWatts)
                    } else if t.systemPowerWatts >= 0.3 {
                        nextWatts = VoltGuardFormatters.watts(t.systemPowerWatts)
                    } else {
                        nextWatts = VoltGuardFormatters.watts(0)
                    }
                case .battery:
                    nextWatts = VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true)
                case .adapter:
                    nextWatts = t.externalConnected ? VoltGuardFormatters.watts(t.adapterPowerWatts) : VoltGuardFormatters.watts(0)
                case .system:
                    nextWatts = VoltGuardFormatters.watts(t.systemPowerWatts)
                }
            } else {
                nextWatts = nil
            }

            let limitDesc = status.config.enabled ? "\(status.config.chargeLimitUI)% limit" : "limiter off"
            nextTooltip = "VoltGuard: \(nextPct), \(status.mode.shortStatusTitle.lowercased()) (\(limitDesc))"
            nextA11y = "VoltGuard, battery \(nextPct), \(status.mode.shortStatusTitle), \(limitDesc)"
        } else if case .connecting = connectionState {
            nextSoc = localFallback?.uiSoc ?? 50
            nextMode = .holdingOnAC
            nextLimit = 80
            nextEnabled = true
            nextPct = (localFallback?.hasSocReading == true) ? VoltGuardFormatters.percent(localFallback!.uiSoc) : "--"
            nextWatts = nil
            nextTooltip = "VoltGuard — Connecting to helper…"
            nextA11y = "VoltGuard connecting to battery helper"
        } else {
            nextSoc = localFallback?.uiSoc ?? 0
            nextMode = .disabled
            nextLimit = 100
            nextEnabled = false
            nextPct = (localFallback?.hasSocReading == true) ? VoltGuardFormatters.percent(localFallback!.uiSoc) : "--"
            nextWatts = nil
            nextTooltip = "VoltGuard — Helper unavailable"
            nextA11y = "VoltGuard helper unavailable"
        }

        var changed = false
        if self.connectionState != connectionState { self.connectionState = connectionState; changed = true }
        if self.uiSoc != nextSoc { self.uiSoc = nextSoc; changed = true }
        if self.mode != nextMode { self.mode = nextMode; changed = true }
        if self.limitUI != nextLimit { self.limitUI = nextLimit; changed = true }
        if self.limitEnabled != nextEnabled { self.limitEnabled = nextEnabled; changed = true }
        if self.percentageText != nextPct { self.percentageText = nextPct; changed = true }
        if self.wattsText != nextWatts { self.wattsText = nextWatts; changed = true }
        if self.tooltipText != nextTooltip { self.tooltipText = nextTooltip; changed = true }
        if self.accessibilityText != nextA11y { self.accessibilityText = nextA11y; changed = true }
        if changed {
            onChange?()
        }
    }
}

@MainActor
final class HeaderDisplayModel: ObservableObject {
    struct Snapshot: Equatable {
        var connectionState: ConnectionState = .connecting
        var mode: OperatingMode = .holdingOnAC
        var hasSocReading: Bool = true
        var uiSoc: Int = 0
        var rawSoc: Int = 0
        var liveBclm: Int? = nil
        var targetBclm: Int = 77
        var lastHardwareError: String? = nil
        var hasTemperatureReading: Bool = false
        var temperatureC: Double = 0
        var healthPercent: Double = 0
        var designCapacityMah: Int = 0
        var cycleCount: Int = 0
        var heatProtectionEnabled: Bool = true
        var heatMaxTempC: Double = 40
        var chargeLimitUI: Int = 80
        var limitEnabled: Bool = true
        var sailingModeEnabled: Bool = true
        var sailingLowerBound: Int = 75
        var externalConnected: Bool = false
        var isCharging: Bool = false
        var fullyCharged: Bool = false
        var adapterRatedWatts: Int = 0
        var adapterPowerWatts: Double = 0
        var systemPowerWatts: Double = 0
        var batteryPowerWatts: Double = 0
        var estimatedMinutesToLimit: Int? = nil
        var systemTimeRemainingMin: Int? = nil
        var ch0jCapability: CH0JCapability = .unknown
        var chargeControlBackend: ChargeControlBackend = .intelBCLM
        var adapterCutoffKey: AdapterCutoffKey? = nil
        var chargingInhibited: Bool = false
        var firmwareLower: Int? = nil
        var firmwareUpper: Int? = nil
        var cellDeltaMv: Int = 0
        var cellCount: Int = 0
        var localFallbackSoc: Int? = nil
        var localFallbackExternal: Bool = false
    }

    @Published var snapshot = Snapshot()
    @Published var isBusy: Bool = false
    @Published var errorMessage: String? = nil
    @Published var statusBannerMessage: String? = nil
    @Published var showInlineDiagnostics: Bool = false
    @Published var manualDischargeReachedTarget: Int? = nil

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?
    ) {
        var next = Snapshot()
        next.connectionState = connectionState
        if let local = localFallback, local.hasSocReading {
            next.localFallbackSoc = local.uiSoc
            next.localFallbackExternal = local.externalConnected
        }
        if let status {
            let t = status.telemetry
            let c = status.config
            next.mode = status.mode
            next.hasSocReading = t.hasSocReading
            next.uiSoc = t.uiSoc
            next.rawSoc = t.rawSoc
            next.liveBclm = t.smcBclm
            next.targetBclm = status.targetBclm
            next.lastHardwareError = status.lastHardwareError
            next.hasTemperatureReading = t.hasTemperatureReading
            next.temperatureC = (t.temperatureC * 10.0).rounded() / 10.0
            next.healthPercent = (t.healthPercent * 10.0).rounded() / 10.0
            next.designCapacityMah = t.designCapacityMah
            next.cycleCount = t.cycleCount
            next.heatProtectionEnabled = c.heatProtectionEnabled
            next.heatMaxTempC = c.heatProtectionMaxTempC
            next.chargeLimitUI = c.chargeLimitUI
            next.limitEnabled = c.enabled
            next.sailingModeEnabled = c.sailingModeEnabled
            next.sailingLowerBound = c.sailingLowerBound()
            next.externalConnected = t.externalConnected
            next.isCharging = t.isCharging
            next.fullyCharged = t.fullyCharged
            next.adapterRatedWatts = t.adapterRatedWatts
            next.adapterPowerWatts = (t.adapterPowerWatts * 10.0).rounded() / 10.0
            next.systemPowerWatts = (t.systemPowerWatts * 10.0).rounded() / 10.0
            next.batteryPowerWatts = (t.batteryPowerWatts * 10.0).rounded() / 10.0
            next.estimatedMinutesToLimit = c.enabled && !c.topUpActive && c.chargeLimitUI < 100
                ? VoltGuardFormatters.estimatedMinutesToLimit(telemetry: t, limitUI: c.chargeLimitUI)
                : nil
            next.systemTimeRemainingMin = t.timeRemainingMin
            next.ch0jCapability = status.ch0jCapability
            next.chargeControlBackend = status.chargeControlBackend
            next.adapterCutoffKey = status.adapterCutoffKey
            next.chargingInhibited = status.chargingInhibited
            next.firmwareLower = t.smcFirmwareLower
            next.firmwareUpper = t.smcFirmwareUpper
            next.cellDeltaMv = t.cellDeltaMv
            next.cellCount = t.cellVoltagesMv.count
        }
        if snapshot != next {
            snapshot = next
        }
    }
}

/// Scoped state for Charge Limit, Controls, Schedules, and Settings views.
/// Does not republish on high-frequency watt/uptime ticks.
@MainActor
final class ConfigDisplayModel: ObservableObject {
    @Published var connectionState: ConnectionState = .connecting
    @Published var config: VoltGuardConfig = VoltGuardConfig()
    @Published var mode: OperatingMode = .holdingOnAC
    @Published var ch0jCapability: CH0JCapability = .unknown
    @Published var chargeControlBackend: ChargeControlBackend = .intelBCLM
    @Published var adapterCutoffKey: AdapterCutoffKey? = nil
    @Published var supportedNativeLimits: [Int] = []
    @Published var sailingHolding: Bool = false
    @Published var heatPaused: Bool = false
    @Published var uiSoc: Int = 0
    @Published var externalConnected: Bool = false
    @Published var roundedTempC: Double = 0
    @Published var launchAtLoginStatus: SMAppService.Status = .notRegistered
    @Published var showPercentageInMenuBar: Bool = true
    @Published var showWattsInMenuBar: Bool = false
    @Published var menuBarPowerMetric: MenuBarPowerMetric = .auto
    @Published var sliderLimit: Double = 80
    @Published var isEditingLimitSlider: Bool = false
    @Published var pendingLimitCommit: Int? = nil
    @Published var lastFiredScheduleOccurrences: [String: String] = [:]
    @Published var installingUpdate = false
    @Published var availableUpdate: ReleaseUpdateInfo? = nil
    @Published var isCheckingForUpdates: Bool = false
    @Published var lastUpdateCheckMessage: String? = nil
    @Published var updateBannerDismissed: Bool = false
    @Published var automaticallyCheckForUpdates: Bool = true

    var isConnected: Bool { connectionState.isConnected }

    var launchAtLoginEnabled: Bool {
        launchAtLoginStatus == .enabled || launchAtLoginStatus == .requiresApproval
    }

    var effectivePreviewBclm: Int {
        let limit = Int(sliderLimit.rounded())
        if limit >= 100 { return 100 }
        return max(10, min(100, limit - config.hardwareOffset))
    }

    func update(connectionState: ConnectionState, status: DaemonStatus?) {
        if self.connectionState != connectionState {
            self.connectionState = connectionState
        }
        guard let status else { return }

        if config != status.config { config = status.config }
        if mode != status.mode { mode = status.mode }
        if ch0jCapability != status.ch0jCapability { ch0jCapability = status.ch0jCapability }
        if chargeControlBackend != status.chargeControlBackend { chargeControlBackend = status.chargeControlBackend }
        if adapterCutoffKey != status.adapterCutoffKey { adapterCutoffKey = status.adapterCutoffKey }
        if supportedNativeLimits != status.supportedNativeLimits { supportedNativeLimits = status.supportedNativeLimits }
        if sailingHolding != status.sailingHolding { sailingHolding = status.sailingHolding }
        if heatPaused != status.heatPaused { heatPaused = status.heatPaused }
        if uiSoc != status.telemetry.uiSoc { uiSoc = status.telemetry.uiSoc }
        if externalConnected != status.telemetry.externalConnected { externalConnected = status.telemetry.externalConnected }

        let nextTemp = (status.telemetry.temperatureC * 10.0).rounded() / 10.0
        if roundedTempC != nextTemp { roundedTempC = nextTemp }
        if lastFiredScheduleOccurrences != status.lastFiredScheduleOccurrences {
            lastFiredScheduleOccurrences = status.lastFiredScheduleOccurrences
        }

        if !isEditingLimitSlider {
            if let pending = pendingLimitCommit {
                if status.config.chargeLimitUI == pending {
                    pendingLimitCommit = nil
                    sliderLimit = Double(pending)
                }
            } else {
                let nextSlider = Double(status.config.chargeLimitUI)
                if sliderLimit != nextSlider { sliderLimit = nextSlider }
            }
        }
    }
}

/// Scoped state for Battery Details & Diagnostics views.
@MainActor
final class TelemetryDisplayModel: ObservableObject {
    struct Snapshot: Equatable {
        var connectionState: ConnectionState = .connecting
        var telemetry: BatteryTelemetry = BatteryTelemetry(timestamp: Date(timeIntervalSinceReferenceDate: 0))
        var heatProtectionEnabled: Bool = true
        var heatMaxTempC: Double = 40.0
        var ch0jCapability: CH0JCapability = .unknown
        var chargeControlBackend: ChargeControlBackend = .intelBCLM
        var adapterCutoffKey: AdapterCutoffKey? = nil
        var supportedNativeLimits: [Int] = []
        var targetBclm: Int? = nil
        var lastAppliedBclm: Int? = nil
        var lastHardwareError: String? = nil
        var daemonVersion: String? = nil
        var daemonPid: Int32 = 0
        var uptimeSeconds: Int = 0
        var chargeLimitUI: Int = 80
        var limitEnabled: Bool = true
        var topUpActive: Bool = false
        var isReadOnlyFallback: Bool = false
        var estimatedCyclesSaved: Double = 0
        var protectedHoursOnAC: Double = 0
        var savingsTrackingSince: Date? = nil
    }

    @Published var snapshot = Snapshot()
    @Published var lastUpdatedAt: Date? = nil
    @Published var isBusy: Bool = false

    func update(
        connectionState: ConnectionState,
        status: DaemonStatus?,
        localFallback: BatteryTelemetry?
    ) {
        var next = Snapshot()
        next.connectionState = connectionState
        if connectionState.isConnected, let status {
            var t = status.telemetry
            let ts = t.timestamp
            t.timestamp = Date(timeIntervalSinceReferenceDate: 0)
            next.telemetry = t
            next.heatProtectionEnabled = status.config.heatProtectionEnabled
            next.heatMaxTempC = status.config.heatProtectionMaxTempC
            next.ch0jCapability = status.ch0jCapability
            next.chargeControlBackend = status.chargeControlBackend
            next.adapterCutoffKey = status.adapterCutoffKey
            next.supportedNativeLimits = status.supportedNativeLimits
            next.targetBclm = status.targetBclm
            next.lastAppliedBclm = status.lastAppliedBclm
            next.lastHardwareError = status.lastHardwareError
            next.daemonVersion = status.daemonVersion
            next.daemonPid = status.daemonPid
            next.uptimeSeconds = status.uptimeSeconds
            next.chargeLimitUI = status.config.chargeLimitUI
            next.limitEnabled = status.config.enabled
            next.topUpActive = status.config.topUpActive
            next.isReadOnlyFallback = false
            next.estimatedCyclesSaved = status.estimatedCyclesSaved
            next.protectedHoursOnAC = status.protectedHoursOnAC
            next.savingsTrackingSince = status.savingsTrackingSince
            lastUpdatedAt = ts
        } else if let fallback = localFallback {
            var t = fallback
            let ts = t.timestamp
            t.timestamp = Date(timeIntervalSinceReferenceDate: 0)
            next.telemetry = t
            next.daemonVersion = status?.daemonVersion
            next.targetBclm = status?.targetBclm
            next.lastAppliedBclm = status?.lastAppliedBclm
            next.isReadOnlyFallback = true
            lastUpdatedAt = ts
        }
        if snapshot != next {
            snapshot = next
        }
    }
}

// MARK: - Main Coordinator / ViewModel

@MainActor
final class VoltGuardViewModel {
    let menuBarModel = MenuBarDisplayModel()
    let headerModel = HeaderDisplayModel()
    let configModel = ConfigDisplayModel()
    let telemetryModel = TelemetryDisplayModel()
    let notificationManager = NotificationManager()

    /// Callbacks wired by AppDelegate for window management.
    var onOpenSettings: ((SettingsSection) -> Void)?

    /// Authoritative confirmed status received from daemon (never mutated optimistically).
    private var confirmedStatus: DaemonStatus?
    private var localFallbackTelemetry: BatteryTelemetry?
    private var connectionState: ConnectionState = .connecting
    private var consecutiveFailures: Int = 0
    private var lastConfirmedAt: Date?

    private var isPopoverVisible: Bool = false
    private var isSettingsWindowVisible: Bool = false
    private var inFlightPollCount: Int = 0

    /// Monotonic generation counter to discard stale in-flight polls after user mutations.
    private var mutationGeneration: UInt64 = 0
    private var activeCommandError: Bool = false
    private var sliderDebounceTask: Task<Void, Never>?

    /// Disables macOS App Nap while popover is open (without excessive `.latencyCritical` energy draw).
    private var visibleActivityToken: NSObjectProtocol?

    private var isLiveScrolling: Bool = false
    private var hasDeferredUpdate: Bool = false
    private var scrollSafetyTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?

    private let ipcConnection = VoltGuardIPCConnection()
    private let sharedMemory = SharedMemoryReader()
    private let ipcQueue = DispatchQueue(label: "com.voltguard.app.ipc", qos: .userInteractive)
    private let localBatteryReader = BatteryReader()

    private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?
    private nonisolated(unsafe) var powerSourceRunLoopSource: CFRunLoopSource?
    private nonisolated(unsafe) var notifyToken: Int32 = 0
    private nonisolated(unsafe) var hasNotifyToken: Bool = false
    private var lastPowerWakeupNs: UInt64 = 0
    private var lastObservedShmSeq: UInt64 = 0

    static let showPercentageDefaultsKey = "showPercentageInMenuBar"
    static let showWattsDefaultsKey = "showWattsInMenuBar"
    static let powerMetricDefaultsKey = "menuBarPowerMetric"
    static let autoCheckUpdatesDefaultsKey = "automaticallyCheckForUpdates"
    static let dismissedUpdateTagDefaultsKey = "dismissedUpdateTag"
    private static let legacyLaunchAgentLabel = "com.voltguard.app"

    private static var legacyLaunchAgentURL: URL {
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

        // Seed immediate status from zero-syscall mmap snapshot if daemon is already live;
        // otherwise seed read-only local SoC so the menu bar never flashes 0% while connecting.
        if let (snap, status) = sharedMemory.readStatus(maxAgeNs: 45_000_000_000) {
            lastObservedShmSeq = snap.seq
            handleConfirmedStatus(status)
        } else {
            localFallbackTelemetry = localBatteryReader.readTelemetry(smc: nil, ch0jCapability: .unknown, strategy: .fast(knownBclm: nil, knownCh0j: nil, cachedThermistors: [:]))
            pushToActiveModels(forceAll: true)
        }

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
        sharedMemory.close()
        ipcConnection.closeConnection()
    }

    // MARK: - Current Snapshot Accessors

    var config: VoltGuardConfig {
        confirmedStatus?.config ?? configModel.config
    }

    var currentStatus: DaemonStatus? {
        confirmedStatus
    }

    var isDaemonConnected: Bool {
        connectionState.isConnected
    }

    var showPercentageInMenuBar: Bool { configModel.showPercentageInMenuBar }
    var showWattsInMenuBar: Bool { configModel.showWattsInMenuBar }
    var menuBarPowerMetric: MenuBarPowerMetric { configModel.menuBarPowerMetric }

    // MARK: - Software Updates

    func setAutomaticallyCheckForUpdates(_ enabled: Bool) {
        configModel.automaticallyCheckForUpdates = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoCheckUpdatesDefaultsKey)
        if enabled {
            startPeriodicUpdateChecks()
        } else {
            updateCheckTask?.cancel()
            updateCheckTask = nil
        }
    }

    private func startPeriodicUpdateChecks() {
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
            // Wait briefly after launch so startup stays instant and quiet.
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            while !Task.isCancelled {
                await self?.performUpdateCheck(manual: false)
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    func checkForUpdates(manual: Bool) {
        Task { [weak self] in
            await self?.performUpdateCheck(manual: manual)
        }
    }

    private func performUpdateCheck(manual: Bool) async {
        guard !configModel.isCheckingForUpdates else { return }
        configModel.isCheckingForUpdates = true
        if manual {
            configModel.lastUpdateCheckMessage = nil
        }
        defer {
            configModel.isCheckingForUpdates = false
        }

        do {
            let info = try await UpdateChecker.fetchLatestRelease()
            if info.isUpdateAvailable {
                let dismissedTag = UserDefaults.standard.string(forKey: Self.dismissedUpdateTagDefaultsKey)
                configModel.availableUpdate = info
                configModel.updateBannerDismissed = (dismissedTag == info.tagName)
                configModel.lastUpdateCheckMessage = "v\(info.latestVersion) available"
            } else {
                configModel.availableUpdate = nil
                configModel.updateBannerDismissed = false
                configModel.lastUpdateCheckMessage = "Up to date"
            }
        } catch {
            if manual {
                configModel.lastUpdateCheckMessage = error.localizedDescription
            }
        }
    }

    func installUpdate() {
        guard let update = configModel.availableUpdate, !configModel.installingUpdate else { return }
        configModel.installingUpdate = true
        Task {
            defer { configModel.installingUpdate = false }
            do {
                try await UpdateInstaller.install(update)
            } catch {
                let alert = NSAlert()
                alert.messageText = "VoltGuard could not update"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    func dismissUpdateBanner() {
        configModel.updateBannerDismissed = true
        if let tag = configModel.availableUpdate?.tagName {
            UserDefaults.standard.set(tag, forKey: Self.dismissedUpdateTagDefaultsKey)
        }
    }

    // MARK: - Popover, Settings Window, Menu Bar & Scroll Lifecycle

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

    private func pushToActiveModels(forceAll: Bool) {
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

    // MARK: - Event-Driven IOKit Power Source & Daemon Push Notifications

    private func installPowerSourceNotification() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource(appPowerSourceCallback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            self.powerSourceRunLoopSource = src
        }
    }

    private func installDaemonPushNotification() {
        var token: Int32 = 0
        let status = notify_register_dispatch(
            VoltGuardPaths.statusChangedNotification,
            &token,
            DispatchQueue.main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDaemonStatusPush()
            }
        }
        if status == NOTIFY_STATUS_OK {
            self.notifyToken = token
            self.hasNotifyToken = true
        }
    }

    private func handleDaemonStatusPush() {
        // Zero-syscall mmap SeqLock read (~6 µs) whenever voltguardd publishes a meaningful state transition.
        if let (snap, status) = sharedMemory.readStatus(maxAgeNs: 45_000_000_000) {
            if snap.seq != lastObservedShmSeq {
                lastObservedShmSeq = snap.seq
                handleConfirmedStatus(status)
            }
        }
    }

    fileprivate func handlePowerSourceNotification() {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs &- lastPowerWakeupNs >= 150_000_000 else { return }
        lastPowerWakeupNs = nowNs
        Task { [weak self] in
            await self?.pollOnce()
        }
    }

    // MARK: - Adaptive Event-Driven Polling

    private var currentPollIntervalNs: UInt64 {
        if isPopoverVisible || isSettingsWindowVisible {
            return 2_000_000_000
        }
        if configModel.showWattsInMenuBar {
            return 3_000_000_000
        }
        // When idle with watts hidden, daemon push notifications + mmap deliver instant updates;
        // this 30s interval only serves as a lightweight liveness check.
        return 30_000_000_000
    }

    func startPolling() {
        restartPolling(immediate: true)
    }

    private func restartPolling(immediate: Bool) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            if immediate {
                guard let self else { return }
                await self.pollOnce()
            }
            while !Task.isCancelled {
                guard let intervalNs = self?.currentPollIntervalNs else { break }
                try? await Task.sleep(nanoseconds: intervalNs)
                if Task.isCancelled { break }
                guard let self else { break }
                await self.pollOnce()
            }
        }
    }

    func refreshNow() {
        Task {
            setBusy(true)
            defer { setBusy(false) }
            await pollOnce(forceFull: true)
        }
    }

    private func pollOnce(forceFull: Bool = false) async {
        // Coalesce overlapping polls unless explicitly forced
        if inFlightPollCount > 0 && !forceFull { return }
        inFlightPollCount += 1
        defer { inFlightPollCount = max(0, inFlightPollCount - 1) }

        let startGen = mutationGeneration
        let needFullStatus = forceFull
            || isPopoverVisible
            || isSettingsWindowVisible
            || headerModel.showInlineDiagnostics
        let needPowerOnly = !needFullStatus
            && configModel.showWattsInMenuBar
            && configModel.menuBarPowerMetric != .battery
        let needLiveBatteryWatts = !needFullStatus
            && !needPowerOnly
            && configModel.showWattsInMenuBar

        // Fast zero-syscall mmap read path:
        // 1. Idle menu-bar status (watts hidden): read directly from shared memory if alive & fresh (<=45s).
        // 2. Menu-bar battery watts visible (windows closed): only reuse shared memory if <=2s old so
        //    3-second watt polls stay fresh instead of showing a 30s steady-state daemon snapshot.
        // 3. Full status (non-forced): reuse shared memory directly if full SMC snapshot is <1.5s old.
        if !forceFull {
            if !needFullStatus && !needPowerOnly {
                let maxAgeNs: UInt64 = needLiveBatteryWatts ? 2_000_000_000 : 45_000_000_000
                if let (snap, status) = sharedMemory.readStatus(maxAgeNs: maxAgeNs) {
                    lastObservedShmSeq = snap.seq
                    handleConfirmedStatus(status)
                    return
                }
            } else if needFullStatus {
                if let (snap, status) = sharedMemory.readStatus(
                    maxAgeNs: 5_000_000_000,
                    requireFreshFullSMC: true,
                    fullSMCTTLNs: 1_500_000_000
                ) {
                    lastObservedShmSeq = snap.seq
                    handleConfirmedStatus(status)
                    return
                }
            }
        }

        let command: IPCCommand = needFullStatus
            ? .getStatus
            : (needPowerOnly ? .getMenuBarPowerStatus : .getMenuBarStatus)

        let result = await sendIPC(command)
        guard startGen == mutationGeneration else { return }

        switch result {
        case .success(let response):
            if response.ok, let newStatus = response.status {
                handleConfirmedStatus(newStatus)
            } else {
                handleTransportFailure(response.error ?? "Helper returned an error.")
            }
        case .failure(let error):
            handleTransportFailure(error.localizedDescription)
        }
    }

    private func handleConfirmedStatus(_ newStatus: DaemonStatus) {
        let previous = confirmedStatus
        confirmedStatus = newStatus
        consecutiveFailures = 0
        lastConfirmedAt = Date()
        connectionState = .connected

        // Track manual discharge completion so the user gets a persistent reconnect prompt on battery
        if let prevTarget = previous?.config.dischargeTargetUI,
           newStatus.config.dischargeTargetUI == nil,
           newStatus.telemetry.hasSocReading,
           newStatus.telemetry.uiSoc <= prevTarget,
           !newStatus.telemetry.externalConnected {
            headerModel.manualDischargeReachedTarget = prevTarget
        } else if newStatus.telemetry.externalConnected {
            headerModel.manualDischargeReachedTarget = nil
        }

        notificationManager.processTransition(from: previous, to: newStatus)
        if !activeCommandError && headerModel.errorMessage != nil && newStatus.lastHardwareError == nil {
            headerModel.errorMessage = nil
        }
        pushToActiveModels(forceAll: false)
    }

    private func handleTransportFailure(_ message: String, isUserMutation: Bool = false) {
        consecutiveFailures += 1
        // Read local IOKit fallback so UI never displays fabricated 0% / 0 mAh metrics
        localFallbackTelemetry = localBatteryReader.readTelemetry(
            smc: nil,
            ch0jCapability: .unknown,
            strategy: .fast(knownBclm: nil, knownCh0j: nil, cachedThermistors: [:])
        )

        // Two-failure hysteresis for background polls prevents transient timeouts from flashing Offline,
        // while explicit user mutations surface feedback immediately so clicks never appear silently dropped.
        if let last = lastConfirmedAt, consecutiveFailures < 2 {
            connectionState = .reconnecting(lastUpdated: last)
            if isUserMutation {
                activeCommandError = true
                headerModel.errorMessage = "Could not reach VoltGuard helper: \(message)"
            }
        } else {
            connectionState = .unavailable(message: message)
            activeCommandError = isUserMutation
            headerModel.errorMessage = message
        }
        pushToActiveModels(forceAll: false)
    }

    // MARK: - IPC Execution (Granular Mutations, Generation Guard)

    private func sendIPC(_ command: IPCCommand) async -> Result<IPCResponse, Error> {
        let conn = self.ipcConnection
        let queue = self.ipcQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                do {
                    let response = try conn.send(command)
                    continuation.resume(returning: .success(response))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        if headerModel.isBusy != busy { headerModel.isBusy = busy }
        if telemetryModel.isBusy != busy { telemetryModel.isBusy = busy }
    }

    @discardableResult
    private func perform(
        _ command: IPCCommand,
        showMessage: Bool = false,
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) -> Task<Void, Never> {
        mutationGeneration &+= 1
        let myGen = mutationGeneration

        return Task {
            let busyTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                self?.setBusy(true)
            }
            defer {
                busyTask.cancel()
                if myGen == mutationGeneration {
                    setBusy(false)
                }
            }

            let result = await sendIPC(command)
            let isLatest = (myGen == mutationGeneration)

            switch result {
            case .success(let response):
                if let newStatus = response.status,
                   isLatest || confirmedStatus == nil || newStatus.configRevision >= (confirmedStatus?.configRevision ?? 0) {
                    handleConfirmedStatus(newStatus)
                }
                if response.ok {
                    if isLatest {
                        activeCommandError = false
                        if headerModel.errorMessage != nil { headerModel.errorMessage = nil }
                    }
                    if response.status == nil && isLatest {
                        await pollOnce(forceFull: true)
                    }
                    if showMessage, isLatest, let msg = response.message, !msg.isEmpty {
                        showTransientBanner(msg)
                    }
                    onComplete?(true)
                } else {
                    if isLatest {
                        configModel.pendingLimitCommit = nil
                        activeCommandError = true
                        headerModel.errorMessage = response.error ?? "Command failed."
                        if response.status == nil {
                            await pollOnce(forceFull: true)
                        }
                    }
                    onComplete?(false)
                }
            case .failure(let error):
                if isLatest {
                    configModel.pendingLimitCommit = nil
                    handleTransportFailure(error.localizedDescription, isUserMutation: true)
                }
                onComplete?(false)
            }
        }
    }

    private func patchConfig(_ patch: ConfigPatch, showMessage: Bool = false) {
        perform(.patchConfig(patch), showMessage: showMessage)
    }

    private func showTransientBanner(_ message: String) {
        headerModel.statusBannerMessage = message
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.headerModel.statusBannerMessage = nil
        }
    }

    func dismissNotices() {
        activeCommandError = false
        headerModel.errorMessage = nil
        headerModel.statusBannerMessage = nil
        headerModel.manualDischargeReachedTarget = nil
    }

    // MARK: - Charge & Mode Actions

    func cancelSliderDebounce() {
        sliderDebounceTask?.cancel()
        sliderDebounceTask = nil
    }

    /// Unified debounced commit for keyboard arrows / VoiceOver slider adjustments across both
    /// the popover and the Settings window. Always cancels pending work before guards.
    func scheduleKeyboardSliderCommit(for value: Double) {
        cancelSliderDebounce()
        guard !configModel.isEditingLimitSlider,
              connectionState.isConnected,
              config.enabled,
              !config.calibration.isActive else {
            return
        }
        let target = max(VoltGuardConfig.Limits.chargeLimitRange.lowerBound,
                         min(VoltGuardConfig.Limits.chargeLimitRange.upperBound, Int(value.rounded())))
        guard target != config.chargeLimitUI && target != configModel.pendingLimitCommit else {
            return
        }
        sliderDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            guard !self.configModel.isEditingLimitSlider,
                  self.connectionState.isConnected,
                  self.config.enabled,
                  !self.config.calibration.isActive else {
                return
            }
            let currentTarget = max(
                VoltGuardConfig.Limits.chargeLimitRange.lowerBound,
                min(VoltGuardConfig.Limits.chargeLimitRange.upperBound, Int(self.configModel.sliderLimit.rounded()))
            )
            guard currentTarget == target,
                  currentTarget != self.config.chargeLimitUI,
                  currentTarget != self.configModel.pendingLimitCommit else {
                return
            }
            self.setChargeLimit(currentTarget)
        }
    }

    func commitSliderValue(_ value: Double) {
        cancelSliderDebounce()
        let target = max(VoltGuardConfig.Limits.chargeLimitRange.lowerBound,
                         min(VoltGuardConfig.Limits.chargeLimitRange.upperBound, Int(value.rounded())))
        guard target != config.chargeLimitUI && target != configModel.pendingLimitCommit else {
            return
        }
        setChargeLimit(target)
    }

    func setChargeLimit(_ limit: Int) {
        cancelSliderDebounce()
        let clamped = max(VoltGuardConfig.Limits.chargeLimitRange.lowerBound,
                          min(VoltGuardConfig.Limits.chargeLimitRange.upperBound, limit))
        configModel.sliderLimit = Double(clamped)
        configModel.pendingLimitCommit = clamped
        perform(.setChargeLimit(clamped)) { [weak self] ok in
            guard let self else { return }
            if self.configModel.pendingLimitCommit == clamped {
                self.configModel.pendingLimitCommit = nil
            }
            if !ok, let confirmed = self.confirmedStatus?.config.chargeLimitUI {
                self.configModel.sliderLimit = Double(confirmed)
            }
        }
    }

    func toggleTopUp() {
        let next = !config.topUpActive
        if next { notificationManager.requestAuthorizationIfNeeded() }
        perform(.setTopUp(next))
    }

    func setTopUp(_ enabled: Bool) {
        if enabled { notificationManager.requestAuthorizationIfNeeded() }
        perform(.setTopUp(enabled))
    }

    func togglePauseCharging() {
        perform(.setPauseCharging(!config.pauseChargingActive))
    }

    func setPauseCharging(_ enabled: Bool) {
        perform(.setPauseCharging(enabled))
    }

    func startDischarge(target: Int) {
        let clamped = max(VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
                          min(VoltGuardConfig.Limits.dischargeTargetRange.upperBound, target))
        notificationManager.requestAuthorizationIfNeeded()
        headerModel.manualDischargeReachedTarget = nil
        perform(.startDischarge(clamped), showMessage: true)
    }

    func stopDischarge() {
        headerModel.manualDischargeReachedTarget = nil
        perform(.stopDischarge)
    }

    // MARK: - Charge Window (Sailing) & Heat Protection (Granular Patch)

    func toggleSailing(enabled: Bool) {
        patchConfig(ConfigPatch(sailingModeEnabled: enabled))
    }

    func setSailingDifference(_ diff: Int) {
        let clamped = max(VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound,
                          min(VoltGuardConfig.Limits.sailingDifferenceRange.upperBound, diff))
        patchConfig(ConfigPatch(sailingDifference: clamped))
    }

    func setSailingLowerBound(_ lower: Int) {
        let cfg = config
        let clampedLower = max(
            VoltGuardConfig.Limits.sailingMinLowerBound,
            min(cfg.maxSailingLowerBound(), lower)
        )
        let derivedDiff = max(
            VoltGuardConfig.Limits.sailingDifferenceRange.lowerBound,
            min(VoltGuardConfig.Limits.sailingDifferenceRange.upperBound, cfg.chargeLimitUI - clampedLower)
        )
        patchConfig(ConfigPatch(
            sailingDifference: derivedDiff,
            sailingLowerBoundUI: clampedLower
        ))
    }

    func toggleHeatProtection(enabled: Bool) {
        if enabled { notificationManager.requestAuthorizationIfNeeded() }
        patchConfig(ConfigPatch(heatProtectionEnabled: enabled))
    }

    func setHeatThresholds(maxC: Double, resumeC: Double) {
        let clampedMax = max(VoltGuardConfig.Limits.heatMaxTempRange.lowerBound,
                             min(VoltGuardConfig.Limits.heatMaxTempRange.upperBound, maxC))
        let clampedResume = max(VoltGuardConfig.Limits.heatResumeMinTemp,
                                min(clampedMax - 1.0, resumeC))
        patchConfig(ConfigPatch(
            heatProtectionMaxTempC: clampedMax,
            heatProtectionResumeTempC: clampedResume
        ))
    }

    func setTopUpAutoRevertMinutes(_ minutes: Int) {
        let clamped = max(VoltGuardConfig.Limits.topUpAutoRevertMinutesRange.lowerBound,
                          min(VoltGuardConfig.Limits.topUpAutoRevertMinutesRange.upperBound, minutes))
        patchConfig(ConfigPatch(topUpAutoRevertMinutes: clamped))
    }

    // MARK: - Calibration

    func startCalibration(holdMinutes: Int) {
        notificationManager.requestAuthorizationIfNeeded()
        let seconds = max(60, holdMinutes * 60)
        perform(.startCalibration(holdSeconds: seconds), showMessage: true)
    }

    func stopCalibration() {
        perform(.stopCalibration, showMessage: true)
    }

    // MARK: - Schedules (Granular Atomic Commands)

    func upsertSchedule(_ schedule: ChargeSchedule, completion: (@MainActor (Bool) -> Void)? = nil) {
        perform(.upsertSchedule(schedule), onComplete: completion)
    }

    func toggleSchedule(id: UUID, enabled: Bool) {
        perform(.toggleSchedule(id: id, enabled: enabled))
    }

    func deleteSchedule(id: UUID) {
        perform(.deleteSchedule(id: id))
    }

    // MARK: - Settings & Diagnostics

    func setHardwareOffset(_ offset: Int) {
        let clamped = max(VoltGuardConfig.Limits.hardwareOffsetRange.lowerBound,
                          min(VoltGuardConfig.Limits.hardwareOffsetRange.upperBound, offset))
        patchConfig(ConfigPatch(hardwareOffset: clamped))
    }

    func setEnabled(_ enabled: Bool) {
        patchConfig(ConfigPatch(enabled: enabled))
    }

    func setEnforceOnSleepWake(_ enabled: Bool) {
        patchConfig(ConfigPatch(enforceOnSleepWake: enabled))
    }

    func setPreventSleepDuringActiveOps(_ enabled: Bool) {
        patchConfig(ConfigPatch(preventSleepDuringActiveOps: enabled))
    }

    func resetToAppleDefaults() {
        perform(.resetToDefaults, showMessage: true)
    }

    func probeHardware() {
        perform(.probeHardware, showMessage: true)
    }

    func openDaemonLog() {
        let url = URL(fileURLWithPath: VoltGuardPaths.daemonLogPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            showTransientBanner("Daemon log not found at \(VoltGuardPaths.daemonLogPath)")
        }
    }

    func openMacOSBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Launch at Login (SMAppService.mainApp with clean legacy LaunchAgent migration)

    func refreshLaunchAtLoginStatus() {
        let service = SMAppService.mainApp
        let status = service.status
        if (status == .notRegistered || status == .notFound)
            && FileManager.default.fileExists(atPath: Self.legacyLaunchAgentURL.path) {
            configModel.launchAtLoginStatus = .enabled
        } else {
            configModel.launchAtLoginStatus = status
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        let isBundledApp = Bundle.main.bundleURL.pathExtension == "app"

        do {
            if enabled {
                if isBundledApp {
                    try service.register()
                    // Unload and remove any legacy LaunchAgent job so only SMAppService manages login launch.
                    unloadAndRemoveLegacyLaunchAgent()
                    refreshLaunchAtLoginStatus()
                    if configModel.launchAtLoginStatus == .requiresApproval {
                        showTransientBanner("Approve VoltGuard in System Settings → Login Items.")
                    } else {
                        showTransientBanner("Launch at login enabled.")
                    }
                } else {
                    try writeLegacyLaunchAgent()
                    configModel.launchAtLoginStatus = .enabled
                    showTransientBanner("Launch at login enabled.")
                }
            } else {
                if isBundledApp && (service.status == .enabled || service.status == .requiresApproval) {
                    try service.unregister()
                }
                unloadAndRemoveLegacyLaunchAgent()
                refreshLaunchAtLoginStatus()
                showTransientBanner("Launch at login disabled.")
            }
        } catch {
            activeCommandError = true
            headerModel.errorMessage = "Could not update launch at login: \(error.localizedDescription)"
            refreshLaunchAtLoginStatus()
        }
    }

    private func unloadAndRemoveLegacyLaunchAgent() {
        let path = Self.legacyLaunchAgentURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        let uid = getuid()
        let label = Self.legacyLaunchAgentLabel
        // Offload launchctl bootout so it never blocks the main actor.
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            proc.arguments = ["bootout", "gui/\(uid)/\(label)"]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func writeLegacyLaunchAgent() throws {
        let url = Self.legacyLaunchAgentURL
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let installedAppBinary = "/Applications/VoltGuard.app/Contents/MacOS/VoltGuardApp"
        let execPath = fm.isExecutableFile(atPath: installedAppBinary)
            ? installedAppBinary
            : (Bundle.main.executablePath ?? installedAppBinary)
        let plist: [String: Any] = [
            "Label": Self.legacyLaunchAgentLabel,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

private func appPowerSourceCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let vm = Unmanaged<VoltGuardViewModel>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
        vm.handlePowerSourceNotification()
    }
}
