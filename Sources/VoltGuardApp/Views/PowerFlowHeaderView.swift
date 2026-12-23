import SwiftUI
import VoltGuardCore

struct PowerFlowHeaderView: View {
    @ObservedObject var model: HeaderDisplayModel
    let viewModel: VoltGuardViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: HeaderDisplayModel.Snapshot { model.snapshot }

    private var plainPrimaryStatus: String {
        if !s.limitEnabled {
            return s.isCharging ? "Charging (VoltGuard off)" : (s.externalConnected ? "Power adapter connected" : "Running on battery")
        }
        switch s.mode {
        case .disabled:
            return "VoltGuard off"
        case .onBattery:
            return "Running on battery"
        case .charging:
            return "Charging to \(s.chargeLimitUI)%"
        case .holdingOnAC:
            return "Charging on hold at \(s.chargeLimitUI)%"
        case .sailing:
            return "Charging resumes at \(s.sailingLowerBound)%"
        case .pausedOnAC:
            return "Charging paused"
        case .topUp:
            return s.fullyCharged || s.uiSoc >= 100 ? "Fully charged (100%)" : "Charging to 100%"
        case .heatProtected:
            return "Paused until battery cools"
        case .discharging:
            return "Discharging battery"
        case .dischargingManualNeeded:
            return "Unplug to discharge"
        case .calibrating:
            return "Calibrating battery"
        }
    }

    private var secondaryDetailLine: String? {
        var parts: [String] = []

        if s.mode == .charging, let mins = s.estimatedMinutesToLimit, let fmt = VoltGuardFormatters.timeRemaining(mins) {
            parts.append("\(fmt) to \(s.chargeLimitUI)%")
        } else if s.mode == .topUp, s.isCharging, let fmt = VoltGuardFormatters.timeRemaining(s.systemTimeRemainingMin) {
            parts.append("\(fmt) until full")
        } else if !s.externalConnected, let fmt = VoltGuardFormatters.timeRemaining(s.systemTimeRemainingMin) {
            parts.append("\(fmt) remaining")
        }

        if s.externalConnected {
            if s.adapterRatedWatts > 0 {
                parts.append("Power adapter (\(s.adapterRatedWatts) W)")
            } else {
                parts.append("Power adapter")
            }
        }

        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }

    private var isTemperatureAlert: Bool {
        s.heatProtectionEnabled && s.temperatureC >= s.heatMaxTempC - 3.0
    }

    private var temperatureTint: Color {
        if s.heatProtectionEnabled && s.temperatureC >= s.heatMaxTempC { return VoltGuardColors.red }
        if s.heatProtectionEnabled && s.temperatureC >= s.heatMaxTempC - 3.0 { return VoltGuardColors.amber }
        return VoltGuardColors.secondaryText
    }

    private var batteryFlowText: String {
        if s.externalConnected && !s.isCharging && abs(s.batteryPowerWatts) < 0.3 {
            return "Wall Power"
        }
        return VoltGuardFormatters.watts(s.batteryPowerWatts, signed: true)
    }

