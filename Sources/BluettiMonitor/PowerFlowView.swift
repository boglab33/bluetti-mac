// Power-flow diagram: solar/DC and grid inputs on top, the battery ring in the
// middle, DC/USB and AC outputs below. Dots run along the lines in the
// direction of the energy flow, faster with more power.

import BluettiCore
import SwiftUI

extension Color {
    static let flowGreen = Color(red: 0x33 / 255, green: 0xd1 / 255, blue: 0x7a / 255)
    static let flowOrange = Color(red: 0xff / 255, green: 0xa3 / 255, blue: 0x48 / 255)
    static let flowBlue = Color(red: 0x62 / 255, green: 0xa0 / 255, blue: 0xea / 255)
    static let flowRed = Color(red: 0xed / 255, green: 0x33 / 255, blue: 0x3b / 255)
}

private let nodeR: CGFloat = 21
private let ringR: CGFloat = 54
private let ringW: CGFloat = 9
private let dotSpacing: CGFloat = 16

/// Vertical, a rounded corner, then horizontal; sampled every point so dots
/// can be placed by distance along it.
private func elbow(from p0: CGPoint, to p1: CGPoint, radius: CGFloat) -> [CGPoint] {
    let sx: CGFloat = p1.x > p0.x ? 1 : -1, sy: CGFloat = p1.y > p0.y ? 1 : -1
    var pts: [CGPoint] = []
    var y = p0.y
    while sy * (p1.y - sy * radius - y) > 0 {
        pts.append(CGPoint(x: p0.x, y: y))
        y += sy
    }
    let c = CGPoint(x: p0.x + sx * radius, y: p1.y - sy * radius)
    let steps = Int((radius * .pi / 2).rounded(.up))
    for i in 0...steps {
        let t = Double(i) / Double(steps) * .pi / 2
        pts.append(CGPoint(x: c.x - sx * radius * cos(t), y: c.y + sy * radius * sin(t)))
    }
    var x = p0.x + sx * radius + sx
    while sx * (p1.x - x) >= 0 {
        pts.append(CGPoint(x: x, y: p1.y))
        x += sx
    }
    return pts
}

/// Points per second for the moving dots.
private func speed(_ watts: Double) -> Double {
    14 + 26 * log10(1 + watts / 5)
}

struct PowerFlowView: View {
    let reading: Reading?
    let stale: Bool
    /// False while the menu is closed: no frames are drawn for nobody.
    var animate = true

    private var moving: Bool {
        guard animate, let r = reading, !stale else { return false }
        if case .toFull = r.eta { return true }
        return [r.acIn, r.dcIn, r.acOut, r.dcOut].contains { ($0 ?? 0) > 0 }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { timeline in
            Canvas { context, size in
                draw(&context, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .frame(height: 222)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        guard let r = reading else { return String(localized: "No data") }
        return String(localized: "Battery \(Int(r.soc ?? 0)) percent. Solar \(formatPower(r.dcIn)), grid \(formatPower(r.acIn)), DC output \(formatPower(r.dcOut)), AC output \(formatPower(r.acOut)).")
    }

    /// "Grid · 229 V", or "Grid off" when the station measures no grid voltage.
    private func gridLabel(live: Bool) -> String {
        guard live, let v = reading?.gridVoltage else { return String(localized: "Grid") }
        return v < 1 ? String(localized: "Grid off") : String(localized: "Grid · \(formatVoltage(v))")
    }

    private struct Node {
        let value: Double?
        let label: String
        let symbol: String
        let center: CGPoint
        let input: Bool
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let live = !stale && reading != nil
        let w = size.width, h = size.height
        let cx = w / 2, cy = h / 2
        let m = nodeR + 6
        let join: CGFloat = 13 // lines enter the ring this far above / below its centre
        let ringOuter = ringR + ringW / 2
        let ringGap = sqrt(ringOuter * ringOuter - join * join) + 5
        let fg = Color.primary

        let nodes = [
            Node(value: reading?.dcIn, label: String(localized: "Solar / DC"), symbol: "sun.max.fill", center: CGPoint(x: m, y: m), input: true),
            Node(value: reading?.acIn, label: gridLabel(live: live), symbol: "powerplug.fill", center: CGPoint(x: w - m, y: m), input: true),
            Node(value: reading?.dcOut, label: String(localized: "DC / USB"), symbol: "cable.connector", center: CGPoint(x: m, y: h - m), input: false),
            Node(value: reading?.acOut, label: String(localized: "AC"), symbol: "poweroutlet.type.f.fill", center: CGPoint(x: w - m, y: h - m), input: false),
        ]

        for n in nodes {
            let top = n.center.y < cy, left = n.center.x < cx
            let value = n.value ?? 0
            let active = live && value > 0
            let color: Color = n.input ? .flowGreen : .flowOrange
            let path = elbow(from: CGPoint(x: n.center.x, y: n.center.y + (top ? nodeR + 3 : -nodeR - 3)),
                             to: CGPoint(x: cx + (left ? -ringGap : ringGap), y: cy + (top ? -join : join)),
                             radius: 16)

            // line
            var line = Path()
            line.addLines(path)
            context.stroke(line, with: .color(active ? color.opacity(0.3) : fg.opacity(0.1)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))

            // moving dots: into the ring for inputs, out of it for outputs
            if active {
                let len = CGFloat(path.count - 1)
                var d = CGFloat((time * speed(value)).truncatingRemainder(dividingBy: Double(dotSpacing)))
                while d < len {
                    let along = n.input ? d : len - d
                    let p = path[Int(along.rounded())]
                    let alpha = min(1, d / 8, (len - d) / 8)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 2.6, y: p.y - 2.6, width: 5.2, height: 5.2)),
                                 with: .color(color.opacity(alpha)))
                    d += dotSpacing
                }
            }

            // node: halo, disc, icon
            let disc = CGRect(x: n.center.x - nodeR, y: n.center.y - nodeR, width: 2 * nodeR, height: 2 * nodeR)
            if active {
                context.fill(Path(ellipseIn: disc.insetBy(dx: -4, dy: -4)), with: .color(color.opacity(0.22)))
            }
            context.fill(Path(ellipseIn: disc), with: .color(active ? color : fg.opacity(0.1)))
            var icon = context.resolve(Image(systemName: n.symbol))
            icon.shading = .color(active ? .white : fg.opacity(0.55))
            let iconSize = icon.size
            let scale = min(18 / max(iconSize.width, 1), 18 / max(iconSize.height, 1))
            let iw = iconSize.width * scale, ih = iconSize.height * scale
            context.draw(icon, in: CGRect(x: n.center.x - iw / 2, y: n.center.y - ih / 2, width: iw, height: ih))

            // value and caption beside the node
            let tx = left ? n.center.x + nodeR + 9 : n.center.x - nodeR - 9
            let valueText = Text(n.value == nil ? "—" : formatPower(n.value))
                .font(.system(size: 17, weight: .bold)).monospacedDigit()
                .foregroundColor(fg.opacity(live ? 1 : 0.5))
            context.draw(valueText, at: CGPoint(x: tx, y: n.center.y - 1), anchor: left ? .bottomLeading : .bottomTrailing)
            let caption = Text(n.label).font(.system(size: 11)).foregroundColor(fg.opacity(0.6))
            context.draw(caption, at: CGPoint(x: tx, y: n.center.y + 1), anchor: left ? .topLeading : .topTrailing)
        }

        drawBattery(&context, center: CGPoint(x: cx, y: cy), live: live, time: time)
    }

