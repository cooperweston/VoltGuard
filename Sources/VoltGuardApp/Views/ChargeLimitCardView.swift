import SwiftUI
import VoltGuardCore

struct ChargeLimitCardView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var showDischargeAssistant = false
    @State private var dischargeTarget: Int = 50

    private let presets = [60, 75, 80, 90, 100]

    private var isDischargeActive: Bool {
        model.config.dischargeTargetUI != nil
    }

    private var isCalibrationActive: Bool {
        model.config.calibration.isActive
    }

    private var controlsDisabled: Bool {
        !model.isConnected || !model.config.enabled || isCalibrationActive
    }

    private var maxValidDischargeTarget: Int {
        max(
            VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
            min(VoltGuardConfig.Limits.dischargeTargetRange.upperBound, model.uiSoc - 1)
        )
    }

    private var canStartDischarge: Bool {
        !controlsDisabled && model.uiSoc > VoltGuardConfig.Limits.dischargeTargetRange.lowerBound
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: label + live percentage value
            HStack(alignment: .firstTextBaseline) {
                Text("Charge limit")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(model.sliderLimit.rounded()))%")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(model.config.enabled ? .primary : .secondary)
            }

            // Native Slider with debounced keyboard/VoiceOver commit protection
            VStack(spacing: 4) {
                Slider(
                    value: $model.sliderLimit,
                    in: Double(VoltGuardConfig.Limits.chargeLimitRange.lowerBound)...Double(VoltGuardConfig.Limits.chargeLimitRange.upperBound),
                    step: 1
                ) { editing in
                    model.isEditingLimitSlider = editing
                    if editing {
                        viewModel.cancelSliderDebounce()
                    } else {
                        viewModel.commitSliderValue(model.sliderLimit)
                    }
                }
                .disabled(controlsDisabled)
                .accessibilityLabel("Charge limit")
                .accessibilityValue("\(Int(model.sliderLimit.rounded())) percent")
                .onChange(of: model.sliderLimit) { _, newValue in
                    // Centralized debounced commit for keyboard/VoiceOver adjustments (cancels on reversal)
                    viewModel.scheduleKeyboardSliderCommit(for: newValue)
                }
                .onDisappear {
                    viewModel.cancelSliderDebounce()
                    model.isEditingLimitSlider = false
                }

                HStack {
                    Text("20%")
                    Spacer()
                    Text("60%")
                    Spacer()
                    Text("80%")
                    Spacer()
                    Text("100%")
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(VoltGuardColors.mutedText)
                .monospacedDigit()
                .accessibilityHidden(true)
            }

            // Subtle quick preset chips
            HStack(spacing: 5) {
                ForEach(presets, id: \.self) { preset in
                    let isSelected = model.config.enabled && Int(model.sliderLimit.rounded()) == preset
                    Button("\(preset)%") {
                        viewModel.setChargeLimit(preset)
                    }
                    .buttonStyle(ApplePresetChipButtonStyle(isSelected: isSelected))
                    .disabled(controlsDisabled)
                    .accessibilityLabel("Set charge limit to \(preset) percent")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            // Contextual Quick Actions Row
            HStack(spacing: 6) {
                Button {
                    viewModel.togglePauseCharging()
                } label: {
                    Label(
                        model.config.pauseChargingActive ? "Resume" : "Pause",
                        systemImage: model.config.pauseChargingActive ? "play.fill" : "pause.fill"
                    )
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                }
                .buttonStyle(AppleModuleButtonStyle(isActive: model.config.pauseChargingActive, activeTint: .accentColor))
                .disabled(controlsDisabled)
                .accessibilityAddTraits(model.config.pauseChargingActive ? .isSelected : [])

                Button {
                    viewModel.toggleTopUp()
                } label: {
                    Label(
                        "Top Up",
                        systemImage: "bolt.fill"
                    )
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                }
                .buttonStyle(AppleModuleButtonStyle(isActive: model.config.topUpActive, activeTint: VoltGuardColors.green))
                .disabled(controlsDisabled)
                .accessibilityLabel(model.config.topUpActive ? "Cancel Top Up" : "Top Up to 100 percent")
                .accessibilityValue(model.config.topUpActive ? "On" : "Off")
                .accessibilityAddTraits(model.config.topUpActive ? .isSelected : [])
                .help(model.config.topUpActive ? "Cancel Top Up and restore limit" : "Temporarily charge to 100%")

                Button {
                    if isDischargeActive {
                        viewModel.stopDischarge()
                        showDischargeAssistant = false
                    } else {
                        let suggested = max(
                            VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
                            min(maxValidDischargeTarget, model.uiSoc - 10)
                        )
                        dischargeTarget = suggested
                        showDischargeAssistant.toggle()
                    }
                } label: {
                    Label(
                        isDischargeActive ? "Stop" : "Discharge…",
                        systemImage: "arrow.down.circle"
                    )
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                }
                .buttonStyle(AppleModuleButtonStyle(isActive: isDischargeActive || showDischargeAssistant, activeTint: .accentColor))
                .disabled(isDischargeActive ? !model.isConnected : !canStartDischarge)
                .accessibilityAddTraits((isDischargeActive || showDischargeAssistant) ? .isSelected : [])
            }

            if isCalibrationActive {
                Text("Charge limit and quick actions are managed by Calibration until it finishes or is cancelled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.chargeControlBackend == .appleSiliconPowerUI && !model.supportedNativeLimits.isEmpty {
                Text("Using macOS native charge limiting (supported targets: \(model.supportedNativeLimits.map { "\($0)%" }.joined(separator: ", "))). Values snap to the nearest supported target.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Guided Forced / Manual Discharge Assistant
            if (showDischargeAssistant || isDischargeActive) && !isCalibrationActive {
                dischargeAssistantSurface
            }
        }
        .onChange(of: model.uiSoc) { _, _ in
            if dischargeTarget > maxValidDischargeTarget || dischargeTarget < VoltGuardConfig.Limits.dischargeTargetRange.lowerBound {
                dischargeTarget = max(
                    VoltGuardConfig.Limits.dischargeTargetRange.lowerBound,
                    min(maxValidDischargeTarget, model.uiSoc - 10)
                )
            }
        }
    }

    private var dischargeAssistantSurface: some View {
        let isRestricted = model.ch0jCapability == .restrictedByOS
        let isNotPresent = model.ch0jCapability == .notPresent
        let manualOnly = isRestricted || isNotPresent
        let waitingForUnplug = model.mode == .dischargingManualNeeded

        return AppleGroupSurface(padding: 10, tint: waitingForUnplug ? VoltGuardColors.amber : nil) {
            VStack(alignment: .leading, spacing: 8) {
                if isDischargeActive {
                    let target = model.config.dischargeTargetUI ?? dischargeTarget
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: waitingForUnplug ? "powerplug.portrait.fill" : "arrow.down.circle.fill")
                            .font(.callout)
                            .foregroundStyle(waitingForUnplug ? VoltGuardColors.amber : .accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(waitingForUnplug ? "Waiting for power adapter to be unplugged" : "Discharging to \(target)%")
                                .font(.caption.weight(.semibold))
                            Text(waitingForUnplug
                                 ? "Disconnect power to discharge from \(model.uiSoc)% to \(target)%."
                                 : "Currently at \(model.uiSoc)%. VoltGuard will notify you at \(target)%.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button("Stop") {
                            viewModel.stopDischarge()
                            showDischargeAssistant = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("Target charge")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            "\(dischargeTarget)%",
                            value: $dischargeTarget,
                            in: VoltGuardConfig.Limits.dischargeTargetRange.lowerBound...maxValidDischargeTarget,
                            step: 5
                        )
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .disabled(!canStartDischarge)
                        .accessibilityLabel("Discharge target percentage")
                        .accessibilityValue("\(dischargeTarget) percent")

                        Button("Start") {
                            viewModel.startDischarge(target: dischargeTarget)
                            showDischargeAssistant = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canStartDischarge || dischargeTarget >= model.uiSoc)
                    }

                    if manualOnly {
                        let keyName = model.adapterCutoffKey?.rawValue ?? "AC cutoff"
                        Text(isNotPresent
                             ? "Automatic power cutoff is unavailable on this Mac. After starting, unplug your adapter until the battery reaches \(dischargeTarget)%."
                             : "macOS restricts automatic power cutoff (\(keyName)) on this Mac. After starting, unplug your adapter until the battery reaches \(dischargeTarget)%.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
