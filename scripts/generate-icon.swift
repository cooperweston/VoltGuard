#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates an Apple HIG–compliant macOS squircle app icon (VoltGuard.icns)
// using continuous superellipse geometry, subtle depth, and restrained Apple Battery styling.

func drawVoltGuardIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let s = rect.width

        // Apple macOS icon grid: ~824/1024 squircle centered in canvas
        let inset = s * 0.0976
        let squircleRect = rect.insetBy(dx: inset, dy: inset)
        let cornerRadius = squircleRect.width * 0.2237
        let squirclePath = CGPath(
            roundedRect: squircleRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        // Subtle ambient shadow under the squircle
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.018),
            blur: s * 0.038,
            color: NSColor.black.withAlphaComponent(0.32).cgColor
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.14, alpha: 1.0).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Clip to squircle for background gradient and inner specular rim
        ctx.saveGState()
        ctx.addPath(squirclePath)
        ctx.clip()

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bgColors = [
            NSColor(calibratedRed: 0.16, green: 0.19, blue: 0.22, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.12, alpha: 1.0).cgColor,
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: s * 0.5, y: squircleRect.maxY),
                end: CGPoint(x: s * 0.5, y: squircleRect.minY),
                options: []
            )
        }

        // Subtle radial green aura behind the battery
        let auraColors = [
            NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.22).cgColor,
            NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.0).cgColor,
        ] as CFArray
        if let auraGrad = CGGradient(colorsSpace: colorSpace, colors: auraColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                auraGrad,
                startCenter: CGPoint(x: s * 0.46, y: s * 0.50),
                startRadius: 0,
                endCenter: CGPoint(x: s * 0.50, y: s * 0.50),
                endRadius: squircleRect.width * 0.55,
                options: []
            )
        }

        // Subtle inner top-edge glass specular highlight
        ctx.addPath(squirclePath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(max(1.0, s * 0.008))
        ctx.strokePath()
        ctx.restoreGState()

        // --- Crisp Apple-style Horizontal Battery Silhouette ---
        let battW = squircleRect.width * 0.64
        let battH = squircleRect.height * 0.36
        let nubW = squircleRect.width * 0.048
        let nubGap = squircleRect.width * 0.022
        let totalW = battW + nubGap + nubW
        let battX = rect.midX - totalW / 2.0
        let battY = rect.midY - battH / 2.0
        let battRect = CGRect(x: battX, y: battY, width: battW, height: battH)
        let battRadius = battH * 0.24
        let strokeW = max(1.5, s * 0.026)

        // Subtle recessed battery interior fill
        let battPath = CGPath(roundedRect: battRect, cornerWidth: battRadius, cornerHeight: battRadius, transform: nil)
        ctx.saveGState()
        ctx.addPath(battPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Luminous Apple System Green 80% charge fill inside battery
        let innerPad = strokeW * 1.15
        let innerRect = battRect.insetBy(dx: innerPad, dy: innerPad)
        let fillRect = CGRect(
            x: innerRect.minX,
            y: innerRect.minY,
            width: innerRect.width * 0.78,
            height: innerRect.height
        )
        let fillRadius = max(1.0, innerRect.height * 0.18)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.clip()
        let greenColors = [
            NSColor(calibratedRed: 0.26, green: 0.89, blue: 0.42, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.16, green: 0.76, blue: 0.31, alpha: 1.0).cgColor,
        ] as CFArray
        if let greenGrad = CGGradient(colorsSpace: colorSpace, colors: greenColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                greenGrad,
                start: CGPoint(x: fillRect.midX, y: fillRect.maxY),
                end: CGPoint(x: fillRect.midX, y: fillRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Crisp 80% charge-limit marker tick (VoltGuard signature detail)
        let tickX = fillRect.maxX + max(1.0, s * 0.012)
        let tickW = max(1.2, s * 0.014)
        let tickRect = CGRect(
            x: tickX,
            y: innerRect.minY + innerRect.height * 0.12,
            width: tickW,
            height: innerRect.height * 0.76
        )
        let tickPath = CGPath(roundedRect: tickRect, cornerWidth: tickW / 2, cornerHeight: tickW / 2, transform: nil)
        ctx.addPath(tickPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        ctx.fillPath()

        // Battery outer rim stroke
        ctx.saveGState()
        ctx.addPath(battPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(strokeW)
        ctx.strokePath()
        ctx.restoreGState()

        // Positive battery terminal nub
        let nubH = battH * 0.42
        let nubRect = CGRect(
            x: battRect.maxX + nubGap,
            y: battRect.midY - nubH / 2.0,
            width: nubW,
            height: nubH
        )
        let nubPath = CGPath(roundedRect: nubRect, cornerWidth: nubW * 0.45, cornerHeight: nubW * 0.45, transform: nil)
        ctx.addPath(nubPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.82).cgColor)
        ctx.fillPath()

        // Subtle crisp white bolt emblem centered over the green charge bar
        if s >= 32 {
            let boltH = innerRect.height * 0.62
            let boltW = boltH * 0.58
            let cx = fillRect.midX
            let cy = fillRect.midY

            let bolt = CGMutablePath()
            bolt.move(to: CGPoint(x: cx + boltW * 0.12, y: cy + boltH * 0.50))
            bolt.addLine(to: CGPoint(x: cx - boltW * 0.48, y: cy - boltH * 0.04))
            bolt.addLine(to: CGPoint(x: cx - boltW * 0.02, y: cy - boltH * 0.04))
            bolt.addLine(to: CGPoint(x: cx - boltW * 0.14, y: cy - boltH * 0.50))
            bolt.addLine(to: CGPoint(x: cx + boltW * 0.48, y: cy + boltH * 0.06))
            bolt.addLine(to: CGPoint(x: cx + boltW * 0.02, y: cy + boltH * 0.06))
            bolt.closeSubpath()

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -s * 0.004),
                blur: s * 0.012,
                color: NSColor.black.withAlphaComponent(0.25).cgColor
            )
            ctx.addPath(bolt)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        return true
    }
    return image
}

func savePNG(_ image: NSImage, pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create bitmap rep"])
    }
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(
        in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
        from: .zero,
        operation: .copy,
        fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url, options: .atomic)
}

let args = CommandLine.arguments
let outputIcnsPath = args.count > 1 ? args[1] : "Resources/VoltGuard.icns"
let previewPngPath = args.count > 2 ? args[2] : nil

let fm = FileManager.default
let tmpDir = fm.temporaryDirectory.appendingPathComponent("VoltGuard-\(UUID().uuidString).iconset", isDirectory: true)
try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmpDir) }

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for spec in specs {
    let img = drawVoltGuardIcon(size: CGFloat(spec.px))
    try savePNG(img, pixels: spec.px, to: tmpDir.appendingPathComponent(spec.name))
}

if let previewPath = previewPngPath {
    let previewImg = drawVoltGuardIcon(size: 512)
    let previewURL = URL(fileURLWithPath: previewPath)
    try fm.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try savePNG(previewImg, pixels: 512, to: previewURL)
}

let outURL = URL(fileURLWithPath: outputIcnsPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("Generated \(outURL.path)")
