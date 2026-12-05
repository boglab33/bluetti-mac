// The outage schedule in the menu: a 24-hour ring (midnight at the top, one
// segment per half hour) for today or tomorrow, and what it means for the battery.

import BluettiCore
import SwiftUI

/// Everything the schedule card shows; part of the menu snapshot.
struct OutageInfo: Equatable {
    var title: String
    var text: String
    var detail: String?
    var verdict: OutageVerdict?
    /// Half-hour slots of the chosen queue; nil when that day is not published.
    var today: [Slot]?
    var tomorrow: [Slot]?
    /// Midnight today, Kyiv time.
    var dayStart: Date
    var now: Date
    /// Set when the operator has switched to emergency outages: the schedule does not apply.
    var emergency: String?
}

extension OutageVerdict {
    var nsColor: NSColor {
        switch self {
        case .enough: return .systemGreen
        case .tight: return .systemYellow
        case .short: return .systemRed
        }
    }
}

/// How the card draws the day: a 24-hour ring, or strips for today and tomorrow.
enum ScheduleStyle: String {
    case ring, strips
}

struct ScheduleCard: View {
    let info: OutageInfo
    @State private var showTomorrow = false
    @AppStorage("scheduleStyle") private var style = ScheduleStyle.ring

    private var slots: [Slot]? { showTomorrow ? info.tomorrow : info.today }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(info.title).font(.headline)
                Spacer()
                // The strips show both days; tapping one picks the day listed below.
                if style == .ring {
                    Picker("Day", selection: $showTomorrow) {
                        Text("Today").tag(false)
                        Text("Tomorrow").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                Picker("View", selection: $style) {
                    Image(systemName: "clock").help("24-hour ring").tag(ScheduleStyle.ring)
                    Image(systemName: "rectangle.split.3x1").help("Strips for today and tomorrow").tag(ScheduleStyle.strips)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            switch style {
            case .ring:
                ScheduleRing(slots: slots, nowSlot: showTomorrow ? nil : nowSlot, emergency: info.emergency != nil,
                             center: ringCenter)
                    .frame(width: 210, height: 210)
                    .frame(maxWidth: .infinity)
            case .strips:
                ScheduleStrips(today: info.today, tomorrow: info.tomorrow, nowSlot: nowSlot,
                               emergency: info.emergency != nil, showTomorrow: $showTomorrow)
            }
            if let emergency = info.emergency {
                Label("Emergency outages", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.flowRed)
                    .font(.callout.weight(.semibold))
                Text(emergency).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let verdict = info.verdict {
                        Circle().fill(Color(nsColor: verdict.nsColor)).frame(width: 9, height: 9)
                    }
                    Text(info.text).font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail = info.detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack {
                Text(showTomorrow ? "Tomorrow" : "Today").foregroundStyle(.secondary)
                Spacer()
                Text(summary).foregroundStyle(.secondary)
            }
            .font(.caption)
            ForEach(Array(dayPeriods.enumerated()), id: \.offset) { _, p in
                HStack {
                    Image(systemName: "bolt.slash.fill").foregroundStyle(.secondary).font(.caption)
                    Text(p.end > p.start ? "\(clock(p.start))–\(clock(p.end))" : clock(p.start))
                        .monospacedDigit()
                    Spacer()
                    if p.latestEnd > p.end {
                        Text("back by \(clock(p.latestEnd))").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .font(.callout)
                .opacity(!showTomorrow && p.latestEnd <= info.now ? 0.45 : 1)
            }
        }
    }

    /// The ring's centre: for today, how long until the power changes; for tomorrow, the day's total.
    private var ringCenter: RingCenter {
        if info.emergency != nil {
            return RingCenter(symbol: "exclamationmark.triangle.fill", tint: .flowRed, value: String(localized: "Emergency"),
                              caption: String(localized: "the schedule may not apply"))
        }
        guard let slots else {
            return RingCenter(symbol: "calendar", tint: .secondary, value: showTomorrow ? String(localized: "Tomorrow") : String(localized: "Today"),
                              caption: String(localized: "not published yet"))
        }
        if showTomorrow {
            let off = slots.filter { $0 != .on }.count * 30
            return RingCenter(symbol: "calendar", tint: .secondary, value: off == 0 ? String(localized: "No outages") : formatMinutes(off),
                              caption: off == 0 ? String(localized: "planned tomorrow") : String(localized: "without power tomorrow"))
        }
        let all = slots + (info.tomorrow ?? [])
        let i = Int(nowSlot)
        guard i >= 0, i < all.count else { return RingCenter(symbol: "calendar", tint: .secondary, value: String(localized: "Today"), caption: "") }
        let on = all[i] == .on
        // Power: until the first slot that may be off. Outage: until power is surely back.
        let next = all.indices.first { $0 > i && (on ? all[$0] != .on : all[$0] == .on) }
        let symbol = on ? "bolt.fill" : "bolt.slash.fill"
        let tint: Color = on ? .flowGreen : .secondary
        guard let next else {
            return RingCenter(symbol: symbol, tint: tint, value: on ? String(localized: "Power on") : String(localized: "Power off"),
                              caption: on ? String(localized: "no more outages planned") : String(localized: "until the end of the schedule"))
        }
        let minutes = Int(((Double(next) - nowSlot) * 30).rounded())
        return RingCenter(symbol: symbol, tint: tint, value: formatMinutes(minutes),
                          caption: on ? String(localized: "until the outage") : String(localized: "until power is back"))
    }

    private var shownDay: Date {
        showTomorrow ? kyivCalendar.date(byAdding: .day, value: 1, to: info.dayStart) ?? info.dayStart : info.dayStart
    }

    /// Outages of the shown day (one that runs on past midnight ends at 24:00 here).
    private var dayPeriods: [OffPeriod] {
        guard let slots, slots.count == 48 else { return [] }
        return offPeriods([DaySchedule(day: shownDay, queues: ["q": slots])], queue: "q")
    }

    private func clock(_ d: Date) -> String {
        // the end of the day reads better as 24:00 than 00:00
        if d >= shownDay.addingTimeInterval(23.9 * 3600), !kyivCalendar.isDate(d, inSameDayAs: shownDay) { return "24:00" }
        let f = DateFormatter()
        f.timeZone = kyivTimeZone
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    private var nowSlot: Double {
        info.now.timeIntervalSince(info.dayStart) / 1800
    }

    private var summary: String {
        guard let slots else {
            return showTomorrow ? String(localized: "Tomorrow's schedule is not published yet") : String(localized: "No schedule for today")
        }
        let off = slots.filter { $0 == .off }.count * 30
        let maybe = slots.filter { $0 == .maybe }.count * 30
        if off + maybe == 0 { return String(localized: "No outages planned") }
        return maybe > 0 ? String(localized: "Off \(formatMinutes(off)), up to \(formatMinutes(off + maybe))")
                         : String(localized: "Off \(formatMinutes(off))")
    }
}

struct RingCenter: Equatable {
    var symbol: String
    var tint: Color
    var value: String
    var caption: String
}

private extension Slot {
    func color(emergency: Bool) -> Color {
        if emergency { return Color.flowRed.opacity(0.45) }
        switch self {
        case .on: return .flowGreen
        case .off: return Color.primary.opacity(0.5)
        case .maybe: return .flowOrange
        }
    }
}

/// Stretches of equal slots, split at "now" so the past part can be dimmed:
/// (from, to) in slot units, the slot, and whether it is past.
private func runs(_ slots: [Slot]?, now: Double?) -> [(from: Double, to: Double, slot: Slot?, past: Bool)] {
    var cuts: [Double] = [0, 48]
    for i in 1..<48 where slots?[i] != slots?[i - 1] { cuts.append(Double(i)) }
    if let now, now > 0, now < 48 { cuts.append(now) }
    cuts = Array(Set(cuts)).sorted()
    return zip(cuts, cuts.dropFirst()).map { a, b in
        (a, b, slots?[min(47, Int(a))], now.map { b <= $0 } ?? false)
    }
}

/// The day clockwise from midnight at the top: green with power, dark without,
/// orange for the half hours that may go either way.
struct ScheduleRing: View {
    let slots: [Slot]?
    /// Position of "now" in slots (0..<48), nil for another day.
    let nowSlot: Double?
    let emergency: Bool
    let center: RingCenter

    var body: some View {
        ZStack {
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let width: CGFloat = 18
                let r = min(size.width, size.height) / 2 - width / 2 - 2
                let step = 360.0 / 48

                // One block per state, with a gap where the state changes.
                for run in runs(slots, now: nowSlot) {
                    var color = run.slot?.color(emergency: emergency) ?? Color.primary.opacity(0.08)
                    if run.past { color = color.opacity(0.35) }
                    let gapBefore = run.from > 0 && slots?[Int(run.from) - 1] != run.slot && run.from == run.from.rounded() ? 1.0 : 0
                    let gapAfter = run.to < 48 && slots?[min(47, Int(run.to))] != run.slot && run.to == run.to.rounded() ? 1.0 : 0
                    let start = -90 + run.from * step + gapBefore
                    let end = -90 + run.to * step - gapAfter
                    // A sliver shorter than its gaps (a few minutes left before a change) would
                    // otherwise be drawn the long way round, over the whole ring.
                    guard end > start else { continue }
                    var arc = Path()
                    arc.addArc(center: c, radius: r, startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
                    context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: width))
                }

                // hour ticks inside the ring, longer every 6 hours, with labels
                let inner = r - width / 2 - 3
                for h in 0..<24 {
                    let a = (-90 + Double(h) * 15) * .pi / 180
                    let long = h % 6 == 0
                    let len: CGFloat = long ? 5 : 2.5
                    var tick = Path()
                    tick.move(to: CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a)))
                    tick.addLine(to: CGPoint(x: c.x + (inner - len) * cos(a), y: c.y + (inner - len) * sin(a)))
                    context.stroke(tick, with: .color(.primary.opacity(long ? 0.45 : 0.25)), lineWidth: long ? 1.2 : 1)
                    if long {
                        let p = CGPoint(x: c.x + (inner - 13) * cos(a), y: c.y + (inner - 13) * sin(a))
                        context.draw(Text(String(format: "%02d", h)).font(.system(size: 9, weight: .medium))
                            .foregroundColor(.primary.opacity(0.45)), at: p, anchor: .center)
                    }
                }

                // now: a hand across the ring
                if let nowSlot, nowSlot >= 0, nowSlot < 48 {
                    let a = (-90 + nowSlot * step) * .pi / 180
                    var hand = Path()
                    hand.move(to: CGPoint(x: c.x + (r - width / 2 - 4) * cos(a), y: c.y + (r - width / 2 - 4) * sin(a)))
                    hand.addLine(to: CGPoint(x: c.x + (r + width / 2 + 2) * cos(a), y: c.y + (r + width / 2 + 2) * sin(a)))
                    context.stroke(hand, with: .color(.flowBlue), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
            VStack(spacing: 2) {
                Image(systemName: center.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(center.tint)
                Text(center.value).font(.system(size: 19, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(center.caption).font(.system(size: 10)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(width: 118)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Today and tomorrow as two strips of half hours, like the operators' tables.
struct ScheduleStrips: View {
    let today: [Slot]?
    let tomorrow: [Slot]?
    let nowSlot: Double
    let emergency: Bool
    @Binding var showTomorrow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Today", today, now: nowSlot, selected: !showTomorrow) { showTomorrow = false }
            VStack(alignment: .leading, spacing: 3) {
                row("Tomorrow", tomorrow, now: nil, selected: showTomorrow) { showTomorrow = true }
                // hour axis
                GeometryReader { g in
                    ForEach([0, 3, 6, 9, 12, 15, 18, 21, 24], id: \.self) { h in
                        Text(String(format: "%02d", h))
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                            .position(x: min(max(CGFloat(h) / 24 * g.size.width, 7), g.size.width - 7), y: 6)
                    }
                }
                .frame(height: 12)
            }
            HStack(spacing: 14) {
                legend(.flowGreen, "Power on")
                legend(Color.primary.opacity(0.5), "Outage")
                legend(.flowOrange, "Maybe")
            }
        }
        .padding(.vertical, 2)
    }

    private func row(_ label: LocalizedStringKey, _ slots: [Slot]?, now: Double?, selected: Bool, select: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer()
                Text(total(slots)).font(.caption).foregroundStyle(.secondary)
            }
            Canvas { context, size in
                let cell = size.width / 48
                let bar = CGRect(x: 0, y: 5, width: size.width, height: size.height - 10)
                let shape = Path(roundedRect: bar, cornerRadius: 6)
                context.drawLayer { layer in
                    layer.clip(to: shape)
                    guard let slots else {
                        layer.fill(shape, with: .color(.primary.opacity(0.07)))
                        layer.draw(Text("Not published yet").font(.system(size: 11)).foregroundColor(.secondary),
                                   at: CGPoint(x: bar.midX, y: bar.midY))
                        return
                    }
                    for run in runs(slots, now: now) {
                        var color = run.slot?.color(emergency: emergency) ?? Color.primary.opacity(0.08)
                        if run.past { color = color.opacity(0.35) }
                        layer.fill(Path(CGRect(x: CGFloat(run.from) * cell, y: bar.minY,
                                               width: CGFloat(run.to - run.from) * cell, height: bar.height)),
                                   with: .color(color))
                    }
                    // gaps where the state changes, and faint lines every 3 hours
                    layer.blendMode = .destinationOut
                    for i in 1..<48 {
                        let change = slots[i] != slots[i - 1]
                        guard change || i % 6 == 0 else { continue }
                        layer.fill(Path(CGRect(x: CGFloat(i) * cell - (change ? 1 : 0.5), y: bar.minY,
                                               width: change ? 2 : 1, height: bar.height)),
                                   with: .color(.black.opacity(change ? 1 : 0.35)))
                    }
                }
                if let now, now >= 0, now < 48 {
                    // a hand across the strip, sticking out above and below
                    let x = CGFloat(now) * cell
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 1.5))
                    line.addLine(to: CGPoint(x: x, y: size.height - 1.5))
                    context.stroke(line, with: .color(.flowBlue), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
            .frame(height: 38)
            .opacity(selected ? 1 : 0.85)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }

    private func total(_ slots: [Slot]?) -> String {
        guard let slots else { return "" }
        let off = slots.filter { $0 == .off }.count * 30
        let maybe = slots.filter { $0 == .maybe }.count * 30
        if off + maybe == 0 { return String(localized: "no outages") }
        return maybe > 0 ? String(localized: "off \(formatMinutes(off))–\(formatMinutes(off + maybe))")
                         : String(localized: "off \(formatMinutes(off))")
    }

    private func legend(_ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 12, height: 12)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}