    private var batteryFlowTint: Color {
        if s.batteryPowerWatts > 0.3 { return VoltGuardColors.green }
        if s.batteryPowerWatts < -0.3 { return VoltGuardColors.amber }
        return .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top bar: Function title ("Battery") + subtle spinner + master switch
            HStack(alignment: .center, spacing: 8) {
                Text("Battery")
                    .font(.headline)

                if model.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Updating status")
                } else if case .reconnecting = s.connectionState {
                    Text("Reconnecting…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if s.connectionState.isConnected {
                    Toggle(
                        "Enable VoltGuard",
                        isOn: Binding(
                            get: { s.limitEnabled },
                            set: { viewModel.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Enable VoltGuard charge limiter")
                }
            }

            // Hero battery percentage + plain-language status + temperature + battery gauge + live power flow
            if s.connectionState.isConnected {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(s.hasSocReading ? VoltGuardFormatters.percent(s.uiSoc) : "--")
                            .font(.system(.largeTitle, design: .default).weight(.semibold))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Image(systemName: statusSymbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(s.mode.statusTint)
                                    .accessibilityHidden(true)
                                Text(plainPrimaryStatus)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let detail = secondaryDetailLine {
                                Text(detail)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(VoltGuardColors.secondaryText)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        if s.hasTemperatureReading {
                            HStack(spacing: 3) {
                                Image(systemName: "thermometer.medium")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                                Text(VoltGuardFormatters.temperature(s.temperatureC))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(temperatureTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isTemperatureAlert ? temperatureTint.opacity(0.16) : Color.primary.opacity(0.08))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(
                                                isTemperatureAlert ? temperatureTint.opacity(0.32) : Color.primary.opacity(0.10),
                                                lineWidth: 0.6
                                            )
                                    )
                            )
                            .accessibilityLabel("Battery temperature")
                            .accessibilityValue(VoltGuardFormatters.temperature(s.temperatureC))
                        }
                    }

                    AppleBatteryBar(
                        fraction: s.hasSocReading ? Double(s.uiSoc) / 100.0 : 0,
                        tint: s.mode.batteryBarTint,
                        height: 8,
                        limitFraction: (s.limitEnabled && s.chargeLimitUI < 100)
                            ? Double(s.chargeLimitUI) / 100.0
                            : nil,
                        sailingLowerFraction: (s.limitEnabled && s.sailingModeEnabled && s.chargeLimitUI < 100)
                            ? Double(s.sailingLowerBound) / 100.0
                            : nil,
                        accessibilityTitle: "Battery charge",
                        accessibilityText: s.hasSocReading
                            ? "\(s.uiSoc) percent, \(plainPrimaryStatus)"
                            : "Unavailable"
                    )

                    liveTelemetryStrip
                }
            }

            // Persistent hardware write failure banner (honest SMC error propagation)
            if s.connectionState.isConnected, let hwErr = s.lastHardwareError {
                inlineNotice(
                    text: "Could not apply SMC change: \(hwErr)",
                    tint: VoltGuardColors.red,
                    icon: "exclamationmark.triangle.fill",
                    dismissible: false
                )
            }

            // Transient notice or command error
            if let banner = model.statusBannerMessage {
                inlineNotice(text: banner, tint: VoltGuardColors.green, icon: "checkmark.circle.fill", dismissible: true)
            } else if s.connectionState.isConnected, let err = model.errorMessage {
                inlineNotice(text: err, tint: VoltGuardColors.amber, icon: "exclamationmark.circle.fill", dismissible: true)
            }
        }
    }

    private var liveTelemetryStrip: some View {
        AppleGroupSurface(padding: 9) {
            VStack(spacing: 7) {
                HStack(spacing: 0) {
                    powerFlowMetric(
                        title: "Adapter",
                        value: s.externalConnected ? VoltGuardFormatters.watts(s.adapterPowerWatts) : "Unplugged",
                        symbol: "powerplug.fill",
                        tint: s.externalConnected ? .primary : VoltGuardColors.secondaryText
                    )
                    Divider()
                        .frame(height: 24)
                    powerFlowMetric(
                        title: "System",
                        value: VoltGuardFormatters.watts(s.systemPowerWatts),
                        symbol: "laptopcomputer",
                        tint: .primary
                    )
                    Divider()
                        .frame(height: 24)
                    powerFlowMetric(
                        title: "Battery",
                        value: batteryFlowText,
                        symbol: s.batteryPowerWatts > 0.3 ? "bolt.fill" : "battery.75percent",
                        tint: batteryFlowTint
                    )
                }

                Divider()

                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Text("Raw \(VoltGuardFormatters.percent(s.rawSoc))")
                        backendBadgeText
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VoltGuardColors.secondaryText)
                    .monospacedDigit()

                    Spacer(minLength: 4)

                    HStack(spacing: 8) {
                        if s.designCapacityMah > 0 {
                            Text("Health \(VoltGuardFormatters.percentOneDecimal(min(100.0, max(0.0, s.healthPercent))))")
                        }
                        if s.cycleCount > 0 {
                            Text("\(s.cycleCount) cycles")
                        }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VoltGuardColors.secondaryText)
                    .monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder
    private var backendBadgeText: some View {
        switch s.chargeControlBackend {
        case .intelBCLM:
            Text("BCLM \(s.liveBclm.map(String.init) ?? "--")")
        case .appleSiliconFirmware:
            if let lo = s.firmwareLower, let hi = s.firmwareUpper {
                Text("FW \(lo)–\(hi)%")
            } else {
                Text("FW --")
            }
        case .appleSiliconCHTE, .appleSiliconCH0B:
            Text("\(s.chargeControlBackend.shortBadgeLabel) \(s.chargingInhibited ? "Hold" : "On")")
        case .appleSiliconPowerUI:
            Text("Native \(s.chargeLimitUI)%")
        case .unsupported:
            Text("Read-Only")
        }
    }

    private func powerFlowMetric(title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VoltGuardColors.secondaryText)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VoltGuardColors.secondaryText)
            }
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var statusSymbolName: String {
        switch s.mode {
        case .charging, .topUp: return "bolt.fill"
        case .holdingOnAC: return "powerplug.fill"
        case .sailing: return "wind"
        case .pausedOnAC: return "pause.circle.fill"
        case .heatProtected: return "flame.fill"
        case .dischargingManualNeeded: return "exclamationmark.triangle.fill"
        case .discharging: return "arrow.down.circle.fill"
        case .calibrating: return "dial.medium.fill"
        case .onBattery: return "battery.75percent"
        case .disabled: return "bolt.slash"
        }
    }

    private func inlineNotice(text: String, tint: Color, icon: String, dismissible: Bool) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if dismissible {
                Button {
                    viewModel.dismissNotices()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notice")
                .help("Dismiss")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.5)
                )
        )
    }
}
