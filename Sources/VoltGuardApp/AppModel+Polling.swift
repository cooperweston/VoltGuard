import Foundation
import IOKit.ps
import notify
import VoltGuardCore

extension VoltGuardViewModel {
    func installPowerSourceNotification() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource(appPowerSourceCallback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            self.powerSourceRunLoopSource = src
        }
    }

    func installDaemonPushNotification() {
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
        pushDebounceTask?.cancel()
        pushDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.pollOnce()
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

    private var currentPollIntervalNs: UInt64 {
        if isPopoverVisible || isSettingsWindowVisible {
            return 2_000_000_000
        }
        if configModel.showWattsInMenuBar {
            return 3_000_000_000
        }
        // When idle with watts hidden, Darwin notifications trigger refreshes;
        // this 30s interval acts as a lightweight liveness check.
        return 30_000_000_000
    }

    func startPolling() {
        restartPolling(immediate: true)
    }

    func restartPolling(immediate: Bool) {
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

    func pollOnce(forceFull: Bool = false) async {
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
        localFallbackTelemetry = localBatteryReader.readTelemetry(
            smc: nil,
            ch0jCapability: .unknown,
            strategy: .fast(knownBclm: nil, knownCh0j: nil, cachedThermistors: [:])
        )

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

    func sendIPC(_ command: IPCCommand) async -> Result<IPCResponse, Error> {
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

    func setBusy(_ busy: Bool) {
        if headerModel.isBusy != busy { headerModel.isBusy = busy }
        if telemetryModel.isBusy != busy { telemetryModel.isBusy = busy }
    }

    @discardableResult
    func perform(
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

    func patchConfig(_ patch: ConfigPatch, showMessage: Bool = false) {
        perform(.patchConfig(patch), showMessage: showMessage)
    }

    func showTransientBanner(_ message: String) {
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
}

private func appPowerSourceCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let vm = Unmanaged<VoltGuardViewModel>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
        vm.handlePowerSourceNotification()
    }
}
