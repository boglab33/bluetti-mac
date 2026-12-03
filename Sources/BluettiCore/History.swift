// Power and battery history for the chart: every reading for the last hour,
// one-minute averages for the last 24 hours.

import Foundation

public struct HistoryPoint: Codable, Equatable, Sendable {
    public var t: Double // unix seconds
    public var input: Double
    public var output: Double
    public var soc: Double

    public init(t: Double, input: Double, output: Double, soc: Double) {
        self.t = t
        self.input = input
        self.output = output
        self.soc = soc
    }
}

public struct History: Codable, Sendable {
    public static let rawKeep: Double = 3600
    public static let minutesKeep: Double = 24 * 3600

    public var device = ""
    public private(set) var raw: [HistoryPoint] = []
    public private(set) var minutes: [HistoryPoint] = []
    private var bucket: Bucket?
    private var last: Double = 0

    private struct Bucket: Codable, Sendable {
        var minute: Double
        var n = 0
        var input = 0.0
        var output = 0.0
        var soc = 0.0

        var point: HistoryPoint {
            HistoryPoint(t: minute + 30, input: input / Double(n), output: output / Double(n), soc: soc)
        }
    }

    public init() {}

    /// A different station starts a fresh history.
    public mutating func setDevice(_ id: String) {
        if !id.isEmpty && !device.isEmpty && id != device { clear() }
        if !id.isEmpty { device = id }
    }

    public mutating func clear() {
        raw = []
        minutes = []
        bucket = nil
        last = 0
    }

    @discardableResult
    public mutating func add(t: Double, input: Double, output: Double, soc: Double) -> Bool {
        guard t > last else { return false }
        last = t
        raw.append(HistoryPoint(t: t, input: input, output: output, soc: soc))
        raw.removeAll { $0.t < t - Self.rawKeep }

        let minute = (t / 60).rounded(.down) * 60
        if let b = bucket, b.minute != minute { flush() }
        var b = bucket ?? Bucket(minute: minute)
        b.n += 1
        b.input += input
        b.output += output
        b.soc = soc
        bucket = b
        return true
    }

    private mutating func flush() {
        guard let b = bucket else { return }
        bucket = nil
        minutes.append(b.point)
        minutes.removeAll { $0.t < b.minute - Self.minutesKeep }
    }

    /// Points of the last `range` seconds, oldest first.
    public func points(range: Double, now: Double) -> [HistoryPoint] {
        let from = now - range
        if range <= Self.rawKeep { return raw.filter { $0.t >= from } }
        var pts = minutes.filter { $0.t >= from }
        if let b = bucket, b.n > 0 { pts.append(b.point) }
        return pts
    }

    /// Drops points that fell out of the kept windows (after loading from disk).
    public mutating func trim(now: Double) {
        raw.removeAll { $0.t < now - Self.rawKeep }
        minutes.removeAll { $0.t < now - Self.minutesKeep }
        last = raw.last?.t ?? 0
    }
}

/// Splits points into runs without gaps (the station was off or out of range).
public func historyRuns(_ pts: [HistoryPoint]) -> [[HistoryPoint]] {
    guard pts.count > 1 else { return pts.isEmpty ? [] : [pts] }
    let dts = zip(pts.dropFirst(), pts).map { $0.t - $1.t }.sorted()
    let gap = max(90, 3 * dts[dts.count / 2])
    var out: [[HistoryPoint]] = [[pts[0]]]
    for (prev, p) in zip(pts, pts.dropFirst()) {
        if p.t - prev.t > gap { out.append([]) }
        out[out.count - 1].append(p)
    }
    return out
}

/// A round axis maximum (W) above `v`.
public func niceMax(_ v: Double) -> Double {
    let m = max(v, 50) * 1.1
    let p = pow(10, (log10(m)).rounded(.down))
    for f in [1, 2, 2.5, 5, 10] where f * p >= m { return f * p }
    return 10 * p
}

/// Averages consecutive points so a chart draws at most about `maxPoints`.
public func downsample(_ pts: [HistoryPoint], maxPoints: Int) -> [HistoryPoint] {
    guard pts.count > maxPoints, maxPoints > 0 else { return pts }
    let size = Int((Double(pts.count) / Double(maxPoints)).rounded(.up))
    return stride(from: 0, to: pts.count, by: size).map { start in
        let chunk = pts[start..<min(start + size, pts.count)]
        let n = Double(chunk.count)
        return HistoryPoint(t: chunk.map(\.t).reduce(0, +) / n,
                            input: chunk.map(\.input).reduce(0, +) / n,
                            output: chunk.map(\.output).reduce(0, +) / n,
                            soc: chunk.last!.soc)
    }
}
