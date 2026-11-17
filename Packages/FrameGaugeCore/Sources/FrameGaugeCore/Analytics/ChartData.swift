import Foundation

// MARK: - Chart axis

public enum ChartAxisMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case frameSequence
    case relativeTime

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .frameSequence: "帧序号"
        case .relativeTime: "重建相对时间"
        }
    }

    public var explanation: String {
        switch self {
        case .frameSequence: "X 轴使用 HUD 真实帧编号；缺口保持原样，不做插值。"
        case .relativeTime: "X 轴由逐帧 Present Interval 累加重建，不是每帧绝对上屏时间；缺口不计时。"
        }
    }
}

// MARK: - Frame chart data

public struct FrameChartPoint: Sendable, Identifiable, Hashable {
    public let frameIndex: Int
    public let sequence: Int64
    public let x: Double
    public let relativeSeconds: Double?
    public let intervalMS: Double
    public let gpuTimeMS: Double?
    public let segmentID: UUID?
    public let batchTime: Date
    public let isLongFrame: Bool

    public var id: Int { frameIndex }
    public var fps: Double { intervalMS > 0 ? 1000 / intervalMS : .nan }

    public init(frameIndex: Int, sequence: Int64, x: Double, relativeSeconds: Double?, intervalMS: Double,
                gpuTimeMS: Double?, segmentID: UUID?, batchTime: Date, isLongFrame: Bool) {
        self.frameIndex = frameIndex; self.sequence = sequence; self.x = x
        self.relativeSeconds = relativeSeconds; self.intervalMS = intervalMS; self.gpuTimeMS = gpuTimeMS
        self.segmentID = segmentID; self.batchTime = batchTime; self.isLongFrame = isLongFrame
    }
}

public struct FrameChartRun: Sendable, Identifiable {
    public let index: Int
    public let segmentID: UUID?
    public let points: [FrameChartPoint]
    public var id: Int { index }
}

public struct FrameChartGap: Sendable, Identifiable {
    public let id: Int
    public let frameIndex: Int
    public let x: Double
    public let reason: String
}

public struct FrameChartSeries: Sendable {
    public let sessionID: UUID
    public let scope: StatisticsScope
    public let axisMode: ChartAxisMode
    public let runs: [FrameChartRun]
    public let gaps: [FrameChartGap]
    public let rawFrameCount: Int
    public let plottedPointCount: Int
    public let excludedFrameCount: Int
    public let longFrameThresholdMS: Double
    public let peakIntervalMS: Double?
    public let sourceNote: String

    public var isEmpty: Bool { runs.allSatisfy { $0.points.isEmpty } }
    public var totalPlotPoints: Int { runs.reduce(0) { $0 + $1.points.count } }
}

public struct FrameChartRange: Sendable, Hashable {
    public let startFrameIndex: Int
    public let endFrameIndex: Int
    public let segmentID: UUID?
    public let valid: Bool

    public init(startFrameIndex: Int, endFrameIndex: Int, segmentID: UUID?, valid: Bool = true) {
        self.startFrameIndex = startFrameIndex; self.endFrameIndex = endFrameIndex
        self.segmentID = segmentID; self.valid = valid
    }
}

/// Builds decimated, gap-aware chart data. It never averages frames: each
/// plotted point is a real frame, and gaps are carried as explicit breaks.
public struct FrameChartBuilder {
    private struct Bucket {
        var first: FrameChartPoint?
        var last: FrameChartPoint?
        var minimum: FrameChartPoint?
        var maximum: FrameChartPoint?
        var longest: [FrameChartPoint] = []
    }

    private struct RunState {
        var segmentID: UUID?
        var buckets: [Int: Bucket]
        var startFrameIndex: Int
        var endFrameIndex: Int
    }

    private let sessionID: UUID
    private let scope: StatisticsScope
    private let axisMode: ChartAxisMode
    private let maxPoints: Int
    private let longThresholdMS: Double
    private let bucketSize: Int
    private let ranges: [FrameChartRange]

    private var measuredSeconds: Double = 0
    private var current: RunState?
    private var runs: [RunState] = []
    private var gaps: [FrameChartGap] = []
    private var previousFrame: (index: Int, sequence: Int64, segmentID: UUID?)?
    private var excluded = 0
    private var peak: Double?
    private var processed = 0
    private var globalLongest: [FrameChartPoint] = []
    private var gapIndex = 0
    private var runIndex = 0

