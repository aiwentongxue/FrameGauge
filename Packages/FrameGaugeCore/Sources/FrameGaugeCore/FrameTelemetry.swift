import Foundation

public enum FrameTimePrecision: String, Codable, Sendable { case original, logBatchOnly }
public enum FrameKind: String, Codable, Sendable { case presented, originalRendered, generated, unknown }
public enum FrameCapability: String, Codable, Sendable { case aggregateFPS, perFrameInterval, perFrameGPUTime, reliableFrameIdentity, generatedFrameIdentification, processAssociation }

public protocol FrameDataProvider: Sendable {
    var sourceID: String { get }
    var capabilities: Set<FrameCapability> { get }
}

/// Where a HUD batch came from. File-backed readers fill the file fields;
/// stderr relays legitimately have no file location and leave them nil
/// instead of inventing a placeholder.
public struct HUDLogProvenance: Codable, Sendable, Hashable {
    public let logPath: String?
    public let fileNumber: UInt64?
    public let generation: Int?
    public let byteOffset: UInt64?
    public let byteLength: Int
    public let threadTag: String?
    public let batchOrdinal: Int64?
    public let receivedAt: Date
    public init(logPath: String?, fileNumber: UInt64?, generation: Int?, byteOffset: UInt64?, byteLength: Int,
                threadTag: String?, batchOrdinal: Int64?, receivedAt: Date) {
        self.logPath = logPath; self.fileNumber = fileNumber; self.generation = generation
        self.byteOffset = byteOffset; self.byteLength = byteLength
        self.threadTag = threadTag; self.batchOrdinal = batchOrdinal; self.receivedAt = receivedAt
    }
    public var hasFileLocation: Bool { fileNumber != nil && byteOffset != nil }
}

public struct HUDFrameBatch: Sendable {
    public let id: UUID
    public let firstSequence: Int64
    public let intervalsMS: [Double]
    public let gpuTimesMS: [Double]
    public let loggedAt: Date
    let nativeEmittedAt: Date?
    public let layerID: String?
    public let provenance: HUDLogProvenance
    public let graphicsMemory: Double?
    public let processMemory: Double?
    public var threadTag: String? { provenance.threadTag }
    public var fileOffset: UInt64? { provenance.byteOffset }
    public var fileNumber: UInt64? { provenance.fileNumber }
    public var ordinal: Int64? { provenance.batchOrdinal }
    public var logPath: String? { provenance.logPath }
    public var generation: Int? { provenance.generation }
    public init(firstSequence: Int64, intervalsMS: [Double], gpuTimesMS: [Double], loggedAt: Date = Date(), layerID: String? = nil,
                id: UUID = UUID(), threadTag: String? = nil, fileOffset: UInt64? = nil, fileNumber: UInt64? = nil,
                ordinal: Int64? = nil, graphicsMemory: Double? = nil, processMemory: Double? = nil,
                logPath: String? = nil, byteLength: Int? = nil, generation: Int? = nil, nativeEmittedAt: Date? = nil) {
        self.id = id
        self.firstSequence = firstSequence; self.intervalsMS = intervalsMS; self.gpuTimesMS = gpuTimesMS
        self.loggedAt = loggedAt; self.layerID = layerID; self.nativeEmittedAt = nativeEmittedAt
        self.provenance = HUDLogProvenance(logPath: logPath, fileNumber: fileNumber, generation: generation,
                                           byteOffset: fileOffset, byteLength: byteLength ?? 0,
                                           threadTag: threadTag, batchOrdinal: ordinal, receivedAt: loggedAt)
        self.graphicsMemory = graphicsMemory; self.processMemory = processMemory
    }
}

