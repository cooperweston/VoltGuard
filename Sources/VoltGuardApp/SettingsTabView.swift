import SwiftUI
import VoltGuardCore

struct SettingsTabView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    @AppStorage("showPercentageInMenuBar") private var showPercentageInMenuBar = true
    @AppStorage("showWattsInMenuBar") private var showWattsInMenuBar = false

    @State private var confirmResetExpanded = false

    var body: some View {
        VStack(spacing: 11) {
            masterAndOffsetCard
            menuBarDisplayCard
            powerAndSleepCard
            systemCard
            appleBatteryTipCard
            dangerAndQuitCard
        }
    }

    // MARK: - Master Control & Intel Offset

    private var masterAndOffsetCard: some View {
        let cfg = viewModel.config
        let previewLimit = cfg.chargeLimitUI
        let previewBclm = cfg.effectiveHardwareLimitForTarget

        return VGCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CardSectionHeader(title: "VoltGuard Engine", systemImage: "bolt.shield", tint: .blue)
                    Spacer()
                    Toggle(
                        "Enable VoltGuard",
                        isOn: Binding(
                            get: { viewModel.config.enabled },
                            set: { viewModel.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Intel T2 Hardware Offset")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Stepper(
                            "\(cfg.hardwareOffset)%",
                            value: Binding(
                                get: { viewModel.config.hardwareOffset },
                                set: { viewModel.setHardwareOffset($0) }
                            ),
                            in: 0...5
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .disabled(!viewModel.isConnected)
                    }

                    Text("Intel T2 Macs report UI battery % roughly 3% higher than SMC BCLM. With offset \(cfg.hardwareOffset)%, target \(previewLimit)% writes SMC BCLM \(previewBclm).")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Menu Bar Display

    private var menuBarDisplayCard: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 8) {
                CardSectionHeader(title: "Menu Bar Display", systemImage: "menubar.rectangle", tint: .teal)

                Toggle("Show Battery Percentage", isOn: $showPercentageInMenuBar)
                    .font(.system(size: 11.5))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Toggle("Show Live Power (Watts)", isOn: $showWattsInMenuBar)
                    .font(.system(size: 11.5))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Power & Sleep

    private var powerAndSleepCard: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 8) {
                CardSectionHeader(title: "Power & Sleep", systemImage: "moon.zzz.fill", tint: .indigo)

                Toggle(
                    "Enforce Limit on Sleep / Wake",
                    isOn: Binding(
                        get: { viewModel.config.enforceOnSleepWake },
                        set: { viewModel.setEnforceOnSleepWake($0) }
                    )
                )
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!viewModel.isConnected)

                Toggle(
                    "Prevent Sleep During Active Ops",
                    isOn: Binding(
                        get: { viewModel.config.preventSleepDuringActiveOps },
                        set: { viewModel.setPreventSleepDuringActiveOps($0) }
                    )
                )
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!viewModel.isConnected)

                Text("Keeps your Mac awake while Top Up, Discharge, or Calibration is actively running.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - System / Launch at Login

    private var systemCard: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 8) {
                CardSectionHeader(title: "Startup", systemImage: "power", tint: .green)

                Toggle(
                    "Launch Menu Bar App at Login",
                    isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { viewModel.setLaunchAtLogin($0) }
                    )
                )
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.small)

                Text("Manages ~/Library/LaunchAgents/com.voltguard.app.plist for your user account.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - macOS Battery Health Tip

    private var appleBatteryTipCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 13))
                .foregroundStyle(.yellow)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("macOS Battery Health Tip")
                    .font(.system(size: 11, weight: .semibold))
                Text("Disable macOS \"Optimized Battery Charging\" in System Settings → Battery → Battery Health so macOS doesn't conflict with VoltGuard's SMC limit.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.yellow.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.yellow.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Reset & Quit

    private var dangerAndQuitCard: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 9) {
                if confirmResetExpanded {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Reset SMC to Apple Defaults (100%)?")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.red)
                        Text("This writes BCLM = 100, clears active Top Up / Pause / Calibration, and restores default Apple charging behavior.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Cancel") {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    confirmResetExpanded = false
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Spacer()

                            Button("Confirm Reset", role: .destructive) {
                                viewModel.resetToAppleDefaults()
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    confirmResetExpanded = false
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.red.opacity(0.08))
                    )
                } else {
                    Button(role: .destructive) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            confirmResetExpanded = true
                        }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.counterclockwise")
                            Text("Reset SMC to Apple Defaults (100%)")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected)
                }

                Divider()

                HStack(alignment: .center, spacing: 8) {
                    Text("The background daemon (voltguardd) keeps enforcing your hardware limit even after quitting the menu bar app.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Quit") {
                        viewModel.quitApp()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }
}
