// The menu bar icon: a battery with the charge level and percentage drawn
// inside it, then what the battery is doing (a bolt, an arrow or a plug) and,
// optionally, the power and grid voltage in small type. Drawn by hand as one
// template image so it reads as a single compact item, not a line of text.

import AppKit

enum BatteryState: Equatable {
    case charging
    case discharging
    /// Input present but the battery is idle: grid passthrough or full.
    case onGrid
    case idle
}

/// How the menu bar item looks: a `BatteryIconRenderer` style, or one of
/// the app's own looks.
enum MenuBarStyle: String, CaseIterable {
    case stack
    case ring
    /// Battery with the level inside, a state glyph and small figures (`BatteryIcon`).
    case compact
    /// SF Symbol battery followed by text.
    case classic

    /// The renderer style, nil for the two earlier looks.
    var iconStyle: BatteryIconStyle? { BatteryIconStyle(rawValue: rawValue) }

    var displayName: String {
        if let iconStyle { return iconStyle.displayName }
        return self == .compact ? String(localized: "Compact") : String(localized: "Classic")
    }
}

enum BatteryIcon {
    private static let height: CGFloat = 18
    private static let bodyWidth: CGFloat = 27

    /// - Parameters:
    ///   - soc: 0...100, or nil while there is no reading.
    ///   - power: Formatted power ("252 W", "1.2 kW"), shown after the state glyph.
    ///   - voltage: Formatted grid voltage, stacked under the power when both are shown.
    static func image(soc: Int?, state: BatteryState, power: String? = nil, voltage: String? = nil) -> NSImage {
        let lines = [power, voltage].compactMap { $0 }
        let stacked = lines.count > 1
        // The glyph is a sign in front of the figures, so it is smaller when they follow.
        let symbol = glyphName(state).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: lines.isEmpty ? 10 : 9, weight: .bold))
        let texts = lines.map { figure($0, size: stacked ? 8.5 : 11) }

        let batteryEnd = bodyWidth + 2.5
        let glyphX = batteryEnd + 2.5
        let glyphWidth = symbol?.size.width ?? 0
        let textX = glyphX + glyphWidth + (symbol == nil ? 0 : 1.5)
        let textWidth = texts.map { ceil($0.size().width) }.max() ?? 0
        let width = lines.isEmpty ? glyphX + glyphWidth : textX + textWidth

        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            drawBattery(soc: soc)

            if let symbol {
                let s = symbol.size
                symbol.draw(in: NSRect(x: glyphX, y: (height - s.height) / 2, width: s.width, height: s.height))
            }

            // One line centered, or two lines filling the height.
            let total = texts.reduce(0) { $0 + $1.size().height } - (stacked ? 2 : 0)
            var y = (height - total) / 2
            for text in texts {
                text.draw(at: NSPoint(x: textX, y: y))
                y += text.size().height - 2
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = ([soc.map { "\($0)%" }] + lines).compactMap { $0 }.joined(separator: ", ")
        return image
    }

    private static func drawBattery(soc: Int?) {
        let body = NSRect(x: 0.5, y: 3, width: bodyWidth - 1, height: 12)

        // Outline and the nub on the right.
        NSColor.black.withAlphaComponent(0.45).setStroke()
        let outline = NSBezierPath(roundedRect: body, xRadius: 3.5, yRadius: 3.5)
        outline.lineWidth = 1
        outline.stroke()
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: NSRect(x: body.maxX + 1, y: 7, width: 1.5, height: 4),
                     xRadius: 0.75, yRadius: 0.75).fill()

        guard let soc else { return }

        // Charge level, faint so the number on top stays readable at any level.
        let inner = body.insetBy(dx: 1.5, dy: 1.5)
        let level = NSRect(x: inner.minX, y: inner.minY,
                           width: inner.width * CGFloat(min(max(soc, 0), 100)) / 100, height: inner.height)
        NSColor.black.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: level, xRadius: 2, yRadius: 2).fill()

        let text = "\(soc)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: soc >= 100 ? 9 : 10, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: body.midX - size.width / 2, y: body.midY - size.height / 2),
                  withAttributes: attributes)
    }

    /// "252 W": the number in bold, the unit smaller and fainter, so the figure stands out.
    private static func figure(_ string: String, size: CGFloat) -> NSAttributedString {
        let numberEnd = string.firstIndex { !($0.isNumber || $0 == "." || $0 == ",") } ?? string.endIndex
        let unit = string[numberEnd...].trimmingCharacters(in: .whitespaces)
        let result = NSMutableAttributedString(string: String(string[..<numberEnd]), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.black,
        ])
        if !unit.isEmpty {
            result.append(NSAttributedString(string: "\u{2009}" + unit, attributes: [
                .font: NSFont.systemFont(ofSize: size * 0.8, weight: .medium),
                .foregroundColor: NSColor.black.withAlphaComponent(0.6),
            ]))
        }
        return result
    }

    private static func glyphName(_ state: BatteryState) -> String? {
        switch state {
        case .charging: "bolt.fill"
        case .discharging: "arrow.down"
        case .onGrid: "powerplug.fill"
        case .idle: nil
        }
    }
}