public enum HUDLogParser {
    /// Metal HUD writes one header followed by an interval/GPU-time pair for each frame.
    /// The log supplies frame order, but not original per-frame absolute timestamps.
    public static func parse(_ line: String, loggedAt: Date = Date()) -> HUDFrameBatch? {
        guard let marker = line.range(of: "metal-HUD:") else { return nil }
        let payload = line[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = payload.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 5, (fields.count - 3).isMultiple(of: 2),
              let first = Int64(fields[0].trimmingCharacters(in: .whitespaces)), first >= 0,
              let headerOne = Double(fields[1]), headerOne.isFinite,
              let headerTwo = Double(fields[2]), headerTwo.isFinite else { return nil }
        var intervals: [Double] = []
        var gpu: [Double] = []
        for index in stride(from: 3, to: fields.count, by: 2) {
            guard let interval = Double(fields[index]), let gpuTime = Double(fields[index + 1]),
                  interval.isFinite, gpuTime.isFinite else { return nil }
            intervals.append(interval); gpu.append(gpuTime)
        }
        return HUDFrameBatch(firstSequence: first, intervalsMS: intervals, gpuTimesMS: gpu, loggedAt: loggedAt,
                             graphicsMemory: headerOne, processMemory: headerTwo)
    }
}

public struct FrameSample: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let sourceID: String
    public let process: ProcessIdentity
    public let layerID: String?
    public let epoch: Int
    public let sequence: Int64
    public let presentIntervalMS: Double?
    public let gpuTimeMS: Double?
    public let logBatchTime: Date
    public let frameWallTime: Date?
    public let precision: FrameTimePrecision
    public let kind: FrameKind
    public let validity: SampleValidity
    public let reason: String?
    public let batchID: UUID?
    public let batchOrdinal: Int64?
    public let logFileNumber: UInt64?
    public let logFileOffset: UInt64?
    public var seriesID: String { "\(sourceID)|\(process.id)|\(layerID ?? "unknown")|\(epoch)" }
    public init(sessionID: UUID, sourceID: String, process: ProcessIdentity, layerID: String?, epoch: Int, sequence: Int64,
                presentIntervalMS: Double?, gpuTimeMS: Double?, logBatchTime: Date, precision: FrameTimePrecision = .logBatchOnly,
                frameWallTime: Date? = nil, kind: FrameKind = .presented, validity: SampleValidity = .valid, reason: String? = nil,
                batchID: UUID? = nil, batchOrdinal: Int64? = nil,
                logFileNumber: UInt64? = nil, logFileOffset: UInt64? = nil) {
        self.id = UUID(); self.sessionID = sessionID; self.sourceID = sourceID; self.process = process; self.layerID = layerID
        self.epoch = epoch; self.sequence = sequence; self.presentIntervalMS = presentIntervalMS; self.gpuTimeMS = gpuTimeMS
        self.logBatchTime = logBatchTime; self.frameWallTime = frameWallTime
        self.precision = precision; self.kind = kind; self.validity = validity; self.reason = reason
        self.batchID = batchID
        self.batchOrdinal = batchOrdinal
        self.logFileNumber = logFileNumber; self.logFileOffset = logFileOffset
    }
}

public struct SceneSegment: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let label: String
    public let startedAt: Date
    public var endedAt: Date?
    public init(sessionID: UUID, label: String, startedAt: Date = Date()) {
        self.id = UUID(); self.sessionID = sessionID; self.label = label; self.startedAt = startedAt
    }
}

