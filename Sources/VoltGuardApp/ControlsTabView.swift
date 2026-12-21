import SwiftUI
import VoltGuardCore

struct ControlsTabView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    @State private var selectedHoldMinutes: Int = 30
    private let holdOptions = [15, 30, 60]

    var body: some View {
        VStack(spacing: 11) {
            ChargeLimitCardView(viewModel: viewModel)
            sailingCard
            heatProtectionCard
            calibrationCard
        }
    }

    // MARK: - Sailing Mode Card

    private var sailingCard: some View {
        let cfg = viewModel.config
        let diff = max(2, min(30, cfg.sailingDifference))
        let lowerBound = max(15, cfg.chargeLimitUI - diff)

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    CardSectionHeader(title: "Sailing Mode", systemImage: "wind", tint: .green)
                    if viewModel.status?.sailingHolding == true {
                        ModeBadgePill(text: "Holding", color: .green)
                    }
                    Spacer()
                    Toggle(
                        "Sailing Mode",
                        isOn: Binding(
                            get: { viewModel.config.sailingModeEnabled },
                            set: { viewModel.toggleSailing(enabled: $0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                }

                if cfg.sailingModeEnabled {
                    HStack {
                        Text("Sailing Range")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            "\(diff)%",
                            value: Binding(
                                get: { max(2, min(30, viewModel.config.sailingDifference)) },
                                set: { viewModel.setSailingDifference($0) }
                            ),
                            in: 2...30
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                    }

                    Text("Sails between \(lowerBound)% and \(cfg.chargeLimitUI)% on wall power to avoid constant micro-charging cycles.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Prevents micro-cycling by letting charge drift naturally before topping back up to your limit.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Heat Protection Card

    private var heatProtectionCard: some View {
        let cfg = viewModel.config
        let maxTempInt = Int(cfg.heatProtectionMaxTempC.rounded())
        let resumeTempInt = Int(cfg.heatProtectionResumeTempC.rounded())
        let currentTemp = viewModel.telemetry.temperatureC

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    CardSectionHeader(title: "Heat Protection", systemImage: "flame.fill", tint: .orange)
                    if viewModel.status?.heatPaused == true {
                        ModeBadgePill(text: "Paused", color: .orange)
                    }
                    Spacer()
                    Text(VoltGuardFormatters.tempC(currentTemp))
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(currentTemp >= cfg.heatProtectionMaxTempC ? .red : .secondary)

                    Toggle(
                        "Heat Protection",
                        isOn: Binding(
                            get: { viewModel.config.heatProtectionEnabled },
                            set: { viewModel.toggleHeatProtection(enabled: $0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                }

                if cfg.heatProtectionEnabled {
                    HStack {
                        Text("Pause charging at")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            "\(maxTempInt)°C",
                            value: Binding(
                                get: { max(35, min(50, Int(viewModel.config.heatProtectionMaxTempC.rounded()))) },
                                set: { newMax in
                                    let clampedResume = min(Double(newMax - 1), viewModel.config.heatProtectionResumeTempC)
                                    viewModel.setHeatThresholds(maxC: Double(newMax), resumeC: clampedResume)
                                }
                            ),
                            in: 35...50
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                    }

                    HStack {
                        Text("Resume charging at")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            "\(resumeTempInt)°C",
                            value: Binding(
                                get: {
                                    let upper = max(30, min(45, maxTempInt - 1))
                                    return max(30, min(upper, Int(viewModel.config.heatProtectionResumeTempC.rounded())))
                                },
                                set: { newResume in
                                    viewModel.setHeatThresholds(
                                        maxC: viewModel.config.heatProtectionMaxTempC,
                                        resumeC: Double(newResume)
                                    )
                                }
                            ),
                            in: 30...max(30, min(45, maxTempInt - 1))
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                    }
                } else {
                    Text("Automatically pauses charging if battery temperature rises too high under heavy load.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Calibration Mode Card

    private var calibrationCard: some View {
        let cal = viewModel.config.calibration

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    CardSectionHeader(title: "Calibration Mode", systemImage: "dial.medium.fill", tint: .purple)
                    Spacer()
                    if cal.isActive {
                        ModeBadgePill(text: "Step \(cal.phase.stepIndex)/6", color: .purple)
                    }
                }

                Text("Full 6-step cycle: 100% → Hold → 15% → Hold → 100% → Hold → Restore limit. Keeps battery percentage readings accurate.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if cal.isActive {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(cal.phase.displayName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.purple)
                            Spacer()
                            if cal.phase.isHoldPhase, let started = cal.phaseStartedAt {
                                let elapsed = max(0, Int(Date().timeIntervalSince(started)))
                                let remaining = max(0, cal.holdDurationSeconds - elapsed)
                                Text("\(VoltGuardFormatters.uptime(remaining)) left")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // 6-step segmented progress bar
                        HStack(spacing: 4) {
                            ForEach(1...6, id: \.self) { step in
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(step <= cal.phase.stepIndex ? Color.purple : Color.primary.opacity(0.10))
                                    .frame(height: 6)
                            }
                        }

                        if cal.needsManualUnplug {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: "powerplug.portrait.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Action Required: Unplug Power Adapter")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.orange)
                                    Text("Unplug AC power so the battery can discharge down to 15%. Reconnect when prompted.")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.orange.opacity(0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
                            )
                        }

                        HStack {
                            Spacer()
                            Button("Cancel Calibration", role: .destructive) {
                                viewModel.stopCalibration()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("Hold duration:")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Picker("Hold Duration", selection: $selectedHoldMinutes) {
                            ForEach(holdOptions, id: \.self) { mins in
                                Text("\(mins) min").tag(mins)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)

                        Button("Start") {
                            viewModel.startCalibration(holdMinutes: selectedHoldMinutes)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                    }
                }
            }
        }
    }
}
