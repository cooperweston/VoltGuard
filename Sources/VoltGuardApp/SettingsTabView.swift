import ServiceManagement
import SwiftUI
import UserNotifications
import VoltGuardCore

/// General Settings pane inside the native macOS Settings window (`Form(.grouped)`).
struct SettingsTabView: View {
    @ObservedObject var model: ConfigDisplayModel
    @ObservedObject var notifications: NotificationManager
    let viewModel: VoltGuardViewModel

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Enable VoltGuard charge limiter",
                    isOn: Binding(
                        get: { model.config.enabled },
                        set: { viewModel.setEnabled($0) }
                    )
                )
                .disabled(!model.isConnected)

                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { viewModel.setLaunchAtLogin($0) }
                    )
                )

                if model.launchAtLoginStatus == .requiresApproval {
                    LabeledContent("Login item approval") {
                        Button("Open Login Items…") {
                            viewModel.openLoginItemsSettings()
                        }
                    }
                }
            } header: {
                Text("General")
            } footer: {
                Text("Quitting the menu bar app leaves the background helper active so your hardware charge limit continues to be enforced.")
            }

            Section {
                Toggle(
                    "Show battery percentage",
                    isOn: Binding(
                        get: { model.showPercentageInMenuBar },
                        set: { viewModel.setShowPercentageInMenuBar($0) }
                    )
                )

                Toggle(
                    "Show live power (watts)",
                    isOn: Binding(
                        get: { model.showWattsInMenuBar },
                        set: { viewModel.setShowWattsInMenuBar($0) }
                    )
                )

                if model.showWattsInMenuBar {
                    Picker(
                        "Power metric",
                        selection: Binding(
                            get: { model.menuBarPowerMetric },
                            set: { viewModel.setMenuBarPowerMetric($0) }
                        )
                    ) {
                        ForEach(MenuBarPowerMetric.allCases) { metric in
                            Text(metric.displayName).tag(metric)
                        }
                    }
                }
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("Hold Option while clicking the menu bar icon to inspect live SMC diagnostics directly in the popover.")
            }

            Section {
                LabeledContent("Status") {
                    Text(notificationStatusLabel)
                        .foregroundStyle(notifications.authorizationStatus == .denied ? VoltGuardColors.amber : .secondary)
                }

                if notifications.isAvailable {
                    if notifications.authorizationStatus == .notDetermined {
                        LabeledContent("Alerts") {
                            Button("Enable Notifications…") {
                                notifications.requestAuthorizationIfNeeded()
                            }
                        }
                    } else if notifications.authorizationStatus == .denied {
                        LabeledContent("Permissions") {
                            Button("Open Notification Settings…") {
                                viewModel.openNotificationSettings()
                            }
                        }
                    }
                    if let err = notifications.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(VoltGuardColors.amber)
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("VoltGuard sends macOS notifications when you need to unplug or reconnect power during Discharge or Calibration, when Heat Protection pauses charging, or when Top Up finishes.")
            }

            Section {
                LabeledContent("Installed Version") {
                    Text("v\(VoltGuardPaths.version)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Toggle(
                    "Automatically check for updates",
                    isOn: Binding(
                        get: { model.automaticallyCheckForUpdates },
                        set: { viewModel.setAutomaticallyCheckForUpdates($0) }
                    )
                )

                if let update = model.availableUpdate, update.isUpdateAvailable {
                    LabeledContent("Available Update") {
                        HStack(spacing: 8) {
                            Text("v\(update.latestVersion)")
                                .monospacedDigit()
                                .foregroundStyle(Color.accentColor)
                            Button(model.installingUpdate ? "Updating…" : "Update Now") {
                                viewModel.installUpdate()
                            }
                            .disabled(model.installingUpdate)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                } else {
                    LabeledContent("Status") {
                        HStack(spacing: 8) {
                            if model.isCheckingForUpdates {
                                ProgressView()
                                    .controlSize(.small)
                            } else if let msg = model.lastUpdateCheckMessage {
                                Text(msg)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Check Now") {
                                viewModel.checkForUpdates(manual: true)
                            }
                            .disabled(model.isCheckingForUpdates)
                        }
                    }
                }
            } header: {
                Text("Software Updates")
            } footer: {
                Text("When enabled, VoltGuard checks GitHub Releases every 6 hours for new versions. No telemetry or device identifiers are sent.")
            }

            Section {
                LabeledContent("Optimized Battery Charging") {
                    Button("Open Battery Settings…") {
                        viewModel.openMacOSBatterySettings()
                    }
                }
            } header: {
                Text("macOS Battery Integration")
            } footer: {
                Text("Turn off macOS \"Optimized Battery Charging\" in System Settings → Battery → Battery Health so macOS does not conflict with VoltGuard’s hardware SMC limit.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.refreshLaunchAtLoginStatus()
            notifications.refreshAuthorizationStatus()
        }
    }

    private var notificationStatusLabel: String {
        guard notifications.isAvailable else {
            return "Available in installed app bundle"
        }
        switch notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return "Allowed"
        case .denied:
            return "Off in System Settings"
        case .notDetermined:
            return "Not requested yet"
        @unknown default:
            return "Unknown"
        }
    }
}
