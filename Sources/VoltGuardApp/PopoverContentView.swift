import SwiftUI
import VoltGuardCore

/// Compact, authentic Apple Control Center–style popover content (Option A).
struct PopoverContentView: View {
    let viewModel: VoltGuardViewModel
    let panelWidth: CGFloat
    var onContentHeightChange: ((CGFloat) -> Void)?

    @ObservedObject private var configModel: ConfigDisplayModel

    @State private var chargeWindowExpanded = false
    @State private var heatProtectionExpanded = false
    @State private var copiedInstallCommand = false
    @State private var showCancelCalibrationConfirmation = false

    private static let remoteInstallCommand =
        "curl -fsSL https://raw.githubusercontent.com/cooperweston/VoltGuard/main/scripts/remote-install.sh | bash"

    init(
        viewModel: VoltGuardViewModel,
        panelWidth: CGFloat,
        onContentHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.panelWidth = panelWidth
        self.onContentHeightChange = onContentHeightChange
        self._configModel = ObservedObject(wrappedValue: viewModel.configModel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Primary Hero Header (isolated observer for live power/watt ticks)
            PowerFlowHeaderView(model: viewModel.headerModel, viewModel: viewModel)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 12)

            // 2. Main Body by Connection State (uses configModel so watt ticks never re-evaluate controls)
            switch configModel.connectionState {
            case .connecting:
                PopoverConnectingSection(headerModel: viewModel.headerModel)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)

            case .unavailable(let message):
                PopoverOfflineSection(
                    headerModel: viewModel.headerModel,
                    errorDetail: message,
                    remoteInstallCommand: Self.remoteInstallCommand,
                    copiedInstallCommand: $copiedInstallCommand,
                    viewModel: viewModel
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            case .connected, .reconnecting:
                connectedContent
            }

            Divider()
                .padding(.horizontal, 14)

            // 3. Authentic macOS Menu Extra Footer Rows
            footerRows
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
        }
        .frame(width: panelWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        onContentHeightChange?(proxy.size.height)
                    }
                    .onChange(of: proxy.size.height) { _, newHeight in
                        onContentHeightChange?(newHeight)
                    }
            }
        )
        .frame(maxHeight: .infinity, alignment: .topLeading)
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
            Text("Stopping now restores your \(configModel.config.chargeLimitUI)% charge limit immediately.")
        }
    }

    // MARK: - Connected Body

    private var connectedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Software Update Banner
            if let update = configModel.availableUpdate,
               update.isUpdateAvailable,
               !configModel.updateBannerDismissed {
                AppleGroupSurface(padding: 10, tint: Color.accentColor) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("VoltGuard v\(update.latestVersion) available")
                                .font(.callout.weight(.medium))
                            Text("Currently running v\(update.currentVersion)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(configModel.installingUpdate ? "Updating…" : "Update Now") {
                            viewModel.installUpdate()
                        }
                        .disabled(configModel.installingUpdate)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button {
                            viewModel.dismissUpdateBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss update notice")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            // Disabled Engine Explanation Banner
            if !configModel.config.enabled {
                AppleGroupSurface(padding: 10) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("VoltGuard is turned off")
                                .font(.callout.weight(.medium))
                            Text("macOS manages charging normally up to 100%.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Turn On") {
                            viewModel.setEnabled(true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            // Contextual Active Operation Cards (only shown when active!)
            PopoverManualDischargeBanner(headerModel: viewModel.headerModel, viewModel: viewModel)

            if configModel.config.calibration.isActive {
                activeCalibrationCard(configModel.config.calibration)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            if configModel.heatPaused {
                heatProtectionActiveCard
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            Divider()
                .padding(.horizontal, 14)

            // Primary Charge Limit Control + Quick Actions
            ChargeLimitCardView(model: configModel, viewModel: viewModel)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Divider()
                .padding(.horizontal, 14)

            // Secondary Feature Rows (Progressive Disclosure)
            VStack(spacing: 0) {
                chargeWindowDisclosureRow
                Divider().padding(.leading, 14)
                heatProtectionDisclosureRow
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            // Option-Click Inline Diagnostics Section (isolated observer for live diagnostics)
            PopoverInlineDiagnosticsWrapper(headerModel: viewModel.headerModel)
        }
    }

    // MARK: - Contextual Active Operation Cards

    private func activeCalibrationCard(_ cal: CalibrationState) -> some View {
        AppleGroupSurface(padding: 10, tint: (cal.needsManualUnplug || cal.needsManualPlugIn) ? VoltGuardColors.amber : .accentColor) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    Text("Calibration — Step \(cal.phase.stepIndex) of 6")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if cal.phase.isHoldPhase {
                        if let lastTick = cal.lastHoldTickAt {
                            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                let liveElapsed = cal.holdAccumulatedSeconds + max(0, context.date.timeIntervalSince(lastTick))
                                let remaining = max(0, Int(ceil(Double(cal.holdDurationSeconds) - liveElapsed)))
                                Text("\(VoltGuardFormatters.uptime(remaining)) left")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            let remaining = max(0, Int(ceil(Double(cal.holdDurationSeconds) - cal.holdAccumulatedSeconds)))
                            Text("Paused (\(VoltGuardFormatters.uptime(remaining)) left)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(VoltGuardColors.amber)
                        }
                    }
                }

                Text(cal.phase.shortTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // 6-step continuous progress bar with unified VoiceOver semantics
                HStack(spacing: 3) {
                    ForEach(1...6, id: \.self) { step in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(step <= cal.phase.stepIndex ? Color.accentColor : Color.primary.opacity(0.12))
                            .frame(height: 5)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Calibration progress")
                .accessibilityValue("Step \(cal.phase.stepIndex) of 6, \(cal.phase.shortTitle)")

                if cal.needsManualUnplug {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "powerplug.portrait.fill")
                            .font(.caption)
                            .foregroundStyle(VoltGuardColors.amber)
                            .accessibilityHidden(true)
                        Text("Action required: Unplug your power adapter so the battery can discharge to 15%.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if cal.needsManualPlugIn {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "powerplug.fill")
                            .font(.caption)
                            .foregroundStyle(VoltGuardColors.amber)
                            .accessibilityHidden(true)
                        Text("Action required: Reconnect your power adapter to continue calibration.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack {
                    Spacer()
                    Button("Cancel Calibration…", role: .destructive) {
                        showCancelCalibrationConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private var heatProtectionActiveCard: some View {
        let cfg = configModel.config
        return AppleGroupSurface(padding: 10, tint: VoltGuardColors.amber) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "thermometer.high")
                    .font(.callout)
                    .foregroundStyle(VoltGuardColors.amber)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Charging paused — battery is warm")
                        .font(.caption.weight(.semibold))
                    Text("Current temperature \(VoltGuardFormatters.temperature(configModel.roundedTempC)). Charging resumes automatically at \(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionResumeTempC)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Secondary Disclosure Rows

    private var chargeWindowDisclosureRow: some View {
        let cfg = configModel.config
        let lower = cfg.sailingLowerBound()
        let inactiveAt100 = cfg.chargeLimitUI >= 100
        let inactiveAtMinLimit = lower >= cfg.chargeLimitUI

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    chargeWindowExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(chargeWindowExpanded ? 90 : 0))
                            .frame(width: 10)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Charge window")
                                .font(.callout)
                                .foregroundStyle(.primary)
                            Text(cfg.sailingModeEnabled
                                 ? (inactiveAt100
                                    ? "Inactive at 100% limit"
                                    : (inactiveAtMinLimit ? "Inactive at \(cfg.chargeLimitUI)% limit" : "Resumes charging at \(lower)%"))
                                 : "Off")
                                .font(.caption)
                                .foregroundStyle(VoltGuardColors.secondaryText)
                                .monospacedDigit()
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Charge window details")

                Toggle(
                    "Charge window",
                    isOn: Binding(
                        get: { configModel.config.sailingModeEnabled },
                        set: { viewModel.toggleSailing(enabled: $0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!configModel.isConnected || !cfg.enabled)
            }
            .padding(.vertical, 5)

            if chargeWindowExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Resume charging at")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            "\(lower)%",
                            onIncrement: cfg.nextSailingLowerBound(increment: true).map { next in
                                { viewModel.setSailingLowerBound(next) }
                            },
                            onDecrement: cfg.nextSailingLowerBound(increment: false).map { prev in
                                { viewModel.setSailingLowerBound(prev) }
                            }
                        )
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .disabled(!configModel.isConnected || !cfg.enabled || !cfg.sailingModeEnabled)
                        .accessibilityLabel("Resume charging at")
                        .accessibilityValue("\(lower) percent")
                    }

                    Text(inactiveAt100
                         ? "Charge window is inactive while the charge limit is 100%."
                         : (inactiveAtMinLimit
                            ? "Charge window is inactive while the charge limit is \(cfg.chargeLimitUI)%."
                            : "Lets charge drift from \(cfg.chargeLimitUI)% down to \(lower)% on wall power (Sailing Mode) to avoid micro-cycles."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 16)
                .padding(.bottom, 6)
            }
        }
    }

    private var heatProtectionDisclosureRow: some View {
        let cfg = configModel.config
        let maxInt = Int(cfg.heatProtectionMaxTempC.rounded())
        let resumeInt = Int(cfg.heatProtectionResumeTempC.rounded())

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    heatProtectionExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(heatProtectionExpanded ? 90 : 0))
                            .frame(width: 10)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Heat protection")
                                .font(.callout)
                                .foregroundStyle(.primary)
                            Text(cfg.heatProtectionEnabled
                                 ? "Pauses at \(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionMaxTempC))  (\(VoltGuardFormatters.temperature(configModel.roundedTempC)))"
                                 : "Off  (\(VoltGuardFormatters.temperature(configModel.roundedTempC)))")
                                .font(.caption)
                                .foregroundStyle(VoltGuardColors.secondaryText)
                                .monospacedDigit()
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Heat protection details")

                Toggle(
                    "Heat protection",
                    isOn: Binding(
                        get: { configModel.config.heatProtectionEnabled },
                        set: { viewModel.toggleHeatProtection(enabled: $0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!configModel.isConnected || !cfg.enabled)
            }
            .padding(.vertical, 5)

            if heatProtectionExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Pause charging at")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionMaxTempC),
                            value: Binding(
                                get: { maxInt },
                                set: { newMax in
                                    let clampedRes = min(Double(newMax - 1), configModel.config.heatProtectionResumeTempC)
                                    viewModel.setHeatThresholds(maxC: Double(newMax), resumeC: clampedRes)
                                }
                            ),
                            in: Int(VoltGuardConfig.Limits.heatMaxTempRange.lowerBound)...Int(VoltGuardConfig.Limits.heatMaxTempRange.upperBound)
                        )
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .disabled(!configModel.isConnected || !cfg.enabled || !cfg.heatProtectionEnabled)
                        .accessibilityLabel("Pause charging temperature")
                        .accessibilityValue(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionMaxTempC))
                    }

                    HStack {
                        Text("Resume charging at")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionResumeTempC),
                            value: Binding(
                                get: { resumeInt },
                                set: { newRes in
                                    viewModel.setHeatThresholds(
                                        maxC: configModel.config.heatProtectionMaxTempC,
                                        resumeC: Double(newRes)
                                    )
                                }
                            ),
                            in: Int(VoltGuardConfig.Limits.heatResumeMinTemp)...max(Int(VoltGuardConfig.Limits.heatResumeMinTemp), maxInt - 1)
                        )
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .disabled(!configModel.isConnected || !cfg.enabled || !cfg.heatProtectionEnabled)
                        .accessibilityLabel("Resume charging temperature")
                        .accessibilityValue(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionResumeTempC))
                    }
                }
                .padding(.leading, 16)
                .padding(.bottom, 6)
            }
        }
    }

    // MARK: - Footer Navigation Rows

    private var footerRows: some View {
        let enabledSchedules = configModel.config.schedules.filter(\.enabled).count

        return VStack(spacing: 1) {
            Button {
                viewModel.openSettings(section: .batteryDetails)
            } label: {
                HStack {
                    Text("Battery Details…")
                        .font(.callout)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VoltGuardColors.mutedText)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(PopoverMenuRowButtonStyle())

            Button {
                viewModel.openSettings(section: .schedules)
            } label: {
                HStack {
                    Text("Schedules…")
                        .font(.callout)
                    Spacer()
                    if enabledSchedules > 0 {
                        Text("\(enabledSchedules) active")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VoltGuardColors.mutedText)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(PopoverMenuRowButtonStyle())

            Button {
                viewModel.openSettings(section: .general)
            } label: {
                HStack {
                    Text("Settings…")
                        .font(.callout)
                    Spacer()
                    Text("⌘,")
                        .font(.caption)
                        .foregroundStyle(VoltGuardColors.mutedText)
                }
            }
            .buttonStyle(PopoverMenuRowButtonStyle())

            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

            Button {
                viewModel.quitApp()
            } label: {
                HStack {
                    Text("Quit VoltGuard")
                        .font(.callout)
                    Spacer()
                    Text("⌘Q")
                        .font(.caption)
                        .foregroundStyle(VoltGuardColors.mutedText)
                }
            }
            .buttonStyle(PopoverMenuRowButtonStyle())
        }
    }
}

// MARK: - Isolated Header-Observing Subviews (prevent 0.1 W ticks from re-evaluating PopoverContentView)

private struct PopoverConnectingSection: View {
    @ObservedObject var headerModel: HeaderDisplayModel

    var body: some View {
        AppleGroupSurface(padding: 14) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connecting to helper…")
                        .font(.callout.weight(.medium))
                    if let soc = headerModel.snapshot.localFallbackSoc {
                        Text("Battery currently at \(soc)%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer()
            }
        }
    }
}

private struct PopoverOfflineSection: View {
    @ObservedObject var headerModel: HeaderDisplayModel
    let errorDetail: String
    let remoteInstallCommand: String
    @Binding var copiedInstallCommand: Bool
    let viewModel: VoltGuardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppleGroupSurface(padding: 12, tint: VoltGuardColors.amber) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                            .font(.title3)
                            .foregroundStyle(VoltGuardColors.amber)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("VoltGuard Helper Unavailable")
                                .font(.callout.weight(.semibold))
                            Text("The background daemon (voltguardd) is required to enforce SMC charge limits.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let soc = headerModel.snapshot.localFallbackSoc {
                        HStack(spacing: 6) {
                            Text("Read-only battery:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(soc)%")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                            Text(headerModel.snapshot.localFallbackExternal ? "(Power adapter)" : "(On battery)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 6) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(remoteInstallCommand, forType: .string)
                            copiedInstallCommand = true
                            Task {
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                await MainActor.run { copiedInstallCommand = false }
                            }
                        } label: {
                            Label(copiedInstallCommand ? "Copied" : "Copy Install Command", systemImage: copiedInstallCommand ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("View Log") {
                            viewModel.openDaemonLog()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Retry") {
                            viewModel.refreshNow()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
    }
}

private struct PopoverManualDischargeBanner: View {
    @ObservedObject var headerModel: HeaderDisplayModel
    let viewModel: VoltGuardViewModel

    var body: some View {
        if let target = headerModel.manualDischargeReachedTarget {
            AppleGroupSurface(padding: 10, tint: VoltGuardColors.green) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(VoltGuardColors.green)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Discharge target reached (\(target)%)")
                            .font(.caption.weight(.semibold))
                        Text("Reconnect your power adapter now to hold at your charge limit.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button("Dismiss") {
                        viewModel.dismissNotices()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }
}

private struct PopoverInlineDiagnosticsWrapper: View {
    @ObservedObject var headerModel: HeaderDisplayModel

    var body: some View {
        if headerModel.showInlineDiagnostics {
            let s = headerModel.snapshot
            Divider()
                .padding(.horizontal, 14)
            AppleGroupSurface(padding: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Diagnostics (Option-Click)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    diagLine("Raw charge", "\(s.rawSoc)%")
                    diagLine("Backend", s.chargeControlBackend.shortBadgeLabel)
                    if s.chargeControlBackend.isIntelBCLM {
                        diagLine(
                            "SMC BCLM",
                            s.liveBclm.map { "\($0) (target \(s.targetBclm))" } ?? "Unavailable (target \(s.targetBclm))"
                        )
                    } else if s.chargeControlBackend == .appleSiliconFirmware {
                        let fwDesc = (s.firmwareLower != nil && s.firmwareUpper != nil)
                            ? "\(s.firmwareLower!)%–\(s.firmwareUpper!)%"
                            : "Unavailable"
                        diagLine("Firmware limit", fwDesc)
                    } else if s.chargeControlBackend.usesSoftwareChargingSwitch {
                        diagLine("\(s.chargeControlBackend.shortBadgeLabel) switch", s.chargingInhibited ? "Inhibited (Hold)" : "Allowed (Charge)")
                    }
                    diagLine("\(s.adapterCutoffKey?.rawValue ?? "AC cutoff") cutoff", s.ch0jCapability.displayLabel)
                    diagLine(
                        "Power",
                        "Adapter \(VoltGuardFormatters.watts(s.adapterPowerWatts))  Sys \(VoltGuardFormatters.watts(s.systemPowerWatts))  Batt \(VoltGuardFormatters.watts(s.batteryPowerWatts, signed: true))"
                    )
                    diagLine("Peak temperature", VoltGuardFormatters.temperature(s.temperatureC))
                    if s.cellCount >= 2 {
                        diagLine("Cell spread", "\(s.cellDeltaMv) mV")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func diagLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .monospacedDigit()
        }
    }
}