    public init(sessionID: UUID, scope: StatisticsScope, axisMode: ChartAxisMode,
                maxPoints: Int = 1600, longThresholdMS: Double = 33.33,
                expectedFrames: Int, ranges: [FrameChartRange]) {
        self.sessionID = sessionID
        self.scope = scope
        self.axisMode = axisMode
        self.maxPoints = max(64, maxPoints)
        self.longThresholdMS = longThresholdMS > 0 ? longThresholdMS : 33.33
        self.bucketSize = max(1, Int(ceil(Double(max(1, expectedFrames)) / (Double(max(64, maxPoints)) / 7.0))))
        self.ranges = ranges
    }

    private func range(for frameIndex: Int) -> FrameChartRange? {
        // Segment counts are small and indexes are sorted; a linear scan is
        // cheap relative to SQLite decoding and keeps the builder simple.
        for range in ranges where frameIndex >= range.startFrameIndex && frameIndex <= range.endFrameIndex {
            return range
        }
        return nil
    }

    public mutating func add(_ frame: FrameSample, frameIndex: Int) {
        processed += 1
        let matched = range(for: frameIndex)
        guard let matched, matched.valid else {
            excluded += 1
            breakRun(reason: "不属于所选可信区间")
            return
        }
        guard frame.validity == .valid,
              let interval = frame.presentIntervalMS, interval.isFinite, interval > 0 else {
            excluded += 1
            breakRun(reason: frame.reason ?? "无效帧")
            return
        }
        if axisMode == .relativeTime {
            measuredSeconds += interval / 1000
        }
        let x: Double = axisMode == .frameSequence ? Double(frame.sequence) : measuredSeconds
        let point = FrameChartPoint(
            frameIndex: frameIndex, sequence: frame.sequence, x: x,
            relativeSeconds: axisMode == .relativeTime ? measuredSeconds : nil,
            intervalMS: interval, gpuTimeMS: (frame.gpuTimeMS?.isFinite ?? false) ? frame.gpuTimeMS : nil,
            segmentID: matched.segmentID, batchTime: frame.logBatchTime,
            isLongFrame: interval > longThresholdMS)
        if peak == nil || interval > (peak ?? 0) { peak = interval }
        if globalLongest.count < 32 {
            globalLongest.append(point)
            globalLongest.sort { $0.intervalMS > $1.intervalMS }
        } else if interval > (globalLongest.last?.intervalMS ?? 0) {
            globalLongest.append(point)
            globalLongest.sort { $0.intervalMS > $1.intervalMS }
            globalLongest.removeLast()
        }

        if let previousFrame {
            let sameSegment = previousFrame.segmentID == matched.segmentID
            let contiguous = sameSegment && frame.sequence == previousFrame.sequence + 1
            if !contiguous {
                breakRun(reason: previousFrame.segmentID != matched.segmentID
                         ? "可信分段边界" : "帧号缺口（\(previousFrame.sequence + 1)–\(frame.sequence - 1) 缺失）")
            }
        }
        previousFrame = (frameIndex, frame.sequence, matched.segmentID)
        append(point)
    }

    private mutating func append(_ point: FrameChartPoint) {
        if current == nil {
            current = RunState(segmentID: point.segmentID, buckets: [:], startFrameIndex: point.frameIndex, endFrameIndex: point.frameIndex)
        }
        current!.endFrameIndex = point.frameIndex
        let key = point.frameIndex / bucketSize
        var bucket = current!.buckets[key] ?? Bucket()
        if bucket.first == nil { bucket.first = point }
        bucket.last = point
        if bucket.minimum == nil || point.intervalMS < bucket.minimum!.intervalMS { bucket.minimum = point }
        if bucket.maximum == nil || point.intervalMS > bucket.maximum!.intervalMS { bucket.maximum = point }
        if point.isLongFrame, bucket.longest.count < 3 {
            bucket.longest.append(point)
            bucket.longest.sort { $0.intervalMS > $1.intervalMS }
        }
        current!.buckets[key] = bucket
    }

    private mutating func breakRun(reason: String) {
        guard let current, !current.buckets.isEmpty else {
            self.current = nil
            previousFrame = nil
            return
        }
        let lastX = current.buckets.values.compactMap { $0.last?.x }.max() ?? 0
        gaps.append(FrameChartGap(id: gapIndex, frameIndex: current.endFrameIndex, x: lastX,
                                  reason: reason))
        gapIndex += 1
        runs.append(current)
        self.current = nil
        previousFrame = nil
    }

