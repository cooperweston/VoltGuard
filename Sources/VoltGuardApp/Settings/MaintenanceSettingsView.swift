import SwiftUI
import VoltGuardCore

struct MaintenanceSettingsView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var selectedHoldMinutes: Int = 30
    @State private var showCalibrationConfirmation = false
    @State private var showCancelCalibrationConfirmation = false
    @State private var showDischargeConfirmation = false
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
                        Button("Start Discharge…") {
                            showDischargeConfirmation = true
                        }
                        .disabled(!model.isConnected || !model.config.enabled || model.config.calibration.isActive || dischargeTarget >= model.uiSoc)
                    }

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(VoltGuardColors.amber)
                            .accessibilityHidden(true)
                        Text("Deep discharges add battery cycle wear. Hardware AC cutoff in clamshell mode may trigger immediate sleep; VoltGuard clears AC cutoff before sleep.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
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
            "Start Forced Discharge?",
            isPresented: $showDischargeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Start Discharge", role: .destructive) {
                viewModel.startDischarge(target: dischargeTarget)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let unplugNote = ch0jRestricted
                ? " You will need to unplug your power adapter until the battery reaches \(dischargeTarget)%."
                : " In clamshell mode, hardware AC cutoff may trigger immediate sleep; VoltGuard clears AC cutoff before sleep."
            Text("Discharging from \(model.uiSoc)% to \(dischargeTarget)% adds battery cycle wear.\(unplugNote)")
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
