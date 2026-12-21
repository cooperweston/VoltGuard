import AppKit
import Foundation
import SwiftUI
import VoltGuardCore

@MainActor
final class VoltGuardViewModel: ObservableObject {
    @Published var status: DaemonStatus?
    @Published var isConnected: Bool = false
    @Published var errorMessage: String?
    @Published var statusBannerMessage: String?
    @Published var isBusy: Bool = false
    @Published var launchAtLogin: Bool = false

    @Published var sliderLimit: Double = 80
    @Published var isEditingLimitSlider: Bool = false

    private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?

    private static let launchAgentLabel = "com.voltguard.app"

    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    init() {
        self.launchAtLogin = Self.checkLaunchAtLoginInstalled()
        startPolling()
    }

    deinit {
        pollTask?.cancel()
    }

    // MARK: - Computed Helpers

    var config: VoltGuardConfig {
        status?.config ?? VoltGuardConfig()
    }

    var telemetry: BatteryTelemetry {
        status?.telemetry ?? BatteryTelemetry()
    }

    var mode: OperatingMode {
        status?.mode ?? .disabled
    }

    var menuBarSymbol: String {
        guard isConnected, let status else {
            return "exclamationmark.triangle"
        }
        return status.mode.menuBarSymbol
    }

    var menuBarPercentageText: String {
        guard isConnected, let status else {
            return "--"
        }
        return "\(status.telemetry.uiSoc)%"
    }

