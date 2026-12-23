import AppKit
import SwiftUI

@MainActor
final class SettingsWindowSelection: ObservableObject {
    @Published var selectedSection: SettingsSection = .general
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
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
