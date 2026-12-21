import AppKit
import SwiftUI
import VoltGuardCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}

@main
struct VoltGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = VoltGuardViewModel()

    @AppStorage("showPercentageInMenuBar") private var showPercentageInMenuBar = true
    @AppStorage("showWattsInMenuBar") private var showWattsInMenuBar = false

    var body: some Scene {
        MenuBarExtra {
            MainPopoverView(viewModel: viewModel)
        } label: {
            MenuBarLabelView(
                viewModel: viewModel,
                showPercentage: showPercentageInMenuBar,
                showWatts: showWattsInMenuBar
            )
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabelView: View {
    @ObservedObject var viewModel: VoltGuardViewModel
    let showPercentage: Bool
    let showWatts: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: viewModel.menuBarSymbol)
                .symbolRenderingMode(.hierarchical)
            if showPercentage {
                Text(viewModel.menuBarPercentageText)
                    .monospacedDigit()
            }
            if showWatts, let watts = viewModel.menuBarWattsText {
                Text("· \(watts)")
                    .monospacedDigit()
            }
        }
    }
}

struct MainPopoverView: View {
    @ObservedObject var viewModel: VoltGuardViewModel
    @State private var selectedTab: AppTab = .controls

    var body: some View {
        VStack(spacing: 0) {
            PowerFlowHeaderView(viewModel: viewModel)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Picker("Section", selection: $selectedTab) {
                ForEach(AppTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                Group {
                    switch selectedTab {
                    case .controls:
                        ControlsTabView(viewModel: viewModel)
                    case .telemetry:
                        TelemetryTabView(viewModel: viewModel)
                    case .schedules:
                        SchedulesTabView(viewModel: viewModel)
                    case .settings:
                        SettingsTabView(viewModel: viewModel)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 386, height: 575)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
