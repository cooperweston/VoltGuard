import SwiftUI
import VoltGuardCore

struct SettingsWindowView: View {
    let viewModel: VoltGuardViewModel
    @ObservedObject var selection: SettingsWindowSelection

    init(viewModel: VoltGuardViewModel, selection: SettingsWindowSelection) {
        self.viewModel = viewModel
        self.selection = selection
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection.selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbolName)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 190, max: 220)
        } detail: {
            VStack(spacing: 0) {
                SettingsNoticeBarView(headerModel: viewModel.headerModel, viewModel: viewModel)
                detailPane(for: selection.selectedSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(selection.selectedSection.rawValue)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func detailPane(for section: SettingsSection) -> some View {
        switch section {
        case .general:
            SettingsTabView(
                model: viewModel.configModel,
                notifications: viewModel.notificationManager,
                viewModel: viewModel
            )
        case .charging:
            ControlsTabView(model: viewModel.configModel, viewModel: viewModel)
        case .schedules:
            SchedulesTabView(model: viewModel.configModel, viewModel: viewModel)
        case .batteryDetails:
            TelemetryTabView(model: viewModel.telemetryModel, viewModel: viewModel)
        case .maintenance:
            MaintenanceSettingsView(model: viewModel.configModel, viewModel: viewModel)
        case .advanced:
            AdvancedSettingsView(
                configModel: viewModel.configModel,
                telemetryModel: viewModel.telemetryModel,
                viewModel: viewModel
            )
        }
    }
}

private struct SettingsNoticeBarView: View {
    @ObservedObject var headerModel: HeaderDisplayModel
    let viewModel: VoltGuardViewModel

    var body: some View {
        if let hwErr = headerModel.snapshot.lastHardwareError {
            noticeStrip(
                text: "Could not apply SMC change: \(hwErr)",
                tint: VoltGuardColors.red,
                icon: "exclamationmark.triangle.fill",
                dismissible: false
            )
        } else if let err = headerModel.errorMessage {
            noticeStrip(
                text: err,
                tint: VoltGuardColors.amber,
                icon: "exclamationmark.circle.fill",
                dismissible: true
            )
        } else if let banner = headerModel.statusBannerMessage {
            noticeStrip(
                text: banner,
                tint: VoltGuardColors.green,
                icon: "checkmark.circle.fill",
                dismissible: true
            )
        }
    }

    private func noticeStrip(text: String, tint: Color, icon: String, dismissible: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if dismissible {
                Button("Dismiss") {
                    viewModel.dismissNotices()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}
