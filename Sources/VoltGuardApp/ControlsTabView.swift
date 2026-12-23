import SwiftUI
import VoltGuardCore

/// Charging Settings pane inside the native macOS Settings window (`Form(.grouped)`).
struct ControlsTabView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    private let autoRevertOptions: [(label: String, minutes: Int)] = [
        ("Never (stay until unplugged)", 0),
        ("30 minutes after reaching 100%", 30),
        ("1 hour after reaching 100%", 60),
        ("2 hours after reaching 100%", 120),
        ("4 hours after reaching 100%", 240),
    ]

    var body: some View {
        let cfg = model.config
        let lowerBound = cfg.sailingLowerBound()
        let maxTempInt = Int(cfg.heatProtectionMaxTempC.rounded())
        let resumeTempInt = Int(cfg.heatProtectionResumeTempC.rounded())

        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Charge limit")
                        Spacer()
                        Text("\(Int(model.sliderLimit.rounded()))%")
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                    }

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
                    .disabled(!model.isConnected || !cfg.enabled || cfg.calibration.isActive)
                    .accessibilityLabel("Default charge limit")
                    .accessibilityValue("\(Int(model.sliderLimit.rounded())) percent")
                    .onChange(of: model.sliderLimit) { _, newValue in
                        viewModel.scheduleKeyboardSliderCommit(for: newValue)
                    }
                    .onDisappear {
                        viewModel.cancelSliderDebounce()
                        model.isEditingLimitSlider = false
                    }
                }

                Picker(
                    "Top Up automatic revert",
                    selection: Binding(
                        get: { model.config.topUpAutoRevertMinutes },
                        set: { viewModel.setTopUpAutoRevertMinutes($0) }
                    )
                ) {
                    ForEach(autoRevertOptions, id: \.minutes) { option in
                        Text(option.label).tag(option.minutes)
                    }
                    if !autoRevertOptions.contains(where: { $0.minutes == model.config.topUpAutoRevertMinutes }) {
                        Text("\(model.config.topUpAutoRevertMinutes) minutes (custom)")
                            .tag(model.config.topUpAutoRevertMinutes)
                    }
                }
                .disabled(!model.isConnected || !cfg.enabled)
            } header: {
                Text("Charge Limit & Top Up")
            } footer: {
                Text("Automatic Top Up revert prevents a plugged-in Mac from remaining at 100% indefinitely if you forget to unplug.")
            }

            Section {
                Toggle(
                    "Enable charge window (Sailing Mode)",
                    isOn: Binding(
                        get: { model.config.sailingModeEnabled },
                        set: { viewModel.toggleSailing(enabled: $0) }
                    )
                )
                .disabled(!model.isConnected || !cfg.enabled || !model.chargeControlBackend.supportsSailingWindow)

                if cfg.sailingModeEnabled && model.chargeControlBackend.supportsSailingWindow {
                    LabeledContent("Resume charging at") {
                        Stepper(
                            "\(lowerBound)%",
                            onIncrement: cfg.nextSailingLowerBound(increment: true).map { next in
                                { viewModel.setSailingLowerBound(next) }
                            },
                            onDecrement: cfg.nextSailingLowerBound(increment: false).map { prev in
                                { viewModel.setSailingLowerBound(prev) }
                            }
                        )
                        .monospacedDigit()
                        .disabled(!model.isConnected || !cfg.enabled)
                        .accessibilityLabel("Resume charging at")
                        .accessibilityValue("\(lowerBound) percent")
                    }

                    LabeledContent("Active window") {
                        Text(cfg.chargeLimitUI >= 100
                             ? "Inactive while limit is 100%"
                             : (lowerBound >= cfg.chargeLimitUI
                                ? "Inactive while limit is \(cfg.chargeLimitUI)%"
                                : "Charges to \(cfg.chargeLimitUI)%, resumes at \(lowerBound)%"))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } header: {
                Text("Charge Window")
            } footer: {
                if model.chargeControlBackend.supportsSailingWindow {
                    Text("Allows the battery to drift naturally across the configured window on wall power instead of repeatedly micro-charging.")
                } else {
                    Text("Charge Window is unavailable when using \(model.chargeControlBackend.displayName), which manages a single upper limit.")
                }
            }

            Section {
                Toggle(
                    "Pause charging when battery is warm",
                    isOn: Binding(
                        get: { model.config.heatProtectionEnabled },
                        set: { viewModel.toggleHeatProtection(enabled: $0) }
                    )
                )
                .disabled(!model.isConnected || !cfg.enabled)

                if cfg.heatProtectionEnabled {
                    LabeledContent("Pause charging at") {
                        Stepper(
                            VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionMaxTempC),
                            value: Binding(
                                get: { maxTempInt },
                                set: { newMax in
                                    let clampedRes = min(Double(newMax - 1), model.config.heatProtectionResumeTempC)
                                    viewModel.setHeatThresholds(maxC: Double(newMax), resumeC: clampedRes)
                                }
                            ),
                            in: Int(VoltGuardConfig.Limits.heatMaxTempRange.lowerBound)...Int(VoltGuardConfig.Limits.heatMaxTempRange.upperBound)
                        )
                        .monospacedDigit()
                        .disabled(!model.isConnected || !cfg.enabled)
                        .accessibilityLabel("Pause charging temperature")
                        .accessibilityValue(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionMaxTempC))
                    }

                    LabeledContent("Resume charging at") {
                        Stepper(
                            VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionResumeTempC),
                            value: Binding(
                                get: { resumeTempInt },
                                set: { newRes in
                                    viewModel.setHeatThresholds(
                                        maxC: model.config.heatProtectionMaxTempC,
                                        resumeC: Double(newRes)
                                    )
                                }
                            ),
                            in: Int(VoltGuardConfig.Limits.heatResumeMinTemp)...max(Int(VoltGuardConfig.Limits.heatResumeMinTemp), maxTempInt - 1)
                        )
                        .monospacedDigit()
                        .disabled(!model.isConnected || !cfg.enabled)
                        .accessibilityLabel("Resume charging temperature")
                        .accessibilityValue(VoltGuardFormatters.temperatureThreshold(cfg.heatProtectionResumeTempC))
                    }

                    LabeledContent("Current battery temperature") {
                        Text(VoltGuardFormatters.temperature(model.roundedTempC))
                            .monospacedDigit()
                            .foregroundStyle(model.heatPaused ? VoltGuardColors.amber : .secondary)
                    }
                }
            } header: {
                Text("Heat Protection")
            } footer: {
                Text("Automatically pauses charging if battery thermistors exceed the upper threshold and resumes once cooled below the resume threshold.")
            }

            Section {
                Toggle(
                    "Enforce charge limit on sleep and wake",
                    isOn: Binding(
                        get: { model.config.enforceOnSleepWake },
                        set: { viewModel.setEnforceOnSleepWake($0) }
                    )
                )
                .disabled(!model.isConnected)

                Toggle(
                    "Prevent idle sleep during active operations",
                    isOn: Binding(
                        get: { model.config.preventSleepDuringActiveOps },
                        set: { viewModel.setPreventSleepDuringActiveOps($0) }
                    )
                )
                .disabled(!model.isConnected)
            } header: {
                Text("Power & Sleep")
            } footer: {
                Text("Keeps your Mac awake while Top Up, Discharge, or Calibration is actively running on power. Forced AC cutoff is always cleared before sleep for hardware safety.")
            }
        }
        .formStyle(.grouped)
    }
}