public struct FrameSequenceValidator: Sendable {
    private var highest: Int64?
    private var seen: Set<Int64> = []
    private var epoch = 0
    public init() {}
    public mutating func validate(batch: HUDFrameBatch, sessionID: UUID, process: ProcessIdentity,
                                  sourceID: String = FrameStatisticsEngine.hudSourceID) -> [FrameSample] {
        let reset = highest.map { batch.firstSequence <= 3 && $0 > 10 } ?? false
        if reset { epoch += 1; highest = nil; seen.removeAll(keepingCapacity: true) }
        var result: [FrameSample] = []
        for offset in batch.intervalsMS.indices {
            let sequence = batch.firstSequence + Int64(offset)
            let interval = batch.intervalsMS[offset]
            let gpu = batch.gpuTimesMS[offset]
            let duplicate = seen.contains(sequence)
            let outOfOrder = !duplicate && (highest.map { sequence < $0 } ?? false)
            let gap = highest.map { sequence > $0 + 1 ? sequence - $0 - 1 : 0 } ?? 0
            let valid = interval > 0 && gpu >= 0 && !duplicate && !outOfOrder
            let reason: String? = duplicate ? "Duplicate frame number" :
                outOfOrder ? "Out-of-order frame number" :
                !valid ? "Invalid interval or GPU time" :
                reset && offset == 0 ? "Frame sequence reset; new epoch" :
                gap > 0 ? "Missing \(gap) preceding frame numbers" : nil
            result.append(FrameSample(sessionID: sessionID, sourceID: sourceID, process: process,
                                      layerID: batch.layerID, epoch: epoch, sequence: sequence,
                                      presentIntervalMS: interval, gpuTimeMS: gpu,
                                      logBatchTime: batch.loggedAt, validity: valid ? .valid : .invalid, reason: reason,
                                      batchID: batch.id, batchOrdinal: batch.ordinal,
                                      logFileNumber: batch.fileNumber, logFileOffset: batch.fileOffset))
            seen.insert(sequence)
            if highest == nil || sequence > highest! { highest = sequence }
        }
        if let highest { seen = seen.filter { $0 >= highest - 4096 } }
        return result
    }
}

public struct FrameStatistics: Codable, Sendable {
    public let sourceID: String
    public let process: ProcessIdentity
    public let layerID: String?
    public let firstBatchTime: Date
    public let lastBatchTime: Date
    public let precision: FrameTimePrecision
    public let validCount: Int
    public let invalidCount: Int
    public let missingSequenceCount: Int
    public let coverage: Double?
    public let averageFPS: Double?
    public let onePercentLowFPS: Double?
    public let pointOnePercentLowFPS: Double?
    public let onePercentLowLowSample: Bool
    public let pointOnePercentLowLowSample: Bool
    public let averageIntervalMS: Double?
    public let minimumIntervalMS: Double?
    public let maximumIntervalMS: Double?
    public let p50MS: Double?
    public let p95MS: Double?
    public let p99MS: Double?
    public let standardDeviationMS: Double?
    public let over16MS: Double?
    public let over33MS: Double?
    public let over50MS: Double?
    public let longFrameFraction: Double?
    public let maximumConsecutiveLongFrames: Int
    public let meanGPUTimeMS: Double?
    public let p95GPUTimeMS: Double?
}

public enum FrameStatisticsEngine {
    public static let hudSourceID = "Metal Performance HUD stderr"
    public static let crossOverHUDSourceID = "Metal Performance HUD via CrossOver cxlog"

    /// The HUD stream does not identify a layer. A single layer must have been
    /// independently verified for this exact process before its frames can be
    /// treated as game frames. Raw frames remain available for export.
    public static func verifiedResult(session: SessionRecord, frames: [FrameSample]) -> (statistics: FrameStatistics?, reason: String?) {
        let analysis = FrameAnalyzer.analyze(session: session, frames: frames)
        return (analysis.fullStatistics, analysis.reason)
    }

