import SwiftUI
import VoltGuardCore

struct PowerFlowHeaderView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    private var tempColor: Color {
        let temp = viewModel.telemetry.temperatureC
        if temp >= viewModel.config.heatProtectionMaxTempC { return .red }
        if temp >= viewModel.config.heatProtectionMaxTempC - 3.0 { return .orange }
        return .secondary
    }

    private var isBatteryBypassed: Bool {
        let t = viewModel.telemetry
        return viewModel.isConnected && t.externalConnected && !t.isCharging && abs(t.batteryPowerWatts) < 1.0
    }

    var body: some View {
        VStack(spacing: 9) {
            // Top bar: App title + Live mode badge + refresh
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(viewModel.isConnected ? viewModel.mode.accentColor : .secondary)
                    Text("VoltGuard")
                        .font(.system(size: 15, weight: .bold))
                }

                Spacer()

                if viewModel.isConnected {
                    ModeBadgePill(
                        text: viewModel.mode.shortBadgeTitle,
                        color: viewModel.mode.accentColor
                    )
                } else {
                    ModeBadgePill(
                        text: "Daemon Offline",
                        color: .red,
                        icon: "exclamationmark.triangle.fill"
                    )
                }

                Button {
                    viewModel.refreshNow()
                } label: {
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 20, height: 20)
                .help("Refresh status")
            }

            // Offline Banner
            if !viewModel.isConnected {
                offlineBanner
            } else {
                // Big SoC Readout + Temperature Pill + SoC Gauge
                VStack(spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Text("\(viewModel.telemetry.uiSoc)%")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .monospacedDigit()

                            VStack(alignment: .leading, spacing: 1) {
                                Text("Raw \(viewModel.telemetry.rawSoc)% • SMC BCLM \(bclmDisplayText)")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                if let statusNote = nonEmptyStatusNote {
                                    Text(statusNote)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer()

                        // Temperature Pill
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(VoltGuardFormatters.tempC(viewModel.telemetry.temperatureC))
                                .font(.system(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(tempColor)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tempColor.opacity(0.12))
                        )
                    }

                    // Battery fill gauge with charge limit marker
                    socGaugeBar

                    // Visual Power Flow Strip
                    powerFlowStrip
                }
            }

            // Transient notice / error bar
            if let banner = viewModel.statusBannerMessage {
                noticeStrip(text: banner, color: .green, icon: "checkmark.circle.fill")
            } else if viewModel.isConnected, let err = viewModel.errorMessage {
                noticeStrip(text: err, color: .orange, icon: "exclamationmark.circle.fill")
            }
        }
    }

    private var bclmDisplayText: String {
        if let live = viewModel.telemetry.smcBclm {
            return "\(live)"
        }
        if let target = viewModel.status?.targetBclm {
            return "\(target)"
        }
        return "--"
    }

    private var nonEmptyStatusNote: String? {
        guard let note = viewModel.status?.statusNote.trimmingCharacters(in: .whitespacesAndNewlines),
              !note.isEmpty else {
            return nil
        }
        return note
    }

    private var socGaugeBar: some View {
        GeometryReader { geo in
            let socFraction = max(0, min(1, Double(viewModel.telemetry.uiSoc) / 100.0))
            let limitFraction = max(0, min(1, Double(viewModel.config.chargeLimitUI) / 100.0))

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.08))

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(viewModel.mode.accentColor.gradient)
                    .frame(width: max(4, geo.size.width * socFraction))

                if viewModel.config.enabled && viewModel.config.chargeLimitUI < 100 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: 2, height: 10)
                        .offset(x: max(0, min(geo.size.width - 2, geo.size.width * limitFraction - 1)))
                }
            }
        }
        .frame(height: 7)
    }

    private var powerFlowStrip: some View {
        let t = viewModel.telemetry
        let adapterSubtitle: String = {
            if !t.externalConnected { return "Unplugged" }
            if t.adapterRatedWatts > 0 { return "\(t.adapterRatedWatts)W PD" }
            return "Connected"
        }()

        let batterySubtitle: String = {
            if isBatteryBypassed { return "Bypassed" }
            if t.batteryPowerWatts > 0.3 { return "Charging" }
            if t.batteryPowerWatts < -0.3 { return "Discharging" }
            return "Idle"
        }()

        let batteryColor: Color = {
            if isBatteryBypassed { return .green }
            if t.batteryPowerWatts > 0.3 { return .blue }
            if t.batteryPowerWatts < -0.3 { return .orange }
            return .secondary
        }()

        return HStack(spacing: 6) {
            powerNode(
                icon: t.externalConnected ? "powerplug.fill" : "powerplug",
                title: "Adapter",
                value: t.externalConnected ? VoltGuardFormatters.watts(t.adapterPowerWatts) : "0.0 W",
                subtitle: adapterSubtitle,
                tint: t.externalConnected ? .blue : .secondary
            )

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(t.externalConnected ? Color.blue.opacity(0.8) : Color.secondary.opacity(0.35))

            powerNode(
                icon: "laptopcomputer",
                title: "System",
                value: VoltGuardFormatters.watts(t.systemPowerWatts),
                subtitle: "Load",
                tint: .primary
            )

            Image(systemName: batteryFlowArrow)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(batteryColor.opacity(0.85))

            powerNode(
                icon: isBatteryBypassed ? "checkmark.shield.fill" : "battery.75percent",
                title: "Battery",
                value: VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true),
                subtitle: batterySubtitle,
                tint: batteryColor,
                highlighted: isBatteryBypassed
            )
        }
    }

    private var batteryFlowArrow: String {
        let w = viewModel.telemetry.batteryPowerWatts
        if isBatteryBypassed { return "minus" }
        if w > 0.3 { return "arrow.right" }
        if w < -0.3 { return "arrow.left" }
        return "minus"
    }

    private func powerNode(
        icon: String,
        title: String,
        value: String,
        subtitle: String,
        tint: Color,
        highlighted: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(highlighted ? tint : .primary)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(highlighted ? tint : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? tint.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? tint.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("voltguardd Daemon Not Running")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Install and start the privileged helper daemon to read telemetry and control SMC charging limits:")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Text("sudo ./scripts/install.sh")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .textSelection(.enabled)

                Spacer()

                Button("Retry") {
                    viewModel.refreshNow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if let err = viewModel.errorMessage {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.red.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
        )
    }

    private func noticeStrip(text: String, color: Color, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                viewModel.dismissNotices()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.12))
        )
    }
}
