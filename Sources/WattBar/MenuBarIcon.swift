import AppKit

/// Draws the whole menu bar item as one image: [symbol] [watts] [battery with the charge level and percent].
/// The image is a plain bitmap rendered for the menu bar's current appearance: a drawing-handler image
/// gets re-rendered by the Tahoe menu bar on every frame and burns a whole CPU core.
enum MenuBarIcon {
    enum Fill: Equatable { case normal, charging, low, critical, lowPower }

    struct Content: Equatable {
        var symbol: String?
        var symbolTint: NSColor?
        var text: String?
        var percent: Int
        var showPercent: Bool
        var fill: Fill
        var appearance: NSAppearance.Name
    }

    private static let height: CGFloat = 18
    private static let bodySize = NSSize(width: 25, height: 12)
    private static let capSize = NSSize(width: 1.8, height: 4.5)
    private static let capGap: CGFloat = 1
    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static let percentFont: NSFont = {
        let base = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 9.5) } ?? base
    }()

    static func image(_ c: Content, appearance: NSAppearance, scale: CGFloat) -> NSImage {
        let symbol = c.symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        }
        let textWidth = c.text.map { ceil(($0 as NSString).size(withAttributes: [.font: textFont]).width) } ?? 0

        var width = bodySize.width + capGap + capSize.width
        if let symbol { width += symbol.size.width + 2 }
        if c.text != nil { width += textWidth + 5 }
        let size = NSSize(width: ceil(width), height: height)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return NSImage(size: size) }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
            let label = NSColor.labelColor
            var x: CGFloat = 0
            if let symbol {
                let rect = NSRect(x: x, y: (height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
                drawTinted(symbol, in: rect, color: c.symbolTint ?? label)
                x += symbol.size.width + 2
            }
            if let text = c.text {
                let y = (height - textFont.capHeight) / 2 + textFont.descender
                (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: textFont, .foregroundColor: label])
                x += textWidth + 5
            }
            drawBattery(at: NSPoint(x: x, y: (height - bodySize.height) / 2), c, label: label)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    static func color(for fill: Fill) -> NSColor {
        switch fill {
        case .normal: return .labelColor
        case .charging: return NSColor(hex: 0x30D158)
        case .low: return NSColor(hex: 0xFF9F0A)
        case .critical: return NSColor(hex: 0xFF453A)
        case .lowPower: return NSColor(hex: 0xFFD60A)
        }
    }

    private static func drawTinted(_ symbol: NSImage, in rect: NSRect, color: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        symbol.draw(in: rect)
        color.setFill()
        rect.fill(using: .sourceAtop)
        ctx.endTransparencyLayer()
    }

    private static func drawBattery(at origin: NSPoint, _ c: Content, label: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let body = NSRect(origin: origin, size: bodySize)
        let bodyPath = NSBezierPath(roundedRect: body, xRadius: 3.6, yRadius: 3.6)
        let level = body.width * CGFloat(min(max(c.percent, 0), 100)) / 100
        let fillColor = color(for: c.fill)

        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        label.withAlphaComponent(0.3).setFill()
        bodyPath.fill()

        NSGraphicsContext.saveGraphicsState()
        bodyPath.addClip()
        fillColor.setFill()
        NSRect(x: body.minX, y: body.minY, width: level, height: body.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        let cap = NSRect(x: body.maxX + capGap, y: body.midY - capSize.height / 2, width: capSize.width, height: capSize.height)
        (c.percent >= 100 ? fillColor : label.withAlphaComponent(0.35)).setFill()
        NSBezierPath(roundedRect: cap, xRadius: 0.9, yRadius: 0.9).fill()

        if c.showPercent {
            let digits = "\(c.percent)" as NSString
            let size = digits.size(withAttributes: [.font: percentFont])
            let point = NSPoint(x: body.midX - size.width / 2,
                                y: body.midY - percentFont.capHeight / 2 + percentFont.descender)
            // Digits are cut out of the charged part, like on iOS…
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            ctx.setBlendMode(.destinationOut)
            digits.draw(at: point, withAttributes: [.font: percentFont, .foregroundColor: NSColor.black])
            ctx.setBlendMode(.normal)
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            // …and drawn solid over the empty part, where a cut-out would be hard to read.
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: body.minX + level, y: body.minY, width: body.width - level, height: body.height).clip()
            digits.draw(at: point, withAttributes: [.font: percentFont, .foregroundColor: label])
            NSGraphicsContext.restoreGraphicsState()
        }
        ctx.endTransparencyLayer()
    }
}