    public static func calculateAll(_ frames: [FrameSample], longThresholdMS: Double = 33.33) -> [FrameStatistics] {
        Dictionary(grouping: frames, by: \.seriesID).values.compactMap { calculate($0, longThresholdMS: longThresholdMS) }
            .sorted { ($0.sourceID, $0.layerID ?? "") < ($1.sourceID, $1.layerID ?? "") }
    }
    public static func sceneFrames(_ frames: [FrameSample], segment: SceneSegment) -> [FrameSample] {
        guard let end = segment.endedAt else { return [] }
        // Batch-only HUD timestamps cannot prove which side of a scene boundary
        // an individual present belongs to. Only original timestamps qualify.
        return frames.filter { $0.precision == .original && ($0.frameWallTime ?? .distantPast) >= segment.startedAt &&
                               ($0.frameWallTime ?? .distantFuture) < end }
    }
    public static func calculate(_ frames: [FrameSample], longThresholdMS: Double = 33.33) -> FrameStatistics? {
        guard let first = frames.first else { return nil }
        let sameSeries = frames.filter { $0.sourceID == first.sourceID && $0.process.id == first.process.id && $0.layerID == first.layerID }
        let sorted = sameSeries.sorted { ($0.epoch, $0.sequence) < ($1.epoch, $1.sequence) }
        let valid = sorted.filter { $0.validity == .valid && ($0.presentIntervalMS?.isFinite ?? false) && ($0.presentIntervalMS ?? 0) > 0 }
        let intervals = valid.compactMap(\.presentIntervalMS)
        let ordered = intervals.sorted()
        let n = intervals.count
        let sum = intervals.reduce(0, +)
        let average = n > 0 ? sum / Double(n) : nil
        let variance = average.map { mean in intervals.reduce(0) { $0 + pow($1 - mean, 2) } / Double(n) }
        let gpu = valid.compactMap(\.gpuTimeMS).filter { $0.isFinite && $0 >= 0 }.sorted()
        let epochs = Dictionary(grouping: sorted, by: \.epoch)
        var missing = 0
        var uniqueTotal = 0
        for values in epochs.values {
            let unique = Set(values.map(\.sequence))
            uniqueTotal += unique.count
            if let low = unique.min(), let high = unique.max(), high >= low { missing += max(0, Int(high - low + 1) - unique.count) }
        }
        var longest = 0
        var run = 0
        var previous: FrameSample?
        for frame in valid {
            if let previous, (frame.epoch != previous.epoch || frame.sequence != previous.sequence + 1) { run = 0 }
            if (frame.presentIntervalMS ?? 0) > longThresholdMS { run += 1; longest = max(longest, run) } else { run = 0 }
            previous = frame
        }
        func fraction(_ threshold: Double) -> Double? { n > 0 ? Double(intervals.filter { $0 > threshold }.count) / Double(n) : nil }
        func percentile(_ values: [Double], _ p: Double) -> Double? {
            guard !values.isEmpty else { return nil }
            return values[max(0, Int(ceil(p * Double(values.count))) - 1)]
        }
        func lowFPS(_ fraction: Double) -> Double? {
            guard n > 0 else { return nil }
            let count = max(1, Int(ceil(Double(n) * fraction)))
            let tail = ordered.suffix(count)
            return 1000 / (tail.reduce(0, +) / Double(count))
        }
        return FrameStatistics(sourceID: first.sourceID, process: first.process, layerID: first.layerID,
                               firstBatchTime: sameSeries.map(\.logBatchTime).min() ?? first.logBatchTime,
                               lastBatchTime: sameSeries.map(\.logBatchTime).max() ?? first.logBatchTime,
                               precision: sameSeries.allSatisfy { $0.precision == .original } ? .original : .logBatchOnly,
                               validCount: n,
                               invalidCount: sameSeries.count - n, missingSequenceCount: missing,
                               coverage: uniqueTotal + missing > 0 ? Double(n) / Double(uniqueTotal + missing) : nil,
                               averageFPS: sum > 0 ? 1000 * Double(n) / sum : nil,
                               onePercentLowFPS: lowFPS(0.01), pointOnePercentLowFPS: lowFPS(0.001),
                               onePercentLowLowSample: Int(ceil(Double(n) * 0.01)) < 10,
                               pointOnePercentLowLowSample: Int(ceil(Double(n) * 0.001)) < 10,
                               averageIntervalMS: average, minimumIntervalMS: ordered.first, maximumIntervalMS: ordered.last,
                               p50MS: percentile(ordered, 0.5), p95MS: percentile(ordered, 0.95), p99MS: percentile(ordered, 0.99),
                               standardDeviationMS: variance.map(sqrt), over16MS: fraction(16.67), over33MS: fraction(33.33), over50MS: fraction(50),
                               longFrameFraction: fraction(longThresholdMS), maximumConsecutiveLongFrames: longest,
                               meanGPUTimeMS: gpu.isEmpty ? nil : gpu.reduce(0, +) / Double(gpu.count), p95GPUTimeMS: percentile(gpu, 0.95))
    }
}
