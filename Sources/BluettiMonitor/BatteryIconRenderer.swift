import AppKit
import CoreText
import SwiftUI

/// Everything the menu bar icon shows.
struct BatteryIconState: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        /// The battery is gaining charge. Drawn as a bolt.
        case charging
        /// The battery is losing charge. Drawn as a down arrow.
        case discharging
        /// Plugged in, but the battery is not charging. Drawn as a pause symbol.
        case holding
    }

    /// Battery level, 0...100.
    var level: Int
    /// Charge limit, 1...99. Use nil (or 100) when the limit is off.
    var limit: Int?
    var direction: Direction
    /// Current system power use in watts. Use nil to hide it.
    var watts: Double?
}

/// The icon layouts. The raw value is safe to store in UserDefaults.
enum BatteryIconStyle: String, CaseIterable, Identifiable, Sendable {
    /// Direction inside a small battery, percentage above power.
    case stack
    /// Direction inside a ring, percentage above power.
    case ring

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stack: return String(localized: "Stack")
        case .ring: return String(localized: "Ring")
        }
    }
}

/// Draws the battery icon as a template image,
/// so macOS colours it for light, dark and highlighted menu bars.
enum BatteryIconRenderer {
    private static let height: CGFloat = 18

    static func image(for state: BatteryIconState, style: BatteryIconStyle) -> NSImage {
        let width = imageWidth(for: state, style: style)

        // flipped: true gives a top-left origin, matching the design coordinates.
        // The handler runs again for each display scale, so the icon stays sharp.
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            switch style {
            case .stack: drawStack(state, in: context)
            case .ring: drawRing(state, in: context)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityLabel(for: state)
        return image
    }

    static func accessibilityLabel(for state: BatteryIconState) -> String {
        var parts = ["Battery \(clampedLevel(state))%"]
        switch state.direction {
        case .charging: parts.append("charging")
        case .discharging: parts.append("discharging")
        case .holding: parts.append("plugged in, not charging")
        }
        if let limit = activeLimit(state) { parts.append("limit \(limit)%") }
        if let watts = roundedWatts(state.watts) { parts.append("using \(watts) watts") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Width

    /// Always reserves two digits, so 9W -> 10W does not move neighbouring icons.
    private static func imageWidth(for state: BatteryIconState, style: BatteryIconStyle) -> CGFloat {
        let watts = wattsString(state.watts)
        let textX = stackedTextX(style)
        let percentSize: CGFloat = watts == nil ? 11 : 9
        var widest = max(textWidth("\(clampedLevel(state))%", size: percentSize, weight: .semibold),
                         textWidth("00%", size: percentSize, weight: .semibold))
        if let watts {
            widest = max(widest,
                         textWidth(watts, size: 8.5, weight: .medium),
                         textWidth("00W", size: 8.5, weight: .medium))
        }
        return ceil(textX + widest + 1)
    }

    private static func stackedTextX(_ style: BatteryIconStyle) -> CGFloat {
        style == .stack ? 30 : 21
    }

    // MARK: - Layouts

    private static func drawStack(_ state: BatteryIconState, in context: CGContext) {
        drawBattery(state,
                    body: NSRect(x: 1.5, y: 3, width: 23, height: 12), bodyRadius: 3.6,
                    terminal: NSRect(x: 25.7, y: 6.8, width: 1.6, height: 4.4),
                    fill: NSRect(x: 3, y: 4.5, width: 20, height: 9), fillRadius: 2.2,
                    notchYs: [0.9, 13.9])
        glyph(for: state.direction, at: CGPoint(x: 10, y: 4.5)).fill()
        drawStackedText(state, x: stackedTextX(.stack), in: context)
    }

    private static func drawRing(_ state: BatteryIconState, in context: CGContext) {
        let center = CGPoint(x: 9.5, y: 9)
        let radius: CGFloat = 7
        let top = -CGFloat.pi / 2
        context.setLineWidth(2)
        context.setLineCap(.butt)

        // Track
        setAlpha(0.28)
        context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                         width: radius * 2, height: radius * 2))

        // Charge level, clockwise from the top.
        // The context is flipped, so clockwise: false appears clockwise on screen.
        setAlpha(1)
        let level = clampedLevel(state)
        if level > 0 {
            context.beginPath()
            context.addArc(center: center, radius: radius,
                           startAngle: top, endAngle: top + 2 * .pi * CGFloat(level) / 100,
                           clockwise: false)
            context.strokePath()
        }

        // Limit notch
        if let limit = activeLimit(state) {
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: 2 * .pi * CGFloat(limit) / 100)
            fillRounded(NSRect(x: -0.8, y: -9, width: 1.6, height: 4.6), radius: 0.5)
            context.restoreGState()
        }

        glyph(for: state.direction, at: CGPoint(x: 7.1, y: 5.4), scale: 0.8).fill()
        drawStackedText(state, x: stackedTextX(.ring), in: context)
    }

    // MARK: - Shared parts

