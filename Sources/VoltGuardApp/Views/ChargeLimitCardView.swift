import SwiftUI
import VoltGuardCore

struct ChargeLimitCardView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    private let presets = [60, 75, 80, 90, 100]

    private var isCalibrationActive: Bool {
        model.config.calibration.isActive
    }

    private var controlsDisabled: Bool {
        !model.isConnected || !model.config.enabled || isCalibrationActive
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
        }
    }
}