    private func drawBattery(_ context: inout GraphicsContext, center: CGPoint, live: Bool, time: Double) {
        let fg = Color.primary
        let start = Angle.degrees(135), sweep = 270.0 // gap at the bottom
        let soc = reading?.soc.map { min(100, max(0, $0)) }
        let color: Color = soc == nil || soc! >= 30 ? .flowGreen : soc! >= 15 ? .flowOrange : .flowRed
        let style = StrokeStyle(lineWidth: ringW, lineCap: .round)

        func arc(_ from: Angle, _ to: Angle) -> Path {
            var p = Path()
            p.addArc(center: center, radius: ringR, startAngle: from, endAngle: to, clockwise: false)
            return p
        }
        context.stroke(arc(start, .degrees(start.degrees + sweep)), with: .color(fg.opacity(0.1)), style: style)

        if let soc, soc > 0 {
            let end = Angle.degrees(start.degrees + sweep * soc / 100)
            context.stroke(arc(start, end), with: .color(color.opacity(live ? 1 : 0.45)), style: style)
            // charging: a light sweeps along the filled part
            if live, case .toFull = reading?.eta {
                let p = time.truncatingRemainder(dividingBy: 2.2) / 2.2
                let at = start.degrees + (end.degrees - start.degrees) * p
                let from = Angle.degrees(max(start.degrees, at - 10)), to = Angle.degrees(min(end.degrees, at + 10))
                context.stroke(arc(from, to), with: .color(.white.opacity(0.55 * sin(p * .pi))), style: style)
            }
        }

        // percentage, and the estimate under it
        var eta: (String, String)?
        if live, let e = reading?.eta {
            switch e {
            case .charged: eta = (String(localized: "Full"), "")
            case .toFull(let min): eta = (formatMinutes(min), String(localized: "to full"))
            case .toEmpty(let min): eta = (formatMinutes(min), String(localized: "left"))
            }
        }
        let big = Text(soc.map { "\(Int($0.rounded()))" } ?? "—").font(.system(size: 34, weight: .bold))
        let percent = Text(soc == nil ? "" : "%").font(.system(size: 15, weight: .bold))
        let label = (big + percent).monospacedDigit().foregroundColor(fg.opacity(live ? 1 : 0.5))
        context.draw(label, at: CGPoint(x: center.x, y: eta == nil ? center.y + 2 : center.y - 8), anchor: .center)
        if let eta {
            context.draw(Text(eta.0).font(.system(size: 11, weight: .bold)).foregroundColor(fg.opacity(0.85)),
                         at: CGPoint(x: center.x, y: center.y + 15), anchor: .top)
            if !eta.1.isEmpty {
                context.draw(Text(eta.1).font(.system(size: 10)).foregroundColor(fg.opacity(0.6)),
                             at: CGPoint(x: center.x, y: center.y + 29), anchor: .top)
            }
        }
    }
}