    public mutating func finish() -> FrameChartSeries {
        breakRun(reason: "数据结束")
        var output: [FrameChartRun] = []
        for run in runs {
            var points: [FrameChartPoint] = []
            for bucket in run.buckets.values {
                var merged: [Int: FrameChartPoint] = [:]
                for point in [bucket.first, bucket.last, bucket.minimum, bucket.maximum].compactMap({ $0 }) {
                    merged[point.frameIndex] = point
                }
                for point in bucket.longest { merged[point.frameIndex] = point }
                points.append(contentsOf: merged.values)
            }
            points.sort { $0.frameIndex < $1.frameIndex }
            let distinct = Dictionary(points.map { ($0.frameIndex, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = distinct.values.sorted { $0.frameIndex < $1.frameIndex }
            output.append(FrameChartRun(index: runIndex, segmentID: run.segmentID, points: ordered))
            runIndex += 1
        }
        // Merge in the globally longest frames so a peak cannot disappear when
        // two peaks land in the same bucket. They stay attached to their run.
        for peakPoint in globalLongest where peakPoint.isLongFrame {
            guard let index = output.firstIndex(where: { run in
                guard let first = run.points.first, let last = run.points.last else { return false }
                return peakPoint.frameIndex >= first.frameIndex && peakPoint.frameIndex <= last.frameIndex
            }) else { continue }
            if !output[index].points.contains(where: { $0.frameIndex == peakPoint.frameIndex }) {
                var points = output[index].points
                points.append(peakPoint)
                points.sort { $0.frameIndex < $1.frameIndex }
                output[index] = FrameChartRun(index: output[index].index, segmentID: output[index].segmentID, points: points)
            }
        }
        return FrameChartSeries(sessionID: sessionID, scope: scope, axisMode: axisMode, runs: output,
                                gaps: gaps, rawFrameCount: processed, plottedPointCount: output.reduce(0) { $0 + $1.points.count },
                                excludedFrameCount: excluded, longFrameThresholdMS: longThresholdMS,
                                peakIntervalMS: peak,
                                sourceNote: axisMode == .frameSequence
                                    ? "帧序号来自 HUD 帧编号；不连续区间已断开。"
                                    : "相对时间由可信帧 Present Interval 累加；缺口未计时，且不代表真实墙钟时间。")
    }
}

// MARK: - Hardware metric chart data

public struct MetricChartPoint: Sendable, Identifiable, Hashable {
    public let id: String
    public let metric: MetricID
    public let source: String
    public let scope: String
    public let date: Date
    public let value: Double
    public let validity: SampleValidity
    public let unit: String
    public let isBreak: Bool

    public init(id: String, metric: MetricID, source: String, scope: String, date: Date,
                value: Double, validity: SampleValidity, unit: String, isBreak: Bool) {
        self.id = id; self.metric = metric; self.source = source; self.scope = scope
        self.date = date; self.value = value; self.validity = validity; self.unit = unit; self.isBreak = isBreak
    }
}

public struct MetricChartSeries: Sendable, Identifiable {
    public let id: String
    public let metric: MetricID
    public let source: String
    public let scope: String
    public let unit: String
    public let runs: [[MetricChartPoint]]
    public let invalidSampleCount: Int
    public let rawSampleCount: Int

    public var isEmpty: Bool { runs.allSatisfy(\.isEmpty) }
    public var displayName: String { "\(metric.title) · \(scope)" }
    public var sourceLabel: String { source }
}

public enum MetricChartCategory: String, CaseIterable, Sendable, Identifiable {
    case cpu
    case gpu
    case power
    case memory
    case disk
    case network
    case battery

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .power: "功率与温度"
        case .memory: "内存"
        case .disk: "磁盘"
        case .network: "网络"
        case .battery: "电池"
        }
    }
    public var unitHint: String {
        switch self {
        case .cpu, .gpu: "占用率 %（不同单位不共轴）"
        case .power: "W 与 °C 分图"
        case .memory: "字节与压力分级"
        case .disk, .network: "B/s"
        case .battery: "% · W · mV"
        }
    }
}

public enum MetricChartBuilder {
    private struct SeriesKey: Hashable {
        let metric: MetricID
        let source: String
        let scope: String
    }

