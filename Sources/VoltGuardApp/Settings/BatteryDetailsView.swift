import SwiftUI
import VoltGuardCore

/// Native Battery Details pane inside the Settings window (`Form(.grouped)`).
/// Displays accurate, source-honest telemetry with Apple Battery Health conventions.
struct TelemetryTabView: View {
    @ObservedObject var model: TelemetryDisplayModel
    let viewModel: VoltGuardViewModel

    private var s: TelemetryDisplayModel.Snapshot { model.snapshot }
    private var t: BatteryTelemetry { s.telemetry }

    private var displayedHealthPercent: Double {
        min(100.0, max(0.0, t.healthPercent))
    }

    private var batteryCondition: (label: String, tint: Color) {
        if !t.isSampleValid || t.designCapacityMah <= 0 {
            return ("Unavailable", .secondary)
        }
        if t.healthPercent >= 80 {
            return ("Normal", VoltGuardColors.green)
        }
        return ("Service Recommended", VoltGuardColors.amber)
    }

    var body: some View {
        let voltageV = Double(t.voltageMv) / 1000.0
        let currentA = Double(t.amperageMa) / 1000.0
        let adapterV = Double(t.adapterVoltageMv) / 1000.0
        let adapterA = Double(t.adapterCurrentMa) / 1000.0

        Form {
            if s.isReadOnlyFallback {
                Section {
                    Label(
                        "Showing local read-only battery metrics while the VoltGuard helper is unavailable.",
                        systemImage: "info.circle.fill"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }

            // MARK: - Battery Health & Capacity
            Section {
                LabeledContent("Condition") {
                    Text(batteryCondition.label)
                        .foregroundStyle(batteryCondition.tint)
                        .fontWeight(.medium)
                }

                LabeledContent("Maximum capacity") {
                    if t.designCapacityMah > 0 {
                        Text(VoltGuardFormatters.percentOneDecimal(displayedHealthPercent))
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    } else {
                        Text("Unavailable")
                            .foregroundStyle(.secondary)
                    }
                }

                if t.designCapacityMah > 0 {
                    AppleBatteryBar(
                        fraction: displayedHealthPercent / 100.0,
                        tint: batteryCondition.tint,
                        height: 6,
                        accessibilityTitle: "Maximum battery capacity",
                        accessibilityText: "\(VoltGuardFormatters.percentOneDecimal(displayedHealthPercent)), \(batteryCondition.label)"
                    )
                    .padding(.vertical, 2)
                }

                LabeledContent("Current charge") {
                    Text(t.hasSocReading ? "\(t.uiSoc)% (\(t.currentCapacityMah) mAh)" : "Unavailable")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Full charge / design capacity") {
                    if t.designCapacityMah > 0 {
                        Text("\(t.maxCapacityMah) / \(t.designCapacityMah) mAh")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Unavailable")
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Cycle count") {
                    let suffix = t.designCycleCountReported ? " / \(t.designCycleCount)" : " (typical max \(t.designCycleCount))"
                    Text("\(t.cycleCount)\(suffix)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Voltage") {
                    Text("\(VoltGuardFormatters.twoDecimal(voltageV)) V")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Current") {
                    Text("\(VoltGuardFormatters.twoDecimal(currentA, signed: true)) A")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                timeEstimateRow
            } header: {
                Text("Battery Health & Capacity")
            }

            // MARK: - Live Power Flow
            Section {
                LabeledContent("Power adapter") {
                    if t.externalConnected {
                        let name = t.adapterName.isEmpty || t.adapterName == "None" ? "Connected" : t.adapterName
                        Text(t.adapterRatedWatts > 0 ? "\(name) (\(t.adapterRatedWatts) W)" : name)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Unplugged")
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Adapter input") {
                    Text(t.externalConnected ? VoltGuardFormatters.watts(t.adapterPowerWatts) : VoltGuardFormatters.watts(0))
                        .monospacedDigit()
                }

                if t.externalConnected && t.adapterVoltageMv > 0 {
                    LabeledContent("Adapter voltage / current") {
                        Text("\(VoltGuardFormatters.twoDecimal(adapterV)) V, \(VoltGuardFormatters.twoDecimal(adapterA)) A")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("System load") {
                    Text(VoltGuardFormatters.watts(t.systemPowerWatts))
                        .monospacedDigit()
                }

                LabeledContent("Battery power") {
                    HStack(spacing: 6) {
                        Text(VoltGuardFormatters.watts(t.batteryPowerWatts, signed: true))
                            .monospacedDigit()
                        Text("(\(batteryFlowStateLabel))")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Power Flow")
            }

            // MARK: - Cell Voltage Balance
            Section {
                if t.cellVoltagesMv.isEmpty {
                    Text("Cell voltage sensors unavailable.")
                        .foregroundStyle(.secondary)
                } else {
                    let meanMv: Double = Double(t.cellVoltagesMv.reduce(0, +)) / Double(t.cellVoltagesMv.count)

                    if t.cellVoltagesMv.count >= 2 {
                        let spreadColor: Color = t.cellDeltaMv < 50 ? VoltGuardColors.green : (t.cellDeltaMv <= 100 ? VoltGuardColors.amber : VoltGuardColors.red)
                        let spreadText = t.cellDeltaMv < 50 ? "Balanced" : (t.cellDeltaMv <= 100 ? "Moderate spread" : "High spread")
                        LabeledContent("Cell voltage spread") {
                            Text("\(t.cellDeltaMv) mV (\(spreadText))")
                                .monospacedDigit()
                                .foregroundStyle(spreadColor)
                        }
                    }

                    ForEach(Array(t.cellVoltagesMv.enumerated()), id: \.offset) { idx, mv in
                        let devMv = Double(mv) - meanMv
                        // Visualize deviation from mean across a ±50 mV centered scale so real imbalance is readable
                        let normalized = max(0.05, min(1.0, 0.5 + (devMv / 100.0)))
                        let label = t.cellSourceIsSMC ? "Cell \(idx + 1) (BC\(idx + 1)V)" : "Cell \(idx + 1)"

                        LabeledContent(label) {
                            HStack(spacing: 10) {
                                AppleBatteryBar(
                                    fraction: normalized,
                                    tint: abs(devMv) < 25 ? VoltGuardColors.green : (abs(devMv) <= 50 ? VoltGuardColors.amber : VoltGuardColors.red),
                                    height: 6,
                                    limitFraction: 0.5,
                                    accessibilityTitle: label,
                                    accessibilityText: "\(mv) millivolts, \(Int(devMv.rounded())) millivolts from mean"
                                )
                                .frame(minWidth: 90, maxWidth: 150)

                                Text("\(mv) mV")
                                    .font(.callout.monospaced())
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            } header: {
                Text("Cell Voltage Balance")
            } footer: {
                if t.cellVoltagesMv.count >= 2 {
                    Text("Bars show each cell’s deviation relative to the pack average (center marker).")
                }
            }

            // MARK: - Battery Thermistors
            Section {
                let sortedKeys = t.thermistorTempsC.keys.sorted()

                LabeledContent("Peak temperature") {
                    if t.hasTemperatureReading {
                        let isWarm = s.heatProtectionEnabled && t.temperatureC >= s.heatMaxTempC
                        Text(VoltGuardFormatters.temperature(t.temperatureC))
                            .monospacedDigit()
                            .foregroundStyle(isWarm ? VoltGuardColors.amber : .primary)
                            .fontWeight(isWarm ? .semibold : .regular)
                    } else {
                        Text("Unavailable")
                            .foregroundStyle(.secondary)
                    }
                }

                if !sortedKeys.isEmpty {
                    let values = sortedKeys.compactMap { t.thermistorTempsC[$0] }
                    let avgTemp = values.isEmpty ? t.temperatureC : values.reduce(0, +) / Double(values.count)

                    LabeledContent("Average across sensors") {
                        Text(VoltGuardFormatters.temperature(avgTemp))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    ForEach(sortedKeys, id: \.self) { key in
                        let val = t.thermistorTempsC[key] ?? 0
                        LabeledContent(key) {
                            Text(VoltGuardFormatters.temperature(val))
                                .monospacedDigit()
                                .foregroundStyle(s.heatProtectionEnabled && val >= s.heatMaxTempC ? VoltGuardColors.amber : .secondary)
                        }
                    }
                }
            } header: {
                Text("Battery Thermistors")
            } footer: {
                if let updated = model.lastUpdatedAt {
                    Text("Last updated \(updated.formatted(date: .omitted, time: .standard)).")
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var timeEstimateRow: some View {
        let effectiveLimit = s.effectiveChargeLimitUI
        if t.isCharging && s.limitEnabled && !s.topUpActive && effectiveLimit < 100 {
            if let mins = VoltGuardFormatters.estimatedMinutesToLimit(telemetry: t, limitUI: effectiveLimit),
               let formatted = VoltGuardFormatters.timeRemaining(mins) {
                LabeledContent("Estimated time to \(effectiveLimit)%") {
                    Text(formatted)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else if let sysFmt = VoltGuardFormatters.timeRemaining(t.timeRemainingMin) {
                LabeledContent("System estimate to 100%") {
                    Text(sysFmt)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } else if let sysFmt = VoltGuardFormatters.timeRemaining(t.timeRemainingMin) {
            LabeledContent(t.isCharging ? "System estimate to 100%" : "Estimated time remaining") {
                Text(sysFmt)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var batteryFlowStateLabel: String {
        if t.externalConnected && !t.isCharging && abs(t.batteryPowerWatts) < 1.0 {
            return "Not charging"
        }
        if t.batteryPowerWatts > 0.3 { return "Charging" }
        if t.batteryPowerWatts < -0.3 { return "Discharging" }
        return "Idle"
    }
}
