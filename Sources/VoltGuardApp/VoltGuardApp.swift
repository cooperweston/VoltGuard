import AppKit
import ServiceManagement
import SwiftUI
import VoltGuardCore

// MARK: - Pure Native AppKit Entry Point
//
// Option A Apple-Native Architecture:
//   - Crisp template vector battery icon in NSStatusItem (exact SoC fill + status overlays, no middot)
//   - Left-click: compact vibrancy/Liquid Glass floating NSPanel sized dynamically to content
//   - Option + Left-click: reveals inline SMC engineering diagnostics (like Apple's Battery/Wi-Fi extras)
//   - Right-click: native NSMenu for instant limit presets, Pause, Top Up, Settings, and Quit
//   - Dedicated macOS Settings & Battery Details NSWindow (`⌘,`) using Form(.grouped) + LabeledContent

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

        // Single-instance guard: if VoltGuard is already running, ask it to open its popover and exit.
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

// MARK: - AppDelegate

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
            // Defer highlight past the mouse-up event so AppKit keeps the native pressed look while open.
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

    /// Installs a minimal hidden main menu so standard Edit shortcuts (`⌘A/C/V/X/Z`) work inside
    /// `TextField`s in `.accessory` mode and `⌘,` / `⌘Q` behave natively.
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

        // Prevent immediate reopen if windowDidResignKey just closed the panel from this exact status-item click.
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

        // Quick Charge Limit submenu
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

        // Render icon, optional percentage, and optional watts cleanly with NO middot (·) separator.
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
            // NSStatusBarButtonCell already inserts standard spacing between image and title,
            // and Self.menuBarFont uses monospaced digits so NSStatusItem.variableLength stays
            // tight, stable, and aligned with neighboring macOS menu bar items.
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

// MARK: - Vibrancy / Liquid Glass Popover Panel

