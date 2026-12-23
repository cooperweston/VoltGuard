import SwiftUI
import VoltGuardCore

/// Native Schedules pane inside the Settings window supporting creation, editing,
/// locale-aware formatting, next-occurrence previews, and Undo / confirmation deletion.
struct SchedulesTabView: View {
    @ObservedObject var model: ConfigDisplayModel
    let viewModel: VoltGuardViewModel

    @State private var editorDraft: ScheduleDraft?
    @State private var schedulePendingDelete: ChargeSchedule?
    @State private var lastDeletedSchedule: ChargeSchedule?
    @State private var isSavingDraft = false
    @State private var saveErrorMessage: String?

    fileprivate struct ScheduleDraft: Identifiable {
        let id: UUID
        let isEditingExisting: Bool
        var name: String
        var time: Date
        var weekdays: Set<Int>
        var action: ScheduleAction
        var limitValue: Double
        var holdMinutes: Int
        var enabled: Bool

        static func newDefault() -> ScheduleDraft {
            let defaultTime = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
            return ScheduleDraft(
                id: UUID(),
                isEditingExisting: false,
                name: "",
                time: defaultTime,
                weekdays: [2, 3, 4, 5, 6],
                action: .setLimit,
                limitValue: 80,
                holdMinutes: 30,
                enabled: true
            )
        }

        static func from(_ schedule: ChargeSchedule) -> ScheduleDraft {
            let time = Calendar.current.date(
                bySettingHour: schedule.hour,
                minute: schedule.minute,
                second: 0,
                of: Date()
            ) ?? Date()
            return ScheduleDraft(
                id: schedule.id,
                isEditingExisting: true,
                name: schedule.name,
                time: time,
                weekdays: Set(schedule.weekdays),
                action: schedule.action,
                limitValue: Double(schedule.limitValue ?? 80),
                holdMinutes: max(15, (schedule.holdDurationSeconds ?? VoltGuardConfig.Limits.defaultCalibrationHoldSeconds) / 60),
                enabled: schedule.enabled
            )
        }

        var effectiveName: String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            switch action {
            case .setLimit: return "Limit to \(Int(limitValue.rounded()))%"
            case .topUp: return "Top Up to 100%"
            case .startCalibration: return "Calibration"
            case .enableSailing: return "Enable Charge Window"
            case .disableSailing: return "Disable Charge Window"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let deleted = lastDeletedSchedule {
                HStack(spacing: 8) {
                    Text("Deleted “\(deleted.name)”.")
                        .font(.callout)
                    Spacer()
                    Button("Undo") {
                        viewModel.upsertSchedule(deleted) { ok in
                            if ok {
                                lastDeletedSchedule = nil
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isConnected)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05))
                Divider()
            }

            Form {
                if !model.config.enabled && !model.config.schedules.isEmpty {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(VoltGuardColors.amber)
                                .accessibilityHidden(true)
                            Text("VoltGuard is currently turned off. Schedules will run again once you enable VoltGuard.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Turn On") {
                                viewModel.setEnabled(true)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Section {
                    if model.config.schedules.isEmpty {
                        ContentUnavailableView {
                            Label("No Schedules", systemImage: "calendar.badge.clock")
                        } description: {
                            Text("Automate charge limits, morning Top Ups to 100%, or Charge Window changes on a weekly schedule.")
                        } actions: {
                            Button("Add Schedule…") {
                                editorDraft = .newDefault()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.isConnected)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    } else {
                        ForEach(model.config.schedules) { schedule in
                            scheduleRow(schedule)
                        }
                    }
                } header: {
                    HStack {
                        Text("Weekly Schedules")
                        Spacer()
                        Button {
                            editorDraft = .newDefault()
                        } label: {
                            Label("Add Schedule…", systemImage: "plus")
                        }
                        .controlSize(.small)
                        .disabled(!model.isConnected)
                    }
                } footer: {
                    Text("If your Mac is asleep during a scheduled limit or Charge Window change, VoltGuard catches up automatically on wake.")
                }
            }
            .formStyle(.grouped)
        }
        .sheet(item: $editorDraft) { draft in
            ScheduleEditorSheet(
                draft: draft,
                isConnected: model.isConnected,
                isSaving: isSavingDraft,
                errorMessage: saveErrorMessage,
                onCancel: {
                    saveErrorMessage = nil
                    editorDraft = nil
                },
                onSave: { finalDraft in
                    saveDraft(finalDraft)
                }
            )
        }
        .confirmationDialog(
            "Delete Schedule?",
            isPresented: Binding(
                get: { schedulePendingDelete != nil },
                set: { if !$0 { schedulePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = schedulePendingDelete {
                Button("Delete “\(target.name)”", role: .destructive) {
                    lastDeletedSchedule = target
                    viewModel.deleteSchedule(id: target.id)
                    schedulePendingDelete = nil
                }
            }
            Button("Cancel", role: .cancel) {
                schedulePendingDelete = nil
            }
        } message: {
            Text("This schedule will stop running automatically. You can undo right after deleting.")
        }
    }

    private func scheduleRow(_ schedule: ChargeSchedule) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(VoltGuardFormatters.clockTime(hour: schedule.hour, minute: schedule.minute))
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(schedule.enabled ? .primary : .secondary)

                    Text(schedule.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(schedule.enabled ? .primary : .secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    Text(actionSummary(for: schedule))
                    Text(VoltGuardFormatters.weekdaySummary(schedule.weekdays))
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    if schedule.enabled, let next = VoltGuardFormatters.relativeScheduleSummary(for: schedule) {
                        Text("Next: \(next)")
                    }
                    if let lastRun = VoltGuardFormatters.lastRunSummary(
                        from: model.lastFiredScheduleOccurrences[schedule.id.uuidString]
                    ) {
                        Text("Last run: \(lastRun)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }

            Spacer()

            Toggle(
                "Enable \(schedule.name)",
                isOn: Binding(
                    get: { schedule.enabled },
                    set: { viewModel.toggleSchedule(id: schedule.id, enabled: $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!model.isConnected)

            Button("Edit") {
                editorDraft = .from(schedule)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!model.isConnected)
            .accessibilityLabel("Edit \(schedule.name)")

            Button(role: .destructive) {
                schedulePendingDelete = schedule
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(!model.isConnected)
            .accessibilityLabel("Delete \(schedule.name)")
            .help("Delete schedule")
        }
        .padding(.vertical, 3)
    }

    private func actionSummary(for schedule: ChargeSchedule) -> String {
        switch schedule.action {
        case .setLimit:
            return "Charge limit \(schedule.limitValue ?? 80)%"
        case .startCalibration:
            let mins = (schedule.holdDurationSeconds ?? VoltGuardConfig.Limits.defaultCalibrationHoldSeconds) / 60
            return "Calibration (\(mins)m holds)"
        default:
            return schedule.action.displayName
        }
    }

    private func saveDraft(_ draft: ScheduleDraft) {
        isSavingDraft = true
        saveErrorMessage = nil
        let comps = Calendar.current.dateComponents([.hour, .minute], from: draft.time)
        let schedule = ChargeSchedule(
            id: draft.id,
            name: draft.effectiveName,
            enabled: draft.enabled,
            weekdays: Array(draft.weekdays).sorted(),
            hour: comps.hour ?? 8,
            minute: comps.minute ?? 0,
            action: draft.action,
            limitValue: draft.action == .setLimit ? Int(draft.limitValue.rounded()) : nil,
            holdDurationSeconds: draft.action == .startCalibration ? draft.holdMinutes * 60 : nil
        )
        viewModel.upsertSchedule(schedule) { ok in
            isSavingDraft = false
            if ok {
                saveErrorMessage = nil
                editorDraft = nil
            } else {
                saveErrorMessage = viewModel.headerModel.errorMessage ?? "Could not save schedule."
            }
        }
    }
}

// MARK: - Reusable Create / Edit Schedule Sheet

private struct ScheduleEditorSheet: View {
    @State var draft: ScheduleDraftMirror
    let isConnected: Bool
    let isSaving: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onSave: (ScheduleDraftMirror) -> Void

    private let holdOptions = [15, 30, 60]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name (optional)", text: $draft.name, prompt: Text(draft.placeholderName))

                    DatePicker("Time", selection: $draft.time, displayedComponents: .hourAndMinute)

                    Picker("Action", selection: $draft.action) {
                        ForEach(ScheduleAction.allCases, id: \.self) { action in
                            Text(action.displayName).tag(action)
                        }
                    }

                    if draft.action == .setLimit {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Target charge limit")
                                Spacer()
                                Text("\(Int(draft.limitValue.rounded()))%")
                                    .font(.body.weight(.semibold))
                                    .monospacedDigit()
                            }
                            Slider(
                                value: $draft.limitValue,
                                in: Double(VoltGuardConfig.Limits.chargeLimitRange.lowerBound)...Double(VoltGuardConfig.Limits.chargeLimitRange.upperBound),
                                step: 1
                            )
                            .accessibilityLabel("Scheduled charge limit")
                            .accessibilityValue("\(Int(draft.limitValue.rounded())) percent")
                        }
                    } else if draft.action == .startCalibration {
                        Picker("Hold duration", selection: $draft.holdMinutes) {
                            ForEach(holdOptions, id: \.self) { mins in
                                Text("\(mins) min").tag(mins)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text(draft.isEditingExisting ? "Edit Schedule" : "New Schedule")
                }

                Section {
                    let weekdays = VoltGuardFormatters.orderedWeekdays()
                    HStack(spacing: 6) {
                        ForEach(weekdays) { day in
                            let selected = draft.weekdays.contains(day.weekday)
                            Button(day.short) {
                                if selected {
                                    if draft.weekdays.count > 1 {
                                        draft.weekdays.remove(day.weekday)
                                    }
                                } else {
                                    draft.weekdays.insert(day.weekday)
                                }
                            }
                            .buttonStyle(ApplePresetChipButtonStyle(isSelected: selected))
                            .help(day.full)
                            .accessibilityLabel(day.full)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Repeat Days")
                } footer: {
                    Text("Select at least one day of the week.")
                }
            }
            .formStyle(.grouped)

            if let errorMessage, !errorMessage.isEmpty {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(VoltGuardColors.red)
                        .accessibilityHidden(true)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(VoltGuardColors.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            Divider()

            HStack {
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Spacer()
                Button(draft.isEditingExisting ? "Save Changes" : "Add Schedule") {
                    onSave(draft)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isConnected || isSaving || draft.weekdays.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 420, height: 400)
    }
}

private typealias ScheduleDraftMirror = SchedulesTabView.ScheduleDraft

private extension SchedulesTabView.ScheduleDraft {
    var placeholderName: String {
        switch action {
        case .setLimit: return "Limit to \(Int(limitValue.rounded()))%"
        case .topUp: return "Top Up to 100%"
        case .startCalibration: return "Calibration"
        case .enableSailing: return "Enable Charge Window"
        case .disableSailing: return "Disable Charge Window"
        }
    }
}
