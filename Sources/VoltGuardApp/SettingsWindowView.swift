import SwiftUI
import VoltGuardCore

/// Native macOS Settings & Battery Details window using System Settings sidebar + grouped Forms.
struct SettingsWindowView: View {
    let viewModel: VoltGuardViewModel
    @ObservedObject var selection: SettingsWindowSelection

    init(viewModel: VoltGuardViewModel, selection: SettingsWindowSelection) {
        self.viewModel = viewModel
        self.selection = selection
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection.selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbolName)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 190, max: 220)
        } detail: {
            VStack(spacing: 0) {
                SettingsNoticeBarView(headerModel: viewModel.headerModel, viewModel: viewModel)
                detailPane(for: selection.selectedSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(selection.selectedSection.rawValue)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func detailPane(for section: SettingsSection) -> some View {
        switch section {
        case .general:
            SettingsTabView(
                model: viewModel.configModel,
                notifications: viewModel.notificationManager,
                viewModel: viewModel
            )
        case .charging:
            ControlsTabView(model: viewModel.configModel, viewModel: viewModel)
        case .schedules:
            SchedulesTabView(model: viewModel.configModel, viewModel: viewModel)
        case .batteryDetails:
            TelemetryTabView(model: viewModel.telemetryModel, viewModel: viewModel)
        case .maintenance:
            MaintenanceSettingsView(model: viewModel.configModel, viewModel: viewModel)
        case .advanced:
            AdvancedSettingsView(
                configModel: viewModel.configModel,
                telemetryModel: viewModel.telemetryModel,
                viewModel: viewModel
            )
        }
    }
}

// MARK: - Isolated Settings Notice Bar (avoids re-evaluating NavigationSplitView on 0.1 W ticks)

private struct SettingsNoticeBarView: View {
    @ObservedObject var headerModel: HeaderDisplayModel
    let viewModel: VoltGuardViewModel

    var body: some View {
        if let hwErr = headerModel.snapshot.lastHardwareError {
            noticeStrip(
                text: "Could not apply SMC change: \(hwErr)",
                tint: VoltGuardColors.red,
                icon: "exclamationmark.triangle.fill",
                dismissible: false
            )
        } else if let err = headerModel.errorMessage {
            noticeStrip(
                text: err,
                tint: VoltGuardColors.amber,
                icon: "exclamationmark.circle.fill",
                dismissible: true
            )
        } else if let banner = headerModel.statusBannerMessage {
            noticeStrip(
                text: banner,
                tint: VoltGuardColors.green,
                icon: "checkmark.circle.fill",
                dismissible: true
            )
        }
    }

    private func noticeStrip(text: String, tint: Color, icon: String, dismissible: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if dismissible {
                Button("Dismiss") {
                    viewModel.dismissNotices()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Maintenance Pane (Guided Calibration + Forced Discharge)

struct MaintenanceSettingsView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var selectedHoldMinutes: Int = 30
    @State private var showCalibrationConfirmation = false
    @State private var showCancelCalibrationConfirmation = false
    @State private var dischargeTarget: Int = 50

    private let holdOptions = [15, 30, 60]

    private var maxValidDischargeTarget: Int {
        max(
            VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
            min(VoltGuardConfig.Limits.dischargeTargetRange.upperBound, model.uiSoc - 1)
        )
    }

    var body: some View {
        let cal = model.config.calibration
        let ch0jRestricted = model.ch0jCapability == .restrictedByOS || model.ch0jCapability == .notPresent

        Form {
            Section {
                if cal.isActive {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Step \(cal.phase.stepIndex) of 6 — \(cal.phase.shortTitle)")
                                .font(.headline)
                            Spacer()
                            if cal.phase.isHoldPhase {
                                if let lastTick = cal.lastHoldTickAt {
                                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                        let liveElapsed = cal.holdAccumulatedSeconds + max(0, context.date.timeIntervalSince(lastTick))
                                        let remaining = max(0, Int(ceil(Double(cal.holdDurationSeconds) - liveElapsed)))
                                        Text("\(VoltGuardFormatters.uptime(remaining)) remaining")
                                            .font(.callout)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    let remaining = max(0, Int(ceil(Double(cal.holdDurationSeconds) - cal.holdAccumulatedSeconds)))
                                    Text("Paused (\(VoltGuardFormatters.uptime(remaining)) remaining)")
                                        .font(.callout)
                                        .monospacedDigit()
                                        .foregroundStyle(VoltGuardColors.amber)
                                }
                            }
                        }

                        HStack(spacing: 4) {
                            ForEach(1...6, id: \.self) { step in
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(step <= cal.phase.stepIndex ? Color.accentColor : Color.primary.opacity(0.12))
                                    .frame(height: 6)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Calibration progress")
                        .accessibilityValue("Step \(cal.phase.stepIndex) of 6, \(cal.phase.shortTitle)")

                        if cal.needsManualUnplug {
                            Label(
                                "Unplug your power adapter so the battery can discharge to 15%. Reconnect power when prompted.",
                                systemImage: "powerplug.portrait.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(VoltGuardColors.amber)
                        } else if cal.needsManualPlugIn {
                            Label(
                                "Reconnect your power adapter now to continue calibration and recharge to 100%.",
                                systemImage: "powerplug.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(VoltGuardColors.amber)
                        }

                        HStack {
                            Spacer()
                            Button("Cancel Calibration…", role: .destructive) {
                                showCancelCalibrationConfirmation = true
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    LabeledContent("Hold duration per stage") {
                        Picker("Hold duration", selection: $selectedHoldMinutes) {
                            ForEach(holdOptions, id: \.self) { mins in
                                Text("\(mins) min").tag(mins)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    LabeledContent("Start calibration") {
                        Button("Start Calibration…") {
                            showCalibrationConfirmation = true
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.isConnected || !model.config.enabled)
                    }
                }
            } header: {
                Text("Battery Calibration")
            } footer: {
                let manualNote = ch0jRestricted
                    ? " Because macOS restricts automatic AC cutoff on this Mac, you will be notified to unplug during Step 3 and reconnect at 15%."
                    : ""
                Text("Runs a 6-step full charge and discharge cycle (100% → Hold → 15% → Hold → 100% → Hold) before restoring your \(model.config.chargeLimitUI)% limit. Periodic full cycles help keep battery gauge estimates aligned.\(manualNote)")
            }

            Section {
                if let target = model.config.dischargeTargetUI {
                    let waitingForUnplug = model.mode == .dischargingManualNeeded
                    LabeledContent(waitingForUnplug ? "Waiting for unplug" : "Discharging") {
                        HStack(spacing: 10) {
                            Text("\(model.uiSoc)% → \(target)%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button("Stop") {
                                viewModel.stopDischarge()
                            }
                        }
                    }
                } else {
                    LabeledContent("Target battery level") {
                        Stepper(
                            "\(dischargeTarget)%",
                            value: $dischargeTarget,
                            in: VoltGuardConfig.Limits.dischargeTargetRange.lowerBound...maxValidDischargeTarget,
                            step: 5
                        )
                        .monospacedDigit()
                        .disabled(!model.isConnected || !model.config.enabled || model.config.calibration.isActive || model.uiSoc <= VoltGuardConfig.Limits.dischargeTargetRange.lowerBound)
                        .accessibilityLabel("Discharge target level")
                        .accessibilityValue("\(dischargeTarget) percent")
                    }

                    LabeledContent("Begin discharge") {
                        Button("Start Discharge") {
                            viewModel.startDischarge(target: dischargeTarget)
                        }
                        .disabled(!model.isConnected || !model.config.enabled || model.config.calibration.isActive || dischargeTarget >= model.uiSoc)
                    }
                }
            } header: {
                Text("Discharge to Target")
            } footer: {
                if model.ch0jCapability == .restrictedByOS {
                    Text("macOS restricts hardware AC cutoff (\(model.adapterCutoffKey?.rawValue ?? "AC cutoff")) on this Mac. After starting, unplug your power adapter and VoltGuard will notify you when the target is reached.")
                } else if model.ch0jCapability == .notPresent {
                    Text("Automatic AC cutoff is not available on this Mac. Unplug your power adapter after starting to discharge to your target.")
                } else {
                    Text("Temporarily discharges the battery down to the selected target before returning to your configured charge limit.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            syncDischargeTarget()
        }
        .onChange(of: model.uiSoc) { _, _ in
            if dischargeTarget > maxValidDischargeTarget || dischargeTarget < VoltGuardConfig.Limits.dischargeTargetRange.lowerBound {
                syncDischargeTarget()
            }
        }
        .confirmationDialog(
            "Start Battery Calibration?",
            isPresented: $showCalibrationConfirmation,
            titleVisibility: .visible
        ) {
            Button("Start Calibration") {
                viewModel.startCalibration(holdMinutes: selectedHoldMinutes)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let totalHoldMins = selectedHoldMinutes * 3
            let unplugNote = ch0jRestricted
                ? " You will need to unplug your power adapter during Step 3 and reconnect it at 15%."
                : ""
            Text("This 6-step cycle charges to 100%, discharges to 15%, and recharges to 100%, including \(totalHoldMins) minutes of total hold time.\(unplugNote) Idle sleep prevention follows your Power & Sleep setting.")
        }
        .confirmationDialog(
            "Cancel Battery Calibration?",
            isPresented: $showCancelCalibrationConfirmation,
            titleVisibility: .visible
        ) {
            Button("Cancel Calibration", role: .destructive) {
                viewModel.stopCalibration()
            }
            Button("Continue Calibrating", role: .cancel) {}
        } message: {
            Text("Stopping now restores your \(model.config.chargeLimitUI)% charge limit immediately.")
        }
    }

    private func syncDischargeTarget() {
        dischargeTarget = max(
            VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
            min(maxValidDischargeTarget, model.uiSoc - 10)
        )
    }
}

// MARK: - Advanced & Diagnostics Pane

struct AdvancedSettingsView: View {
    @ObservedObject var configModel: ConfigDisplayModel
    @ObservedObject var telemetryModel: TelemetryDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var showResetConfirmation = false
    @State private var showCycleSavings = false

    private var s: TelemetryDisplayModel.Snapshot { telemetryModel.snapshot }
    private var t: BatteryTelemetry { s.telemetry }

    private var formattedCyclesSaved: String {
        let val = max(0.0, s.estimatedCyclesSaved)
        if val < 10.0 {
            return String(format: "%.2f cycles", val)
        }
        return String(format: "%.1f cycles", val)
    }

    private var formattedProtectedHours: String {
        let totalSeconds = max(0, Int((s.protectedHoursOnAC * 3600.0).rounded()))
        if totalSeconds < 60 {
            return "< 1m"
        }
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3600
        let mins = (totalSeconds % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        } else if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }

    var body: some View {
        let cfg = configModel.config
        let previewBclm = cfg.effectiveHardwareLimitForTarget

        Form {
            if s.chargeControlBackend.usesHardwareOffset {
                Section {
                    LabeledContent("Hardware offset") {
                        Stepper(
                            "\(cfg.hardwareOffset)%",
                            value: Binding(
                                get: { configModel.config.hardwareOffset },
                                set: { viewModel.setHardwareOffset($0) }
                            ),
                            in: VoltGuardConfig.Limits.hardwareOffsetRange
                        )
                        .monospacedDigit()
                        .disabled(!configModel.isConnected)
                        .accessibilityLabel("Intel T2 hardware offset")
                        .accessibilityValue("\(cfg.hardwareOffset) percent")
                    }

                    LabeledContent("Target SMC BCLM") {
                        Text("\(previewBclm)")
                            .font(.body.monospaced())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Intel T2 SMC Calibration Offset")
                } footer: {
                    Text("Intel T2 Macs display UI battery percentage about 3% higher than the raw SMC threshold. With an offset of \(cfg.hardwareOffset)%, a \(cfg.chargeLimitUI)% target writes SMC BCLM \(previewBclm).")
                }
            }

            Section {
                LabeledContent("Control backend") {
                    Text(s.chargeControlBackend.displayName)
                        .foregroundStyle(.secondary)
                }

                if s.chargeControlBackend.isIntelBCLM {
                    LabeledContent("SMC BCLM (live / target)") {
                        let live = t.smcBclm.map(String.init) ?? "Unavailable"
                        let target = s.targetBclm.map(String.init) ?? "--"
                        Text("\(live) / \(target)")
                            .font(.body.monospaced())
                            .monospacedDigit()
                    }
                } else if s.chargeControlBackend == .appleSiliconFirmware {
                    LabeledContent("Firmware window (lower / upper)") {
                        let lo = t.smcFirmwareLower.map { "\($0)%" } ?? "n/a"
                        let hi = t.smcFirmwareUpper.map { "\($0)%" } ?? "n/a"
                        Text("\(lo) / \(hi)")
                            .font(.body.monospaced())
                            .monospacedDigit()
                    }
                } else if s.chargeControlBackend.usesSoftwareChargingSwitch {
                    LabeledContent("\(s.chargeControlBackend.shortBadgeLabel) charging switch") {
                        let label = t.smcChargingInhibited.map { $0 ? "Inhibited (Hold)" : "Allowed (Charge)" } ?? "Unknown"
                        Text(label)
                            .font(.body.monospaced())
                    }
                } else if s.chargeControlBackend == .appleSiliconPowerUI {
                    LabeledContent("Supported native limits") {
                        Text(s.supportedNativeLimits.isEmpty ? "Unknown" : s.supportedNativeLimits.map { "\($0)%" }.joined(separator: ", "))
                            .font(.body.monospaced())
                    }
                }

                LabeledContent("\(s.adapterCutoffKey?.rawValue ?? "AC cutoff")") {
                    let raw = t.smcCh0j.map(String.init) ?? "n/a"
                    Text("\(s.ch0jCapability.displayLabel) (raw \(raw))")
                        .foregroundStyle(s.ch0jCapability.tintColor)
                }

                if let hwErr = s.lastHardwareError {
                    LabeledContent("Last hardware error") {
                        Text(hwErr)
                            .foregroundStyle(VoltGuardColors.red)
                            .multilineTextAlignment(.trailing)
                    }
                }

                LabeledContent("Helper daemon") {
                    if let ver = s.daemonVersion {
                        Text("v\(ver), PID \(s.daemonPid), up \(VoltGuardFormatters.uptime(s.uptimeSeconds))")
                            .font(.callout.monospaced())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Offline")
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button("Re-probe Hardware") {
                        viewModel.probeHardware()
                    }
                    .disabled(!configModel.isConnected || telemetryModel.isBusy)

                    Button("Open Daemon Log…") {
                        viewModel.openDaemonLog()
                    }
                }
            } header: {
                Text("SMC & Helper Diagnostics")
            }

            Section {
                LabeledContent("Restore Apple charging defaults") {
                    Button("Reset SMC…", role: .destructive) {
                        showResetConfirmation = true
                    }
                    .disabled(!configModel.isConnected)
                }
            } header: {
                Text("Reset")
            } footer: {
                if s.chargeControlBackend.isIntelBCLM {
                    Text("Writes BCLM = 100 and CH0J = 0, cancels active Top Up, Pause, Discharge, or Calibration, and turns off VoltGuard while keeping your saved \(cfg.chargeLimitUI)% limit preference.")
                } else {
                    Text("Restores Apple default charging on \(s.chargeControlBackend.displayName), clears any adapter cutoff, cancels active Top Up, Pause, Discharge, or Calibration, and turns off VoltGuard while keeping your saved \(cfg.chargeLimitUI)% limit preference.")
                }
            }

            Section {
                LabeledContent("Version") {
                    Text(VoltGuardPaths.version)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("License") {
                    Text("MIT License")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Project") {
                    Link("github.com/cooperweston/VoltGuard", destination: URL(string: "https://github.com/cooperweston/VoltGuard")!)
                }
                DisclosureGroup("Lifetime Stats", isExpanded: $showCycleSavings) {
                    LabeledContent("Power cycles saved") {
                        Text(formattedCyclesSaved)
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(VoltGuardColors.green)
                    }
                    LabeledContent("Protected time on AC") {
                        Text(formattedProtectedHours)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let since = s.savingsTrackingSince {
                        LabeledContent("Since") {
                            Text(since.formatted(date: .abbreviated, time: .omitted))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Estimated equivalent full charge cycles spared since install by capping charge below 100% and holding on wall power.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            } header: {
                Text("About VoltGuard")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Reset SMC to Apple Defaults?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset to Apple Defaults", role: .destructive) {
                viewModel.resetToAppleDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if s.chargeControlBackend.isIntelBCLM {
                Text("This writes BCLM = 100 and CH0J = 0, cancels any active pause, Top Up, discharge, or calibration, and turns VoltGuard off. Your saved charge limit preference (\(cfg.chargeLimitUI)%) is preserved if you turn VoltGuard back on later.")
            } else {
                Text("This restores Apple default charging, clears any active pause, Top Up, discharge, or calibration, and turns VoltGuard off. Your saved charge limit preference (\(cfg.chargeLimitUI)%) is preserved if you turn VoltGuard back on later.")
            }
        }
    }
}
