import AppKit
import ServiceManagement
import SwiftUI
import VoltGuardCore

@main
enum VoltGuardAppMain {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--unregister-login-item") {
            let service = SMAppService.mainApp
            if service.status == .enabled || service.status == .requiresApproval {
                try? service.unregister()
            }
            return
        }

        let openNotificationName = Notification.Name("com.voltguard.app.openPopover")

        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !running.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    openNotificationName,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                return
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let openPopoverNotification = Notification.Name("com.voltguard.app.openPopover")

    private var viewModel: VoltGuardViewModel!
    private var statusItem: NSStatusItem!
    private var panelController: PopoverPanelController!
    private var settingsWindowController: SettingsWindowController!
    private nonisolated(unsafe) var reopenObserver: NSObjectProtocol?

    private struct StatusIconState: Equatable {
        let soc: Int
        let mode: OperatingMode
        let connectionState: ConnectionState
        let limitUI: Int
        let limitEnabled: Bool
        let accessibilityText: String
    }
    private var lastStatusIconState: StatusIconState?
    private var lastStatusTitleText: String?
    private var lastStatusTooltip: String?

    private static let menuBarFont: NSFont = {
        let base = NSFont.menuBarFont(ofSize: 0)
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [
                [
                    NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                    NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
                ]
            ]
        ])
        return NSFont(descriptor: descriptor, size: base.pointSize) ?? NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        installMainMenu()

        viewModel = VoltGuardViewModel()
        settingsWindowController = SettingsWindowController(viewModel: viewModel)
        panelController = PopoverPanelController(viewModel: viewModel)

        viewModel.onOpenSettings = { [weak self] section in
            self?.panelController.close()
            self?.settingsWindowController.show(section: section)
        }
        viewModel.notificationManager.onNotificationClicked = { [weak self] in
            self?.openPopover(showDiagnostics: false)
        }

        panelController.onDidOpen = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panelController.isOpen else { return }
                self.statusItem.button?.highlight(true)
            }
        }
        panelController.onDidClose = { [weak self] in
            self?.statusItem.button?.highlight(false)
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "com.voltguard.statusItem"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageLeading
        }
        panelController.statusButton = statusItem.button

        viewModel.menuBarModel.onChange = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        updateStatusItemAppearance()

        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.openPopoverNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.openPopover(showDiagnostics: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openPopover(showDiagnostics: false)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = reopenObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            reopenObserver = nil
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "VoltGuard")
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Refresh Status", action: #selector(refreshStatusMenuAction), keyEquivalent: "r")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit VoltGuard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }

    @objc private func openSettingsMenuAction() {
        panelController.close()
        settingsWindowController.show(section: .general)
    }

    @objc private func refreshStatusMenuAction() {
        viewModel.refreshNow()
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseDown
            || (event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            panelController.close()
            showContextMenu()
            return
        }

        if panelController.isOpen {
            panelController.close()
            return
        }

        if panelController.recentlyClosedByStatusButtonResign() {
            return
        }

        let optionHeld = event?.modifierFlags.contains(.option) == true
        openPopover(showDiagnostics: optionHeld)
    }

    private func openPopover(showDiagnostics: Bool) {
        guard let button = statusItem.button else { return }
        panelController.open(relativeTo: button, showDiagnostics: showDiagnostics)
    }

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let mb = viewModel.menuBarModel
        let cfg = viewModel.config
        let isConnected = viewModel.isDaemonConnected
        let isCalibrating = cfg.calibration.isActive

        let statusSummary: String
        switch mb.connectionState {
        case .connecting:
            statusSummary = "Connecting…"
        case .unavailable:
            statusSummary = "Helper unavailable"
        case .connected, .reconnecting:
            statusSummary = mb.mode.shortStatusTitle
        }
        let statusHeader = NSMenuItem(title: "\(mb.percentageText) — \(statusSummary)", action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        if isCalibrating {
            let calItem = NSMenuItem(title: "Calibration in progress", action: nil, keyEquivalent: "")
            calItem.isEnabled = false
            menu.addItem(calItem)
        }
        menu.addItem(NSMenuItem.separator())

        let limitItem = NSMenuItem(title: "Charge Limit (\(VoltGuardFormatters.percent(cfg.chargeLimitUI)))", action: nil, keyEquivalent: "")
        limitItem.isEnabled = isConnected && cfg.enabled && !isCalibrating
        let limitSubmenu = NSMenu()
        limitSubmenu.autoenablesItems = false
        for preset in [60, 75, 80, 90, 100] {
            let item = NSMenuItem(title: VoltGuardFormatters.percent(preset), action: #selector(contextSetLimit(_:)), keyEquivalent: "")
            item.target = self
            item.tag = preset
            item.state = (cfg.enabled && cfg.chargeLimitUI == preset) ? .on : .off
            item.isEnabled = isConnected && cfg.enabled && !isCalibrating
            limitSubmenu.addItem(item)
        }
        limitItem.submenu = limitSubmenu
        menu.addItem(limitItem)

        let pauseItem = NSMenuItem(
            title: cfg.pauseChargingActive ? "Resume Charging" : "Pause Charging",
            action: #selector(contextTogglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        pauseItem.state = cfg.pauseChargingActive ? .on : .off
        pauseItem.isEnabled = isConnected && cfg.enabled && !isCalibrating
        menu.addItem(pauseItem)

        let topUpItem = NSMenuItem(
            title: cfg.topUpActive ? "Cancel Top Up" : "Top Up to 100%",
            action: #selector(contextToggleTopUp),
            keyEquivalent: ""
        )
        topUpItem.target = self
        topUpItem.state = cfg.topUpActive ? .on : .off
        topUpItem.isEnabled = isConnected && cfg.enabled && !isCalibrating
        menu.addItem(topUpItem)

        menu.addItem(NSMenuItem.separator())

        let detailsItem = NSMenuItem(title: "Battery Details…", action: #selector(contextOpenBatteryDetails), keyEquivalent: "")
        detailsItem.target = self
        menu.addItem(detailsItem)

        let schedulesItem = NSMenuItem(title: "Schedules…", action: #selector(contextOpenSchedules), keyEquivalent: "")
        schedulesItem.target = self
        menu.addItem(schedulesItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit VoltGuard", action: #selector(contextQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func contextSetLimit(_ sender: NSMenuItem) {
        viewModel.setChargeLimit(sender.tag)
    }

    @objc private func contextTogglePause() {
        viewModel.togglePauseCharging()
    }

    @objc private func contextToggleTopUp() {
        viewModel.toggleTopUp()
    }

    @objc private func contextOpenBatteryDetails() {
        settingsWindowController.show(section: .batteryDetails)
    }

    @objc private func contextOpenSchedules() {
        settingsWindowController.show(section: .schedules)
    }

    @objc private func contextQuit() {
        viewModel.quitApp()
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let mb = viewModel.menuBarModel

        let nextIconState = StatusIconState(
            soc: mb.uiSoc,
            mode: mb.mode,
            connectionState: mb.connectionState,
            limitUI: mb.limitUI,
            limitEnabled: mb.limitEnabled,
            accessibilityText: mb.accessibilityText
        )
        if lastStatusIconState != nextIconState {
            lastStatusIconState = nextIconState
            let img = MenuBarBatteryIconRenderer.makeTemplateImage(
                soc: mb.uiSoc,
                mode: mb.mode,
                connectionState: mb.connectionState,
                limitUI: mb.limitUI,
                isLimitEnabled: mb.limitEnabled
            )
            img.accessibilityDescription = mb.accessibilityText
            button.image = img
        }

        if lastStatusTooltip != mb.tooltipText {
            lastStatusTooltip = mb.tooltipText
            button.toolTip = mb.tooltipText
        }

        var parts: [String] = []
        if viewModel.showPercentageInMenuBar {
            parts.append(mb.percentageText)
        }
        if viewModel.showWattsInMenuBar, let watts = mb.wattsText {
            parts.append(watts)
        }
        let nextTitleText = parts.joined(separator: " ")
        guard lastStatusTitleText != nextTitleText else { return }
        let wasEmpty = lastStatusTitleText?.isEmpty ?? true
        lastStatusTitleText = nextTitleText

        if nextTitleText.isEmpty {
            button.imagePosition = .imageOnly
            button.title = ""
            button.attributedTitle = NSAttributedString()
            if !wasEmpty {
                statusItem.length = NSStatusItem.variableLength
            }
        } else {
            if wasEmpty {
                button.imagePosition = .imageLeading
            }
            let attr = NSAttributedString(
                string: nextTitleText,
                attributes: [
                    .font: Self.menuBarFont,
                    .baselineOffset: -1.0,
                ]
            )
            button.attributedTitle = attr
        }
    }
}
