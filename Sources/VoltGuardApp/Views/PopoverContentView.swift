import SwiftUI
import VoltGuardCore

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
            PowerFlowHeaderView(model: viewModel.headerModel, viewModel: viewModel)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 12)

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

            footerRows
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
        }
        .frame(width: panelWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onContentHeightChange?(proxy.size.height) }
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

    private var connectedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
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

            ChargeLimitCardView(model: configModel, viewModel: viewModel)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Divider()
                .padding(.horizontal, 14)

            VStack(spacing: 0) {
                chargeWindowDisclosureRow
                Divider().padding(.leading, 14)
                heatProtectionDisclosureRow
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            PopoverInlineDiagnosticsWrapper(headerModel: viewModel.headerModel)
        }
    }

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
