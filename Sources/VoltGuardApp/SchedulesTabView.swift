import SwiftUI
import VoltGuardCore

struct SchedulesTabView: View {
    @ObservedObject var viewModel: VoltGuardViewModel

    @State private var isAddingSchedule = false
    @State private var draftName: String = "Workday Limit"
    @State private var draftTime: Date = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var draftWeekdays: Set<Int> = [2, 3, 4, 5, 6]
    @State private var draftAction: ScheduleAction = .setLimit
    @State private var draftLimit: Double = 80

    var body: some View {
        VStack(spacing: 11) {
            // Header Bar
            HStack {
                CardSectionHeader(
                    title: "Charge Schedules (\(viewModel.config.schedules.count))",
                    systemImage: "calendar.badge.clock",
                    tint: .blue
                )
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isAddingSchedule.toggle()
                    }
                } label: {
                    Label(isAddingSchedule ? "Cancel" : "Add Schedule", systemImage: isAddingSchedule ? "xmark" : "plus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!viewModel.isConnected)
            }

            if isAddingSchedule {
                addScheduleForm
            }

            if viewModel.config.schedules.isEmpty {
                emptyStateCard
            } else {
                ForEach(viewModel.config.schedules) { schedule in
                    scheduleCard(schedule)
                }
            }
        }
    }

    // MARK: - Inline Add Schedule Form

    private var addScheduleForm: some View {
        VGCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("New Schedule")
                    .font(.system(size: 12, weight: .semibold))

                TextField("Schedule Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))

                HStack {
                    Text("Time")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    DatePicker("Time", selection: $draftTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Repeat Days")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        ForEach(VoltGuardFormatters.orderedWeekdays, id: \.weekday) { day in
                            let selected = draftWeekdays.contains(day.weekday)
                            Button {
                                if selected {
                                    if draftWeekdays.count > 1 {
                                        draftWeekdays.remove(day.weekday)
                                    }
                                } else {
                                    draftWeekdays.insert(day.weekday)
                                }
                            } label: {
                                Text(day.short)
                                    .font(.system(size: 11, weight: selected ? .bold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .foregroundStyle(selected ? Color.white : Color.secondary)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(day.full)
                        }
                    }
                }

                HStack {
                    Text("Action")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Action", selection: $draftAction) {
                        ForEach(ScheduleAction.allCases, id: \.self) { action in
                            Text(action.displayName).tag(action)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                if draftAction == .setLimit {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Target Limit")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(draftLimit.rounded()))%")
                                .font(.system(size: 11.5, weight: .bold))
                                .monospacedDigit()
                        }
                        Slider(value: $draftLimit, in: 20...100, step: 5)
                    }
                }

                HStack {
                    Spacer()
                    Button("Cancel") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isAddingSchedule = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Save Schedule") {
                        saveDraftSchedule()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draftWeekdays.isEmpty)
                }
            }
        }
    }

    // MARK: - Schedule Item Card

    private func scheduleCard(_ schedule: ChargeSchedule) -> some View {
        VGCard(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(VoltGuardFormatters.clockTime(hour: schedule.hour, minute: schedule.minute))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(schedule.enabled ? .primary : .secondary)
                            Text(schedule.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(schedule.enabled ? .primary : .secondary)
                                .lineLimit(1)
                        }

                        Text(actionSummary(for: schedule))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle(
                        "Enable \(schedule.name)",
                        isOn: Binding(
                            get: { schedule.enabled },
                            set: { _ in viewModel.toggleSchedule(id: schedule.id) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected)

                    Button {
                        viewModel.deleteSchedule(id: schedule.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Delete schedule")
                    .disabled(!viewModel.isConnected)
                }

                // Weekday badges: M T W T F S S
                HStack(spacing: 4) {
                    ForEach(VoltGuardFormatters.orderedWeekdays, id: \.weekday) { day in
                        let active = schedule.weekdays.contains(day.weekday)
                        Text(day.short)
                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                            .frame(width: 20, height: 18)
                            .foregroundStyle(
                                active
                                    ? (schedule.enabled ? Color.accentColor : Color.secondary)
                                    : Color.secondary.opacity(0.45)
                            )
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(active ? Color.accentColor.opacity(schedule.enabled ? 0.16 : 0.06) : Color.clear)
                            )
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        VGCard {
            VStack(spacing: 8) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary.opacity(0.6))
                Text("No Schedules Configured")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Automate charge limits, morning Top Ups to 100%, or monthly calibrations on a weekly schedule.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if !isAddingSchedule {
                    Button("Create First Schedule") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isAddingSchedule = true
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!viewModel.isConnected)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    private func actionSummary(for schedule: ChargeSchedule) -> String {
        switch schedule.action {
        case .setLimit:
            let limit = schedule.limitValue ?? 80
            return "Set Charge Limit → \(limit)%"
        default:
            return schedule.action.displayName
        }
    }

    private func saveDraftSchedule() {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: draftTime)
        let schedule = ChargeSchedule(
            name: draftName.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true,
            weekdays: Array(draftWeekdays).sorted(),
            hour: comps.hour ?? 8,
            minute: comps.minute ?? 0,
            action: draftAction,
            limitValue: draftAction == .setLimit ? Int(draftLimit.rounded()) : nil
        )
        viewModel.addSchedule(schedule)
        withAnimation(.easeInOut(duration: 0.18)) {
            isAddingSchedule = false
        }
    }
}
