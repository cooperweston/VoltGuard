import AppKit
import Foundation
import ServiceManagement
import VoltGuardCore

extension VoltGuardViewModel {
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

    func startPeriodicUpdateChecks() {
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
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

    // MARK: - Charge & Mode Actions

    func cancelSliderDebounce() {
        sliderDebounceTask?.cancel()
        sliderDebounceTask = nil
    }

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

    // MARK: - Charge Window & Heat Protection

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

    // MARK: - Calibration & Schedules

    func startCalibration(holdMinutes: Int) {
        notificationManager.requestAuthorizationIfNeeded()
        let seconds = max(60, holdMinutes * 60)
        perform(.startCalibration(holdSeconds: seconds), showMessage: true)
    }

    func stopCalibration() {
        perform(.stopCalibration, showMessage: true)
    }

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

    // MARK: - Launch at Login (SMAppService.mainApp with legacy LaunchAgent cleanup)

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
                    try? unloadAndRemoveLegacyLaunchAgent { [weak self] in
                        self?.refreshLaunchAtLoginStatus()
                    }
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
                try unloadAndRemoveLegacyLaunchAgent { [weak self] in
                    self?.refreshLaunchAtLoginStatus()
                }
                refreshLaunchAtLoginStatus()
                showTransientBanner("Launch at login disabled.")
            }
        } catch {
            activeCommandError = true
            headerModel.errorMessage = "Could not update launch at login: \(error.localizedDescription)"
            refreshLaunchAtLoginStatus()
        }
    }

    private func unloadAndRemoveLegacyLaunchAgent(completion: (@MainActor () -> Void)? = nil) throws {
        let path = Self.legacyLaunchAgentURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        // Remove the plist synchronously before backgrounding launchctl bootout so
        // refreshLaunchAtLoginStatus() immediately reflects the disabled state and a
        // subsequent re-enable cannot race with a delayed background file removal.
        try FileManager.default.removeItem(atPath: path)
        let uid = getuid()
        let label = Self.legacyLaunchAgentLabel
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            proc.arguments = ["bootout", "gui/\(uid)/\(label)"]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
            if let completion {
                Task { @MainActor in
                    completion()
                }
            }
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