private final class VoltGuardPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Appearance-aware popover backdrop using native macOS 26 Liquid Glass (`NSGlassEffectView`)
/// when available, falling back to `NSVisualEffectView(.popover)` on macOS 14–15, with a
/// dedicated opaque backing view when Reduce Transparency is enabled.
private final class AppearanceAwarePopoverContainer: NSView {
    private static var popoverCornerRadius: CGFloat {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return 22 }
        #endif
        return 14
    }

    #if compiler(>=6.2)
    private var glassEffectViewStorage: AnyObject?
    #endif
    private var legacyEffectView: NSVisualEffectView?
    private let opaqueBackdropView: NSView
    private weak var embeddedContentView: NSView?

    override init(frame frameRect: NSRect) {
        self.opaqueBackdropView = NSView(frame: frameRect)
        super.init(frame: frameRect)
        wantsLayer = true

        let radius = Self.popoverCornerRadius

        opaqueBackdropView.wantsLayer = true
        opaqueBackdropView.layer?.cornerRadius = radius
        opaqueBackdropView.layer?.cornerCurve = .continuous
        opaqueBackdropView.layer?.masksToBounds = true
        opaqueBackdropView.autoresizingMask = [.width, .height]
        opaqueBackdropView.isHidden = true
        addSubview(opaqueBackdropView)

        var configuredGlass = false
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // Native macOS 26 Tahoe Liquid Glass (same frosted refractive surface & specular rim as Sound / OneDrive)
            layer?.masksToBounds = false
            let glass = NSGlassEffectView(frame: frameRect)
            glass.style = .regular
            glass.cornerRadius = radius
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
            self.glassEffectViewStorage = glass
            configuredGlass = true
        }
        #endif
        if !configuredGlass {
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true

            let effect = NSVisualEffectView(frame: frameRect)
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.autoresizingMask = [.width, .height]
            addSubview(effect)
            self.legacyEffectView = effect
        }

        updateAppearanceColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setPopoverContentView(_ view: NSView) {
        self.embeddedContentView = view
        let radius = Self.popoverCornerRadius
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.autoresizingMask = [.width, .height]
        attachEmbeddedContent(reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    private func attachEmbeddedContent(reduceTransparency: Bool) {
        guard let content = embeddedContentView else { return }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassEffectViewStorage as? NSGlassEffectView {
            if reduceTransparency {
                if glass.contentView === content {
                    glass.contentView = nil
                }
                if content.superview !== opaqueBackdropView {
                    content.removeFromSuperview()
                    content.frame = opaqueBackdropView.bounds
                    opaqueBackdropView.addSubview(content)
                }
            } else {
                if glass.contentView !== content {
                    content.removeFromSuperview()
                    content.frame = glass.bounds
                    glass.contentView = content
                }
            }
            return
        }
        #endif
        if content.superview !== self {
            content.frame = bounds
            addSubview(content)
        }
    }

    override func layout() {
        super.layout()
        opaqueBackdropView.frame = bounds
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassEffectViewStorage as? NSGlassEffectView {
            glass.frame = bounds
        }
        #endif
        legacyEffectView?.frame = bounds
        embeddedContentView?.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    func updateAppearanceColors() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        effectiveAppearance.performAsCurrentDrawingAppearance {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *), let glass = self.glassEffectViewStorage as? NSGlassEffectView {
                glass.isHidden = reduceTransparency
                self.opaqueBackdropView.isHidden = !reduceTransparency
                if reduceTransparency {
                    self.opaqueBackdropView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                    self.opaqueBackdropView.layer?.borderWidth = highContrast ? 1.0 : 0.5
                    self.opaqueBackdropView.layer?.borderColor = NSColor.separatorColor
                        .withAlphaComponent(highContrast ? 0.85 : 0.45)
                        .cgColor
                } else {
                    self.opaqueBackdropView.layer?.borderWidth = 0
                }
                self.attachEmbeddedContent(reduceTransparency: reduceTransparency)
                return
            }
            #endif
            self.legacyEffectView?.isHidden = reduceTransparency
            self.opaqueBackdropView.isHidden = !reduceTransparency
            if reduceTransparency {
                self.opaqueBackdropView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            self.layer?.borderWidth = highContrast ? 1.0 : 0.5
            self.layer?.borderColor = NSColor.separatorColor
                .withAlphaComponent(highContrast ? 0.85 : 0.45)
                .cgColor
        }
    }
}

private final class SizingHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeInvalidated: (() -> Void)?
    private var lastObservedFittingHeight: CGFloat = 0

    override func layout() {
        super.layout()
        let nextHeight = ceil(fittingSize.height)
        if abs(nextHeight - lastObservedFittingHeight) > 0.5 {
            lastObservedFittingHeight = nextHeight
            onIntrinsicSizeInvalidated?()
        }
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class PopoverPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 348
    private static let minPanelHeight: CGFloat = 200

    private let viewModel: VoltGuardViewModel
    private let panel: VoltGuardPanel
    private let containerView: AppearanceAwarePopoverContainer
    private let scrollView: NSScrollView
    private let documentView: FlippedDocumentView
    private let contentHostingView: SizingHostingView<PopoverContentView>

    weak var statusButton: NSStatusBarButton?

    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private nonisolated(unsafe) var liveScrollStartObserver: NSObjectProtocol?
    private nonisolated(unsafe) var liveScrollEndObserver: NSObjectProtocol?
    private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?

    private var layoutScheduled = false
    private var lastResignCloseOnStatusButtonNs: UInt64 = 0
    private(set) var isOpen = false
    var onDidOpen: (() -> Void)?
    var onDidClose: (() -> Void)?

    init(viewModel: VoltGuardViewModel) {
        self.viewModel = viewModel

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420)
        self.panel = VoltGuardPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.containerView = AppearanceAwarePopoverContainer(frame: initialRect)
        self.scrollView = NSScrollView(frame: .zero)
        self.documentView = FlippedDocumentView(frame: .zero)
        self.contentHostingView = SizingHostingView(
            rootView: PopoverContentView(viewModel: viewModel, panelWidth: Self.panelWidth)
        )

        super.init()

        self.contentHostingView.rootView = PopoverContentView(
            viewModel: viewModel,
            panelWidth: Self.panelWidth,
            onContentHeightChange: { [weak self] _ in
                self?.scheduleLayoutUpdate()
            }
        )

        configurePanel()
        configureSubviews()
        attachObservers()
    }

    deinit {
        let nc = NotificationCenter.default
        if let o = liveScrollStartObserver { nc.removeObserver(o) }
        if let o = liveScrollEndObserver { nc.removeObserver(o) }
        if let o = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
    }

    private func configurePanel() {
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        panel.contentView = containerView
    }

    private func configureSubviews() {
        contentHostingView.sizingOptions = [.intrinsicContentSize]
        contentHostingView.onIntrinsicSizeInvalidated = { [weak self] in
            self?.scheduleLayoutUpdate()
        }

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.autoresizingMask = [.width, .height]
        scrollView.wantsLayer = true
        scrollView.contentView.wantsLayer = true

        documentView.wantsLayer = true
        documentView.addSubview(contentHostingView)
        scrollView.documentView = documentView
        containerView.setPopoverContentView(scrollView)
    }

    private func attachObservers() {
        let nc = NotificationCenter.default
        liveScrollStartObserver = nc.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewModel.beginLiveScroll() }
        }
        liveScrollEndObserver = nc.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewModel.endLiveScroll() }
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.containerView.updateAppearanceColors() }
        }
    }

    private func scheduleLayoutUpdate() {
        guard isOpen, !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutScheduled = false
            guard self.isOpen else { return }
            self.performLayoutUpdate(repositionToAnchor: false)
        }
    }

    private func performLayoutUpdate(repositionToAnchor: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        containerView.updateAppearanceColors()

        let w = Self.panelWidth
        let maxAvailableHeight: CGFloat = {
            if let button = statusButton, let buttonWin = button.window {
                let buttonRect = buttonWin.convertToScreen(button.convert(button.bounds, to: nil))
                let screen = buttonWin.screen ?? NSScreen.main
                let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                return max(Self.minPanelHeight, buttonRect.minY - visible.minY - 14)
            }
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            return max(Self.minPanelHeight, visible.height - 32)
        }()

        // Measure intrinsic SwiftUI content height after flushing pending SwiftUI layout!
        let savedScrollOrigin = scrollView.contentView.bounds.origin
        contentHostingView.frame = NSRect(x: 0, y: 0, width: w, height: max(Self.minPanelHeight, contentHostingView.frame.height))
        contentHostingView.layoutSubtreeIfNeeded()
        let contentFit = contentHostingView.fittingSize
        let naturalContentHeight = max(Self.minPanelHeight, ceil(contentFit.height))
        let panelH = min(maxAvailableHeight, naturalContentHeight)

        let docH = max(panelH, naturalContentHeight)
        let containerRect = NSRect(x: 0, y: 0, width: w, height: panelH)
        let previousSize = panel.frame.size

        if repositionToAnchor, let button = statusButton, let buttonWin = button.window {
            let buttonRect = buttonWin.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = buttonWin.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            var x = round(buttonRect.midX - w / 2.0)
            x = max(visible.minX + 8, min(visible.maxX - w - 8, x))
            // Anchor top edge cleanly 6pt below menu bar; never push top edge above menu bar
            let y = round(buttonRect.minY - panelH - 6)
            panel.setFrame(NSRect(x: x, y: max(visible.minY + 8, y), width: w, height: panelH), display: true)
        } else if abs(panel.frame.height - panelH) > 0.5 {
            var frame = panel.frame
            let topEdge = frame.maxY
            let screen = statusButton?.window?.screen ?? panel.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            frame.size.height = panelH
            frame.origin.y = max(visible.minY + 8, topEdge - panelH)
            panel.setFrame(frame, display: true)
        }

        if abs(previousSize.width - panel.frame.size.width) > 0.5
            || abs(previousSize.height - panel.frame.size.height) > 0.5 {
            panel.invalidateShadow()
        }

        containerView.frame = containerRect
        scrollView.frame = containerRect
        let newDocFrame = NSRect(x: 0, y: 0, width: w, height: docH)
        let sizeChanged = documentView.frame != newDocFrame
            || contentHostingView.frame != newDocFrame
            || abs(previousSize.height - panel.frame.size.height) > 0.5
        if documentView.frame != newDocFrame {
            documentView.frame = newDocFrame
        }
        if contentHostingView.frame != newDocFrame {
            contentHostingView.frame = newDocFrame
        }
        if sizeChanged {
            contentHostingView.layoutSubtreeIfNeeded()
            let maxY = max(0, docH - panelH)
            let clampedY = max(0, min(savedScrollOrigin.y, maxY))
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func open(relativeTo button: NSStatusBarButton, showDiagnostics: Bool) {
        guard !isOpen else { return }
        statusButton = button
        isOpen = true

        viewModel.setPopoverVisible(true, showDiagnostics: showDiagnostics)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        performLayoutUpdate(repositionToAnchor: true)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }

        installDismissMonitors()
        onDidOpen?()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        removeDismissMonitors()
        viewModel.setPopoverVisible(false)
        onDidClose?()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.orderOut(nil)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.10
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isOpen else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                }
            })
        }
    }

    func recentlyClosedByStatusButtonResign() -> Bool {
        guard lastResignCloseOnStatusButtonNs != 0 else { return false }
        let elapsed = DispatchTime.now().uptimeNanoseconds &- lastResignCloseOnStatusButtonNs
        lastResignCloseOnStatusButtonNs = 0
        return elapsed < 250_000_000
    }

    private func isMouseInsideStatusButton() -> Bool {
        guard let button = statusButton, let btnWin = button.window else { return false }
        let btnScreenRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
        return btnScreenRect.contains(NSEvent.mouseLocation)
    }

    func windowDidResignKey(_ notification: Notification) {
        if isOpen && panel.childWindows?.isEmpty != false {
            if isMouseInsideStatusButton() {
                // Record timestamp so handleStatusItemClick does not immediately reopen the popover
                lastResignCloseOnStatusButtonNs = DispatchTime.now().uptimeNanoseconds
            }
            close()
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                // Avoid double-toggle when the click actually landed on our status bar button
                if let button = self.statusButton, let btnWin = button.window {
                    let btnScreenRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
                    if btnScreenRect.contains(NSEvent.mouseLocation) {
                        return
                    }
                }
                self.close()
            }
        }
        // Handle app-wide shortcuts cleanly inside the floating panel without stealing Escape from pickers/editors
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            let eventWindowNumber = event.windowNumber
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isOpen, eventWindowNumber == self.panel.windowNumber else { return false }
                switch key {
                case ",":
                    self.close()
                    self.viewModel.openSettings(section: .general)
                    return true
                case "r":
                    self.viewModel.refreshNow()
                    return true
                case "q":
                    self.viewModel.quitApp()
                    return true
                default:
                    return false
                }
            }
            return handled ? nil : event
        }
    }

    private func removeDismissMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }
}

// MARK: - Dedicated Native macOS Settings & Battery Details Window

@MainActor
final class SettingsWindowSelection: ObservableObject {
    @Published var selectedSection: SettingsSection = .general
}

@MainActor
private final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: VoltGuardViewModel
    private let selection = SettingsWindowSelection()
    private var window: NSWindow?

    init(viewModel: VoltGuardViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    func show(section: SettingsSection) {
        selection.selectedSection = section
        if window == nil {
            let rootView = SettingsWindowView(viewModel: viewModel, selection: selection)
            let hosting = NSHostingController(rootView: rootView)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 540),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "VoltGuard Settings"
            win.toolbarStyle = .unified
            win.titlebarAppearsTransparent = false
            win.minSize = NSSize(width: 620, height: 440)
            win.isReleasedWhenClosed = false
            win.contentViewController = hosting
            win.delegate = self
            win.center()
            self.window = win
        }

        viewModel.setSettingsWindowVisible(true)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.setSettingsWindowVisible(false)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        viewModel.setSettingsWindowVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        viewModel.setSettingsWindowVisible(true)
    }
}
