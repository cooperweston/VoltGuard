import SwiftUI
import VoltGuardCore

struct TelemetryTabView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    private var t: BatteryTelemetry {
        viewModel.telemetry
    }

    var body: some View {
        VStack(spacing: 11) {
            batteryHealthCard
            cellBalanceCard
            thermistorsCard
            adapterCard
            smcDiagnosticsCard
        }
    }

    // MARK: - Battery Health & Capacity

    private var batteryHealthCard: some View {
        let healthColor: Color = t.healthPercent >= 80 ? .green : (t.healthPercent >= 70 ? .orange : .red)
        let voltageV = Double(t.voltageMv) / 1000.0
        let currentA = Double(t.amperageMa) / 1000.0

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    CardSectionHeader(title: "Battery Health & Capacity", systemImage: "heart.text.square.fill", tint: healthColor)
                    Spacer()
                    Text(String(format: "%.1f%%", t.healthPercent))
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(healthColor)
                }

                // Health bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(healthColor.gradient)
                            .frame(width: max(4, geo.size.width * max(0, min(1, t.healthPercent / 100.0))))
                    }
                }
                .frame(height: 6)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 7) {
                    metricTile(label: "Current Capacity", value: "\(t.currentCapacityMah) mAh")
                    metricTile(label: "Max / Design", value: "\(t.maxCapacityMah) / \(t.designCapacityMah) mAh")
                    metricTile(label: "Cycle Count", value: "\(t.cycleCount) / \(t.designCycleCount)")
                    metricTile(
                        label: "Voltage / Current",
                        value: String(format: "%.2f V • %+.2f A", voltageV, currentA)
                    )
                }

                if let remaining = VoltGuardFormatters.timeRemaining(t.timeRemainingMin) {
                    HStack {
                        Text(t.isCharging ? "Est. Time to Target/Full" : "Est. Time Remaining")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(remaining)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Cell Voltage Balance

    private var cellBalanceCard: some View {
        let delta = t.cellDeltaMv
        let deltaColor: Color = delta < 50 ? .green : (delta <= 100 ? .orange : .red)
        let labels = ["BC1V", "BC2V", "BC3V", "BC4V"]

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    CardSectionHeader(title: "Cell Voltage Balance", systemImage: "chart.bar.xaxis", tint: deltaColor)
                    Spacer()
                    ModeBadgePill(text: "Δ \(delta) mV", color: deltaColor)
                }

                if t.cellVoltagesMv.isEmpty {
                    Text("Cell voltage sensors unavailable.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(t.cellVoltagesMv.enumerated()), id: \.offset) { idx, mv in
                            let keyLabel = idx < labels.count ? labels[idx] : "Cell \(idx + 1)"
                            // Li-Po per-cell range roughly 3000mV – 4350mV
                            let frac = max(0.05, min(1.0, Double(mv - 3000) / 1350.0))

                            HStack(spacing: 8) {
                                Text("Cell \(idx + 1)")
                                    .font(.system(size: 11, weight: .medium))
                                    .frame(width: 40, alignment: .leading)
                                Text(keyLabel)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .leading)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .fill(Color.primary.opacity(0.08))
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .fill(deltaColor.opacity(0.85))
                                            .frame(width: geo.size.width * frac)
                                    }
                                }
                                .frame(height: 8)

                                Text("\(mv) mV")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .frame(width: 58, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Thermistors

    private var thermistorsCard: some View {
        let sortedKeys = t.thermistorTempsC.keys.sorted()

        return VGCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardSectionHeader(title: "Battery Thermistors", systemImage: "thermometer.high", tint: .orange)
                    Spacer()
                    Text("Avg \(VoltGuardFormatters.tempC(t.temperatureC))")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if sortedKeys.isEmpty {
                    Text("No individual thermistor sensors reported.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 7) {
                        ForEach(sortedKeys, id: \.self) { key in
                            let val = t.thermistorTempsC[key] ?? 0
                            VStack(alignment: .leading, spacing: 2) {
                                Text(key)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(VoltGuardFormatters.tempC(val))
                                    .font(.system(size: 12, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(val >= viewModel.config.heatProtectionMaxTempC ? .red : .primary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Power Adapter

    private var adapterCard: some View {
        let adapterV = Double(t.adapterVoltageMv) / 1000.0
        let adapterA = Double(t.adapterCurrentMa) / 1000.0

        return VGCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardSectionHeader(title: "Power Adapter", systemImage: "powerplug.fill", tint: .blue)
                    Spacer()
                    Text(t.externalConnected ? "Connected" : "Unplugged")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(t.externalConnected ? .green : .secondary)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 7) {
                    metricTile(label: "Adapter", value: t.adapterName.isEmpty ? "None" : t.adapterName)
                    metricTile(label: "Rated Power", value: t.adapterRatedWatts > 0 ? "\(t.adapterRatedWatts) W" : "--")
                    metricTile(label: "Live DC-In", value: VoltGuardFormatters.watts(t.adapterPowerWatts))
                    metricTile(
                        label: "Negotiated V / A",
                        value: t.externalConnected ? String(format: "%.2f V • %.2f A", adapterV, adapterA) : "--"
                    )
                }
            }
        }
    }

    // MARK: - SMC Hardware Diagnostics

    private var smcDiagnosticsCard: some View {
        let cap = viewModel.status?.ch0jCapability ?? .unknown
        let liveBclm = t.smcBclm.map { "\($0)" } ?? "N/A"
        let targetBclm = viewModel.status.map { "\($0.targetBclm)" } ?? "--"
        let ch0jVal = t.smcCh0j.map { "\($0)" } ?? "N/A"

        return VGCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    CardSectionHeader(title: "SMC Hardware Diagnostics", systemImage: "cpu", tint: .indigo)
                    Spacer()
                    Button("Re-probe Hardware") {
                        viewModel.probeHardware()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!viewModel.isConnected || viewModel.isBusy)
                }

                VStack(spacing: 6) {
                    diagRow(label: "SMC BCLM (Live / Target)", value: "\(liveBclm) / \(targetBclm)")
                    HStack {
                        Text("CH0J Capability")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(cap.displayLabel) (raw \(ch0jVal))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(cap.tintColor)
                    }
                    diagRow(
                        label: "Daemon Version & PID",
                        value: viewModel.status.map { "v\($0.daemonVersion) • PID \($0.daemonPid)" } ?? "Offline"
                    )
                    diagRow(
                        label: "Daemon Uptime",
                        value: viewModel.status.map { VoltGuardFormatters.uptime($0.uptimeSeconds) } ?? "--"
                    )
                }
            }
        }
    }

    private func metricTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func diagRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
        }
    }
}
