import AppKit
import VoltGuardCore

enum MenuBarBatteryIconRenderer {
    private struct IconCacheKey: Hashable {
        let soc: Int
        let mode: OperatingMode
        let isUnavailable: Bool
        let isConnecting: Bool
        let limitUI: Int?
        let isLimitEnabled: Bool
    }

    @MainActor
    private static var cache: [IconCacheKey: NSImage] = [:]

    /// Renders or returns a cached monochrome template icon for the macOS menu bar:
    /// a vector battery silhouette on battery power, or mode-specific SF Symbols otherwise.
    @MainActor
    static func makeTemplateImage(
        soc: Int,
        mode: OperatingMode,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        let isUnavailable: Bool
        let isConnecting: Bool
        switch connectionState {
        case .unavailable:
            isUnavailable = true; isConnecting = false
        case .connecting:
            isUnavailable = false; isConnecting = true
        case .connected, .reconnecting:
            isUnavailable = false; isConnecting = false
        }
        let usesSilhouette = isConnecting || (!isUnavailable && mode == .onBattery)
        let key = IconCacheKey(
            soc: usesSilhouette ? max(0, min(100, soc)) : -1,
            mode: (isUnavailable || isConnecting) ? .holdingOnAC : mode,
            isUnavailable: isUnavailable,
            isConnecting: isConnecting,
            limitUI: usesSilhouette && isLimitEnabled ? limitUI : nil,
            isLimitEnabled: usesSilhouette ? isLimitEnabled : false
        )
        if let cached = cache[key] {
            return cached
        }
        let rendered = renderTemplateImage(
            soc: soc,
            mode: mode,
            connectionState: connectionState,
            limitUI: limitUI,
            isLimitEnabled: isLimitEnabled
        )
        if cache.count > 64 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = rendered
        return rendered
    }

    private static func renderTemplateImage(
        soc: Int,
        mode: OperatingMode,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        switch connectionState {
        case .unavailable:
            if let sym = makeSymbolTemplateImage(named: "exclamationmark.triangle") {
                return sym
            }
            return makeBatterySilhouette(soc: soc, connectionState: connectionState, limitUI: limitUI, isLimitEnabled: isLimitEnabled)
        case .connecting:
            return makeBatterySilhouette(soc: soc, connectionState: connectionState, limitUI: limitUI, isLimitEnabled: isLimitEnabled)
        case .connected, .reconnecting:
            break
        }

        if mode == .onBattery {
            return makeBatterySilhouette(soc: soc, connectionState: connectionState, limitUI: limitUI, isLimitEnabled: isLimitEnabled)
        }

        let symbolName: String = {
            switch mode {
            case .charging, .topUp: return "bolt.fill"
            case .holdingOnAC: return "powerplug.fill"
            case .pausedOnAC: return "pause.circle.fill"
            case .sailing: return "wind"
            case .heatProtected: return "flame.fill"
            case .discharging, .dischargingManualNeeded: return "arrow.down.circle.fill"
            case .calibrating: return "dial.medium.fill"
            case .disabled: return "bolt.slash"
            case .onBattery: return "battery.75percent"
            }
        }()

        if let sym = makeSymbolTemplateImage(named: symbolName) {
            return sym
        }
        return makeBatterySilhouette(soc: soc, connectionState: connectionState, limitUI: limitUI, isLimitEnabled: isLimitEnabled)
    }

    private static func makeSymbolTemplateImage(named symbolName: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return nil
        }
        image.isTemplate = true
        return image
    }

    private static func makeBatterySilhouette(
        soc: Int,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        let width: CGFloat = 25
        let height: CGFloat = 13
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let bodyRect = NSRect(x: 1.0, y: 1.5, width: 20.5, height: 10.0)
            let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.6, yRadius: 2.6)
            bodyPath.lineWidth = 1.15

            NSColor.labelColor.withAlphaComponent(0.92).setStroke()
            bodyPath.stroke()

            let nubRect = NSRect(x: bodyRect.maxX + 1.0, y: bodyRect.midY - 2.0, width: 1.7, height: 4.0)
            let nubPath = NSBezierPath(roundedRect: nubRect, xRadius: 0.85, yRadius: 0.85)
            NSColor.labelColor.withAlphaComponent(0.75).setFill()
            nubPath.fill()

            switch connectionState {
            case .unavailable:
                let bar = NSBezierPath(roundedRect: NSRect(x: bodyRect.midX - 0.8, y: bodyRect.minY + 3.8, width: 1.6, height: 4.2), xRadius: 0.7, yRadius: 0.7)
                NSColor.labelColor.setFill()
                bar.fill()
                let dot = NSBezierPath(ovalIn: NSRect(x: bodyRect.midX - 0.85, y: bodyRect.minY + 1.6, width: 1.7, height: 1.7))
                dot.fill()
                return true
            case .connecting:
                let inner = bodyRect.insetBy(dx: 2.0, dy: 2.0)
                let fillRect = NSRect(x: inner.minX, y: inner.minY, width: inner.width * 0.5, height: inner.height)
                NSColor.labelColor.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.2, yRadius: 1.2).fill()
                return true
            case .connected, .reconnecting:
                break
            }

            let clamped = max(0, min(100, soc))
            let inner = bodyRect.insetBy(dx: 1.9, dy: 1.9)
            let fillWidth = clamped == 0 ? 0 : max(1.6, inner.width * CGFloat(clamped) / 100.0)
            if fillWidth > 0 {
                let fillRect = NSRect(x: inner.minX, y: inner.minY, width: fillWidth, height: inner.height)
                NSColor.labelColor.withAlphaComponent(0.92).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.15, yRadius: 1.15).fill()
            }

            if isLimitEnabled, let limit = limitUI, limit >= 20, limit < 100 {
                let tickX = inner.minX + inner.width * CGFloat(limit) / 100.0
                let tick = NSBezierPath(rect: NSRect(x: round(tickX) - 0.5, y: bodyRect.minY + 0.6, width: 1.0, height: 1.4))
                NSColor.labelColor.withAlphaComponent(0.6).setFill()
                tick.fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}
