// History chart: input (green area), output (orange area) and battery level
// (blue line), for the last 15 min / 1 h / 24 h. Hover shows the values.

import BluettiCore
import Charts
import SwiftUI

private let ranges: [(Double, Int)] = [(15 * 60, 15), (3600, 60), (24 * 3600, 24 * 60)]

/// What the chart shows: the points inside the range ending at `end`.
struct ChartData: Equatable {
    var points: [HistoryPoint]
    var end: Double
    var range: Double
}

struct HistoryChartView: View {
    let data: ChartData
    @Binding var range: Double
    @State private var hover: HistoryPoint?

    private struct Run: Identifiable {
        let id: Int
        let points: [HistoryPoint]
    }

    var body: some View {
        let end = data.end
        let range = data.range
        let pts = data.points
        let maxW = niceMax(pts.map { max($0.input, $0.output) }.max() ?? 0)
        // Split at gaps first, then thin out each run for drawing.
        let runs = historyRuns(pts).enumerated().map { i, run in
            Run(id: i, points: downsample(run, maxPoints: max(2, 240 * run.count / max(pts.count, 1))))
        }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                legend("In", .flowGreen)
                legend("Out", .flowOrange)
                legend("Battery", .flowBlue)
                Spacer()
                Picker("Range", selection: $range) {
                    ForEach(ranges.indices, id: \.self) { i in Text(formatMinutes(ranges[i].1)).tag(ranges[i].0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 170)
            }

            ZStack {
                chart(runs: runs, maxW: maxW, from: end - range, to: end)
                if pts.isEmpty {
                    Text("Collecting data…").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 130)
        }
    }

    private func legend(_ title: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption)
        }
    }

    private func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

    /// Time axis marks on round local times (every 5 min / 15 min / 6 h),
    /// kept away from both edges so their labels are never cut off. Automatic
    /// marks put "14:13"-style labels anywhere, including at the very edge.
    private func timeTicks(from: Double, to: Double) -> [Date] {
        let range = to - from
        let step: Double = range <= 15 * 60 ? 5 * 60 : range <= 3600 ? 15 * 60 : 6 * 3600
        let offset = Double(TimeZone.current.secondsFromGMT(for: date(to)))
        let margin = range * 0.08
        var t = ((from + margin + offset) / step).rounded(.up) * step - offset
        var ticks: [Date] = []
        while t <= to - margin {
            ticks.append(date(t))
            t += step
        }
        return ticks
    }

    private func chart(runs: [Run], maxW: Double, from: Double, to: Double) -> some View {
        Chart {
            ForEach(runs) { run in
                ForEach(run.points, id: \.t) { p in
                    AreaMark(x: .value("Time", date(p.t)), y: .value("Power", p.input),
                             series: .value("Series", "in-\(run.id)"), stacking: .unstacked)
                        .foregroundStyle(Color.flowGreen.opacity(0.28))
                    LineMark(x: .value("Time", date(p.t)), y: .value("Power", p.input),
                             series: .value("Series", "in-line-\(run.id)"))
                        .foregroundStyle(Color.flowGreen)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                    AreaMark(x: .value("Time", date(p.t)), y: .value("Power", p.output),
                             series: .value("Series", "out-\(run.id)"), stacking: .unstacked)
                        .foregroundStyle(Color.flowOrange.opacity(0.2))
                    LineMark(x: .value("Time", date(p.t)), y: .value("Power", p.output),
                             series: .value("Series", "out-line-\(run.id)"))
                        .foregroundStyle(Color.flowOrange)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                    // battery level on the same axis: 100 % = top of the chart
                    LineMark(x: .value("Time", date(p.t)), y: .value("Power", p.soc / 100 * maxW),
                             series: .value("Series", "soc-\(run.id)"))
                        .foregroundStyle(Color.flowBlue)
                        .lineStyle(StrokeStyle(lineWidth: 1.4))
                }
            }
            if let hover {
                RuleMark(x: .value("Time", date(hover.t)))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: date(from)...date(to))
        .chartYScale(domain: 0...maxW)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, maxW / 2, maxW]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                AxisValueLabel {
                    if let w = value.as(Double.self), w > 0 { Text(formatPower(w)).font(.caption2) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: timeTicks(from: from, to: to)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                // Centered under its grid line, so the 8 % edge margin always fits it.
                AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plot = proxy.plotFrame else { return }
                            let x = location.x - geo[plot].origin.x
                            guard let at: Date = proxy.value(atX: x) else { return }
                            let t = at.timeIntervalSince1970
                            hover = runs.flatMap(\.points).min { abs($0.t - t) < abs($1.t - t) }
                        case .ended:
                            hover = nil
                        }
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            if let hover { tooltip(hover) }
        }
    }

    private func tooltip(_ p: HistoryPoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(date(p.t), format: .dateTime.hour().minute())
            Text("In \(formatPower(p.input))").foregroundStyle(Color.flowGreen)
            Text("Out \(formatPower(p.output))").foregroundStyle(Color.flowOrange)
            Text("Battery \(Int(p.soc.rounded()))%").foregroundStyle(Color.flowBlue)
        }
        .font(.caption.bold().monospacedDigit())
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(4)
        .allowsHitTesting(false)
    }
}
