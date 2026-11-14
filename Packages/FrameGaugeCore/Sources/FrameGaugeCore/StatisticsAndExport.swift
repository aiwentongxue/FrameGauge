import Foundation

public enum StatisticsEngine {
    public static func calculate(_ samples: [MetricSample]) -> [MetricStatistics] {
        Dictionary(grouping: samples, by: \.seriesID).compactMap { _, group in
            guard let first = group.first else { return nil }
            let metric = first.metric
            let validSamples = group.filter { $0.validity == .valid && ($0.value?.isFinite ?? false) }
            let values = validSamples.compactMap(\.value)
            let weighted = metric == .fps || metric == .displayIntervalMean
            let totalWindow = validSamples.reduce(0.0) { $0 + max($1.windowSeconds, 0) }
            let mean: Double? = values.isEmpty ? nil : (weighted && totalWindow > 0
                ? validSamples.reduce(0.0) { $0 + ($1.value ?? 0) * max($1.windowSeconds, 0) } / totalWindow
                : values.reduce(0, +) / Double(values.count))
            return MetricStatistics(metric: metric, source: first.source, scope: first.scope, minimum: values.min(), maximum: values.max(), average: mean, totalCount: group.count, validCount: values.count, missingCount: group.count - values.count)
        }.sorted { $0.id < $1.id }
    }
    public static func onePercentLow(frameIntervalsMS: [Double]) -> Double? {
        let valid = frameIntervalsMS.filter { $0.isFinite && $0 > 0 }.sorted(by: >)
        guard !valid.isEmpty else { return nil }
        let count = max(1, Int(ceil(Double(valid.count) * 0.01)))
        return 1000 / (valid.prefix(count).reduce(0, +) / Double(count))
    }
}

public enum SessionExporter {
    private static func escape(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    public static let metricCSVHeader = "session_id,sample_id,metric,value,unit,wall_time,monotonic_ns,window_seconds,source,scope,boundary,estimated,validity,reason,session_game_key,session_game_name\n"
    public static func metricCSVRow(_ s: MetricSample, game: GameIdentity? = nil) -> String {
        let iso = ISO8601DateFormatter()
        let fields: [String] = [s.sessionID.uuidString, s.id.uuidString, s.metric.rawValue,
                                s.value.map { String($0) } ?? "", s.unit,
                                iso.string(from: s.wallTime), String(describing: s.monotonicNanoseconds),
                                String(s.windowSeconds), s.source, s.scope, s.boundary ?? "",
                                String(s.estimated), s.validity.rawValue, s.reason ?? "",
                                game?.key ?? "", game?.displayName ?? ""]
        return fields.map(escape).joined(separator: ",") + "\n"
    }
    public static let frameCSVHeader = "session_id,frame_id,source,process_pid,process_start_us,layer,epoch,sequence,present_interval_ms,gpu_time_ms,log_batch_time,frame_wall_time,time_precision,frame_kind,validity,reason,batch_id,log_file_number,log_file_offset,statistics_eligible,segment_id,session_game_key,session_game_name,log_path,batch_generation,offset_source\n"
    /// Frame-level file position wins. When a v0.3.2 batch carries the position
    /// but the frame does not, the batch is the authority and the row says so;
    /// nothing is fabricated.
    public static func frameCSVRow(_ frame: FrameSample, segmentID: UUID? = nil, game: GameIdentity? = nil,
                                   batch: HUDBatchEvidence? = nil) -> String {
        let iso = ISO8601DateFormatter()
        let resolvedNumber = frame.logFileNumber ?? batch?.fileNumber
        let resolvedOffset = frame.logFileOffset ?? batch?.fileOffset
        let offsetSource: String
        if frame.logFileNumber != nil && frame.logFileOffset != nil { offsetSource = "frame" }
        else if batch?.hasFileLocation == true { offsetSource = "batch" }
        else { offsetSource = "none" }
        var fields: [String] = []
        fields.append(frame.sessionID.uuidString)
        fields.append(frame.id.uuidString)
        fields.append(frame.sourceID)
        fields.append(String(frame.process.pid))
        fields.append(String(frame.process.startMicroseconds))
        fields.append(frame.layerID ?? "")
        fields.append(String(frame.epoch))
        fields.append(String(frame.sequence))
        fields.append(frame.presentIntervalMS.map { String($0) } ?? "")
        fields.append(frame.gpuTimeMS.map { String($0) } ?? "")
        fields.append(iso.string(from: frame.logBatchTime))
        fields.append(frame.frameWallTime.map { iso.string(from: $0) } ?? "")
        fields.append(frame.precision.rawValue)
        fields.append(frame.kind.rawValue)
        fields.append(frame.validity.rawValue)
        fields.append(frame.reason ?? "")
        fields.append(frame.batchID?.uuidString ?? "")
        fields.append(resolvedNumber.map(String.init) ?? "")
        fields.append(resolvedOffset.map(String.init) ?? "")
        fields.append(segmentID == nil ? "false" : "true")
        fields.append(segmentID?.uuidString ?? "")
        fields.append(game?.key ?? "")
        fields.append(game?.displayName ?? "")
        fields.append(batch?.logPath ?? "")
        fields.append(batch?.generation.map(String.init) ?? "")
        fields.append(offsetSource)
        return fields.map(escape).joined(separator: ",") + "\n"
    }
    public static func csv(_ snapshot: SessionSnapshot) -> String {
        metricCSVHeader + snapshot.samples.map { metricCSVRow($0, game: snapshot.session.gameIdentity) }.joined()
    }
    public static func json(_ snapshot: SessionSnapshot) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }
}
