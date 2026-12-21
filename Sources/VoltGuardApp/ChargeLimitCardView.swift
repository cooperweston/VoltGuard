import SwiftUI
import VoltGuardCore

struct ChargeLimitCardView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    @State private var showDischargePicker = false
    @State private var dischargeTarget: Int = 50

    private let presets = [60, 75, 80, 90, 100]

    private var isDischargeActive: Bool {
        viewModel.config.dischargeTargetUI != nil
    }

    private var ch0jRestricted: Bool {
        guard let cap = viewModel.status?.ch0jCapability else { return false }
        return cap == .restrictedByOS || cap == .notPresent
    }

    var body: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 10) {
                // Header + live target badge
                HStack {
                    CardSectionHeader(title: "Charge Limit", systemImage: "gauge.with.dots.needle.67percent", tint: .blue)
                    Spacer()
                    let limitInt = Int(viewModel.sliderLimit.rounded())
                    Text(limitInt >= 100 ? "Target 100% (Full)" : "Target \(limitInt)% → SMC \(viewModel.effectivePreviewBclm)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(.blue)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.blue.opacity(0.12))
                        )
                }

                // Slider
                VStack(spacing: 4) {
                    Slider(
                        value: $viewModel.sliderLimit,
                        in: 20...100,
                        step: 1
                    ) { editing in
                        viewModel.isEditingLimitSlider = editing
                        if !editing {
                            viewModel.setChargeLimit(Int(viewModel.sliderLimit.rounded()))
                        }
                    }
                    .disabled(!viewModel.isConnected || !viewModel.config.enabled)

                    HStack {
                        Text("20%")
                        Spacer()
                        Text("60%")
                        Spacer()
                        Text("100%")
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                }

                // Quick Preset Pills
                HStack(spacing: 6) {
                    ForEach(presets, id: \.self) { preset in
                        let isSelected = Int(viewModel.sliderLimit.rounded()) == preset
                        Button {
                            viewModel.setChargeLimit(preset)
                        } label: {
                            Text("\(preset)%")
                                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
                    }
                }

                Divider()
                    .padding(.vertical, 1)

                // Quick Action Buttons Row
                HStack(spacing: 7) {
                    quickActionButton(
                        title: viewModel.config.pauseChargingActive ? "Resume" : "Pause Now",
                        icon: viewModel.config.pauseChargingActive ? "play.fill" : "pause.fill",
                        isActive: viewModel.config.pauseChargingActive,
                        activeColor: .green
                    ) {
                        viewModel.togglePauseCharging()
                    }

                    quickActionButton(
                        title: viewModel.config.topUpActive ? "Cancel Top Up" : "Top Up 100%",
                        icon: "bolt.fill",
                        isActive: viewModel.config.topUpActive,
                        activeColor: .orange
                    ) {
                        viewModel.toggleTopUp()
                    }

                    quickActionButton(
                        title: isDischargeActive ? "Stop (\(viewModel.config.dischargeTargetUI ?? 0)%)" : "Discharge",
                        icon: "arrow.down.circle.fill",
                        isActive: isDischargeActive || showDischargePicker,
                        activeColor: .red
                    ) {
                        if isDischargeActive {
                            viewModel.stopDischarge()
                            showDischargePicker = false
                        } else {
                            let suggested = max(20, min(80, viewModel.telemetry.uiSoc - 10))
                            dischargeTarget = suggested
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showDischargePicker.toggle()
                            }
                        }
                    }
                }

                // Inline Discharge Target Controls
                if showDischargePicker || isDischargeActive {
                    VStack(alignment: .leading, spacing: 7) {
                        if isDischargeActive {
                            HStack {
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(.red)
                                Text("Discharging down to \(viewModel.config.dischargeTargetUI ?? 0)%")
                                    .font(.system(size: 11, weight: .semibold))
                                Spacer()
                                Button("Stop") {
                                    viewModel.stopDischarge()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text("Target SoC:")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Stepper("\(dischargeTarget)%", value: $dischargeTarget, in: 15...95, step: 5)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                Spacer()
                                Button("Start") {
                                    viewModel.startDischarge(target: dischargeTarget)
                                    showDischargePicker = false
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                                .disabled(!viewModel.isConnected)
                            }
                        }

                        if ch0jRestricted {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "info.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.orange)
                                Text("macOS restricts hardware AC cutoff (CH0J) on this Mac. Unplug the power adapter to discharge; VoltGuard will alert/resume at your target.")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.red.opacity(0.07))
                    )
                }
            }
        }
    }

    private func quickActionButton(
        title: String,
        icon: String,
        isActive: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? activeColor : Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? activeColor.opacity(0.9) : Color.primary.opacity(0.06), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.isConnected || !viewModel.config.enabled)
    }
}
