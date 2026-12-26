import SwiftUI
import VoltGuardCore

struct AdvancedSettingsView: View {
    @ObservedObject var configModel: ConfigDisplayModel
    @ObservedObject var telemetryModel: TelemetryDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var selectedSubSection: AdvancedSubSection = .hardware
    @State private var showResetConfirmation = false

    private var s: TelemetryDisplayModel.Snapshot { telemetryModel.snapshot }
    private var t: BatteryTelemetry { s.telemetry }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Advanced section", selection: $selectedSubSection) {
                ForEach(AdvancedSubSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            switch selectedSubSection {
            case .hardware:
                hardwareForm
            case .schedules:
                SchedulesTabView(model: configModel, viewModel: viewModel)
            case .maintenance:
                MaintenanceSettingsView(model: configModel, viewModel: viewModel)
            }
        }
    }

    private var hardwareForm: some View {
        let cfg = configModel.config
        let previewBclm = cfg.effectiveHardwareLimitForTarget

        return Form {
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
                    LabeledContent("Applied native limit") {
                        Text(s.lastAppliedBclm.map { "\($0)%" } ?? "n/a")
                            .font(.body.monospaced())
                            .monospacedDigit()
                    }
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
