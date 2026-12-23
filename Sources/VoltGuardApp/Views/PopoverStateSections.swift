import AppKit
import SwiftUI
import VoltGuardCore

struct PopoverConnectingSection: View {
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

struct PopoverOfflineSection: View {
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

struct PopoverManualDischargeBanner: View {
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

struct PopoverInlineDiagnosticsWrapper: View {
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