    var menuBarWattsText: String? {
        guard isConnected, let status else { return nil }
        let t = status.telemetry
        if abs(t.batteryPowerWatts) >= 0.3 {
            return VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true)
        }
        if t.externalConnected, t.adapterPowerWatts >= 0.3 {
            return VoltGuardFormatters.watts(t.adapterPowerWatts)
        }
        if t.systemPowerWatts >= 0.3 {
            return VoltGuardFormatters.watts(t.systemPowerWatts)
        }
        return "0.0 W"
    }

    var effectivePreviewBclm: Int {
        let limit = Int(sliderLimit.rounded())
        if limit >= 100 { return 100 }
        return max(10, min(100, limit - config.hardwareOffset))
    }

    // MARK: - Polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.pollOnce()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await self.pollOnce()
            }
        }
    }

    func refreshNow() {
        Task {
            await pollOnce()
        }
    }

    private func pollOnce() async {
        let result = await Self.sendIPC(.getStatus)
        switch result {
        case .success(let response):
            if response.ok, let newStatus = response.status {
                applyStatus(newStatus)
                isConnected = true
                if errorMessage?.contains("daemon") == true || errorMessage?.contains("connect") == true {
                    errorMessage = nil
                }
            } else {
                isConnected = false
                errorMessage = response.error ?? "Daemon returned an error."
            }
        case .failure(let error):
            isConnected = false
            errorMessage = error.localizedDescription
        }
    }

    private func applyStatus(_ newStatus: DaemonStatus) {
        status = newStatus
        if !isEditingLimitSlider {
            sliderLimit = Double(newStatus.config.chargeLimitUI)
        }
    }

    // MARK: - IPC Execution

    private nonisolated static func sendIPC(_ command: IPCCommand) async -> Result<IPCResponse, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let client = VoltGuardIPCClient()
                let response = try client.send(command)
                return .success(response)
            } catch {
                return .failure(error)
            }
        }.value
    }

    private func perform(_ command: IPCCommand, showMessage: Bool = false) {
        Task {
            isBusy = true
            defer { isBusy = false }

            let result = await Self.sendIPC(command)
            switch result {
            case .success(let response):
                if response.ok {
                    isConnected = true
                    errorMessage = nil
                    if let newStatus = response.status {
                        applyStatus(newStatus)
                    } else {
                        await pollOnce()
                    }
                    if showMessage, let msg = response.message, !msg.isEmpty {
                        showTransientBanner(msg)
                    }
                } else {
                    errorMessage = response.error ?? "Command failed."
                }
            case .failure(let error):
                isConnected = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updateConfig(_ mutate: (inout VoltGuardConfig) -> Void) {
        var next = config
        mutate(&next)
        next = next.clamped()
        perform(.updateConfig(next))
    }

    private func showTransientBanner(_ message: String) {
        statusBannerMessage = message
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.statusBannerMessage = nil
        }
    }

    func dismissNotices() {
        errorMessage = nil
        statusBannerMessage = nil
    }

    // MARK: - Charge & Mode Actions

    func setChargeLimit(_ limit: Int) {
        let clamped = max(20, min(100, limit))
        sliderLimit = Double(clamped)
        perform(.setChargeLimit(clamped))
    }

    func toggleTopUp() {
        perform(.setTopUp(!config.topUpActive))
    }

    func togglePauseCharging() {
        perform(.setPauseCharging(!config.pauseChargingActive))
    }

    func startDischarge(target: Int) {
        let clamped = max(15, min(95, target))
        perform(.startDischarge(clamped), showMessage: true)
    }

    func stopDischarge() {
        perform(.stopDischarge)
    }

    // MARK: - Sailing Mode

    func toggleSailing(enabled: Bool) {
        updateConfig { $0.sailingModeEnabled = enabled }
    }

    func setSailingDifference(_ diff: Int) {
        let clamped = max(2, min(30, diff))
        updateConfig { $0.sailingDifference = clamped }
    }

    // MARK: - Heat Protection

    func toggleHeatProtection(enabled: Bool) {
        updateConfig { $0.heatProtectionEnabled = enabled }
    }

    func setHeatThresholds(maxC: Double, resumeC: Double) {
        let clampedMax = max(35.0, min(50.0, maxC))
        let clampedResume = max(30.0, min(clampedMax - 1.0, resumeC))
        updateConfig {
            $0.heatProtectionMaxTempC = clampedMax
            $0.heatProtectionResumeTempC = clampedResume
        }
    }

    // MARK: - Calibration

    func startCalibration(holdMinutes: Int) {
        let seconds = max(60, holdMinutes * 60)
        perform(.startCalibration(holdSeconds: seconds), showMessage: true)
    }

    func stopCalibration() {
        perform(.stopCalibration, showMessage: true)
    }

    // MARK: - Schedules

    func addSchedule(_ schedule: ChargeSchedule) {
        updateConfig { $0.schedules.append(schedule) }
    }

    func toggleSchedule(id: UUID) {
        updateConfig { cfg in
            if let idx = cfg.schedules.firstIndex(where: { $0.id == id }) {
                cfg.schedules[idx].enabled.toggle()
            }
        }
    }

    func deleteSchedule(id: UUID) {
        updateConfig { cfg in
            cfg.schedules.removeAll { $0.id == id }
        }
    }

    // MARK: - Settings & Diagnostics

    func setHardwareOffset(_ offset: Int) {
        let clamped = max(0, min(5, offset))
        updateConfig { $0.hardwareOffset = clamped }
    }

    func setEnabled(_ enabled: Bool) {
        updateConfig { $0.enabled = enabled }
    }

    func setEnforceOnSleepWake(_ enabled: Bool) {
        updateConfig { $0.enforceOnSleepWake = enabled }
    }

    func setPreventSleepDuringActiveOps(_ enabled: Bool) {
        updateConfig { $0.preventSleepDuringActiveOps = enabled }
    }

    func resetToAppleDefaults() {
        perform(.resetToDefaults, showMessage: true)
    }

    func probeHardware() {
        perform(.probeHardware, showMessage: true)
    }

    // MARK: - Launch at Login (LaunchAgent)

    private static func checkLaunchAtLoginInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    private static func resolvedExecutablePath() -> String {
        let installedAppBinary = "/Applications/VoltGuard.app/Contents/MacOS/VoltGuardApp"
        if FileManager.default.isExecutableFile(atPath: installedAppBinary) {
            return installedAppBinary
        }
        if let bundleExec = Bundle.main.executablePath, !bundleExec.isEmpty {
            return bundleExec
        }
        return ProcessInfo.processInfo.arguments.first ?? installedAppBinary
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let url = Self.launchAgentURL
        let fm = FileManager.default
        do {
            if enabled {
                let dir = url.deletingLastPathComponent()
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let execPath = Self.resolvedExecutablePath()
                let plist: [String: Any] = [
                    "Label": Self.launchAgentLabel,
                    "ProgramArguments": [execPath],
                    "RunAtLoad": true,
                    "KeepAlive": false,
                    "LimitLoadToSessionType": "Aqua",
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: url, options: .atomic)
                launchAtLogin = true
                showTransientBanner("Launch at Login enabled.")
            } else {
                if fm.fileExists(atPath: url.path) {
                    try fm.removeItem(at: url)
                }
                launchAtLogin = false
                showTransientBanner("Launch at Login disabled.")
            }
        } catch {
            errorMessage = "Failed to update Launch at Login: \(error.localizedDescription)"
            launchAtLogin = Self.checkLaunchAtLoginInstalled()
        }
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