    /// Outline, terminal, charge fill and limit notches. Leaves the colour at full alpha.
    private static func drawBattery(_ state: BatteryIconState,
                                    body: NSRect, bodyRadius: CGFloat,
                                    terminal: NSRect,
                                    fill: NSRect, fillRadius: CGFloat,
                                    notchYs: [CGFloat]) {
        setAlpha(0.55)
        let outline = NSBezierPath(roundedRect: body, xRadius: bodyRadius, yRadius: bodyRadius)
        outline.lineWidth = 1
        outline.stroke()
        fillRounded(terminal, radius: terminal.width / 2)

        let level = clampedLevel(state)
        if level > 0 {
            setAlpha(0.28)
            var levelRect = fill
            levelRect.size.width = fill.width * CGFloat(level) / 100
            fillRounded(levelRect, radius: fillRadius)
        }

        setAlpha(1)
        if let limit = activeLimit(state) {
            let x = fill.minX + fill.width * CGFloat(limit) / 100 - 0.8
            for y in notchYs {
                fillRounded(NSRect(x: x, y: y, width: 1.6, height: 3.2), radius: 0.5)
            }
        }
    }

    /// Percentage above power, or one larger percentage when power is hidden.
    private static func drawStackedText(_ state: BatteryIconState, x: CGFloat, in context: CGContext) {
        let percent = "\(clampedLevel(state))%"
        if let watts = wattsString(state.watts) {
            drawText(percent, size: 9, weight: .semibold, x: x, baseline: 7.6, in: context)
            drawText(watts, size: 8.5, weight: .medium, x: x, baseline: 16.4, in: context)
        } else {
            drawText(percent, size: 11, weight: .semibold, x: x, baseline: 13, in: context)
        }
    }

    /// Symbols are drawn in a 6 x 9 pt box with a top-left origin.
    private static func glyph(for direction: BatteryIconState.Direction, at origin: CGPoint,
                              scale: CGFloat = 1) -> NSBezierPath {
        let polygons: [[(CGFloat, CGFloat)]]
        switch direction {
        case .charging:
            polygons = [[(3.9, 0), (0.3, 5.1), (2.6, 5.1), (2, 9), (5.7, 3.7), (3.3, 3.7)]]
        case .discharging:
            polygons = [[(3, 8.4), (0.1, 5), (2.1, 5), (2.1, 0.7), (3.9, 0.7), (3.9, 5), (5.9, 5)]]
        case .holding:
            polygons = [[(0.7, 1), (2.5, 1), (2.5, 8), (0.7, 8)],
                        [(3.5, 1), (5.3, 1), (5.3, 8), (3.5, 8)]]
        }

        let path = NSBezierPath()
        for polygon in polygons {
            for (index, point) in polygon.enumerated() {
                let target = NSPoint(x: origin.x + point.0 * scale, y: origin.y + point.1 * scale)
                if index == 0 { path.move(to: target) } else { path.line(to: target) }
            }
            path.close()
        }
        return path
    }

    /// Only alpha matters in a template image; macOS supplies the colour.
    private static func setAlpha(_ alpha: CGFloat) {
        let color = NSColor.black.withAlphaComponent(alpha)
        color.setFill()
        color.setStroke()
    }

    private static func fillRounded(_ rect: NSRect, radius: CGFloat) {
        let safeRadius = min(radius, rect.width / 2, rect.height / 2)
        NSBezierPath(roundedRect: rect, xRadius: safeRadius, yRadius: safeRadius).fill()
    }

    // MARK: - Text

    private static func line(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, size: size, weight: weight), nil, nil, nil))
    }

    private static func drawText(_ text: String, size: CGFloat, weight: NSFont.Weight,
                                 x: CGFloat, baseline: CGFloat, in context: CGContext) {
        context.saveGState()
        // The context is flipped, so flip the glyphs back upright.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line(text, size: size, weight: weight), context)
        context.restoreGState()
    }

    // MARK: - Values

    private static func clampedLevel(_ state: BatteryIconState) -> Int {
        min(max(state.level, 0), 100)
    }

    private static func activeLimit(_ state: BatteryIconState) -> Int? {
        guard let limit = state.limit, (1..<100).contains(limit) else { return nil }
        return limit
    }

    private static func roundedWatts(_ watts: Double?) -> Int? {
        guard let watts, watts.isFinite else { return nil }
        return Int(abs(watts).rounded())
    }

    /// "24W"; power stations go well past 999 W, so from 1000 W on it switches
    /// to kilowatts ("1.7kW", "12kW") instead of capping at 999W.
    private static func wattsString(_ watts: Double?) -> String? {
        guard let rounded = roundedWatts(watts) else { return nil }
        if rounded < 1000 { return "\(rounded)W" }
        let kilowatts = Double(rounded) / 1000
        return kilowatts >= 9.95 ? "\(Int(kilowatts.rounded()))kW" : String(format: "%.1fkW", kilowatts)
    }
}

#if DEBUG
struct BatteryIconRenderer_Previews: PreviewProvider {
    private static let states: [BatteryIconState] = [
        .init(level: 62, limit: 80, direction: .charging, watts: 24),
        .init(level: 80, limit: 80, direction: .holding, watts: 18),
        .init(level: 47, limit: 80, direction: .discharging, watts: 9),
        .init(level: 100, limit: nil, direction: .discharging, watts: 12),
        .init(level: 62, limit: 80, direction: .charging, watts: nil),
        .init(level: 5, limit: 80, direction: .discharging, watts: 118)
    ]

    private static var icons: some View {
        HStack(alignment: .top, spacing: 24) {
            ForEach(BatteryIconStyle.allCases) { style in
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                        Image(nsImage: BatteryIconRenderer.image(for: state, style: style))
                    }
                }
            }
        }
        .padding(20)
    }

    static var previews: some View {
        HStack(spacing: 0) {
            icons.foregroundColor(.black).background(Color.white)
            icons.foregroundColor(.white).background(Color.black)
        }
    }
}
#endif