    /// Groups samples by metric/source/scope, splits runs at invalid samples
    /// and at real time gaps, then min/max-decimates each series.
    public static func build(samples: [MetricSample], maxPointsPerSeries: Int = 1200) -> [MetricChartSeries] {
        let groups = Dictionary(grouping: samples, by: {
            SeriesKey(metric: $0.metric, source: $0.source, scope: $0.scope)
        })
        var result: [MetricChartSeries] = []
        for (key, group) in groups {
            let ordered = group.sorted { $0.wallTime < $1.wallTime }
            let validDates = ordered.filter { $0.validity == .valid && ($0.value?.isFinite ?? false) }.map(\.wallTime)
            let median = medianInterval(validDates)
            let gapThreshold = max(2.0, median * 4)
            var runs: [[MetricChartPoint]] = []
            var current: [MetricChartPoint] = []
            var invalidCount = 0
            var lastValidDate: Date?
            for sample in ordered {
                let isBreak = sample.validity != .valid || !(sample.value?.isFinite ?? false)
                if isBreak {
                    invalidCount += 1
                    if !current.isEmpty {
                        runs.append(current); current = []
                    }
                    lastValidDate = nil
                    continue
                }
                if let lastValidDate, sample.wallTime.timeIntervalSince(lastValidDate) > gapThreshold {
                    if !current.isEmpty { runs.append(current); current = [] }
                }
                let point = MetricChartPoint(
                    id: sample.id.uuidString, metric: sample.metric, source: sample.source,
                    scope: sample.scope, date: sample.wallTime, value: sample.value ?? 0,
                    validity: sample.validity, unit: sample.unit, isBreak: false)
                current.append(point)
                lastValidDate = sample.wallTime
            }
            if !current.isEmpty { runs.append(current) }
            let decimated = runs.map { decimate($0, maxPoints: maxPointsPerSeries) }.filter { !$0.isEmpty }
            result.append(MetricChartSeries(id: "\(key.metric.rawValue)|\(key.source)|\(key.scope)",
                                             metric: key.metric, source: key.source, scope: key.scope,
                                             unit: ordered.first?.unit ?? key.metric.unit,
                                             runs: decimated, invalidSampleCount: invalidCount,
                                             rawSampleCount: ordered.count))
        }
        return result.sorted { $0.id < $1.id }
    }

    private static func medianInterval(_ dates: [Date]) -> Double {
        guard dates.count > 1 else { return 1 }
        var intervals: [Double] = []
        for index in 1..<dates.count {
            let delta = dates[index].timeIntervalSince(dates[index - 1])
            if delta > 0 { intervals.append(delta) }
        }
        guard !intervals.isEmpty else { return 1 }
        let sorted = intervals.sorted()
        return sorted[sorted.count / 2]
    }

    /// Min/max bucket decimation keeps local peaks without inventing points.
    private static func decimate(_ points: [MetricChartPoint], maxPoints: Int) -> [MetricChartPoint] {
        guard points.count > maxPoints else { return points }
        let bucketSize = max(1, Int(ceil(Double(points.count) / Double(maxPoints))))
        var output: [MetricChartPoint] = []
        var index = 0
        while index < points.count {
            let end = min(points.count, index + bucketSize)
            let bucket = points[index..<end]
            var keep: [MetricChartPoint] = []
            if let first = bucket.first { keep.append(first) }
            if let last = bucket.last { keep.append(last) }
            if let min = bucket.min(by: { $0.value < $1.value }) { keep.append(min) }
            if let max = bucket.max(by: { $0.value < $1.value }) { keep.append(max) }
            var seen: Set<String> = []
            for point in keep where !seen.contains(point.id) {
                seen.insert(point.id)
                output.append(point)
            }
            index = end
        }
        return output.sorted { $0.date < $1.date }
    }
}

public struct ChartDataBundle: Sendable {
    public let frameCharts: [ChartAxisMode: FrameChartSeries]
    public let metricSeries: [MetricChartSeries]
    public let scope: StatisticsScope

    public init(frameCharts: [ChartAxisMode: FrameChartSeries], metricSeries: [MetricChartSeries], scope: StatisticsScope) {
        self.frameCharts = frameCharts; self.metricSeries = metricSeries; self.scope = scope
    }
}
