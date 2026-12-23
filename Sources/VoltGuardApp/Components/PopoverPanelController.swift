import AppKit
import SwiftUI

private final class VoltGuardPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Appearance-aware popover backdrop using `NSGlassEffectView` on macOS 26+ when available,
/// falling back to `NSVisualEffectView(.popover)` on macOS 14–15, with an opaque backing view
/// when Reduce Transparency is enabled.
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
final class PopoverPanelController: NSObject, NSWindowDelegate {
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
                if let button = self.statusButton, let btnWin = button.window {
                    let btnScreenRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
                    if btnScreenRect.contains(NSEvent.mouseLocation) {
                        return
                    }
                }
                self.close()
            }
        }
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
