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
    public static func csv(_ snapshot: SessionSnapshot) -> String {
        var rows = ["session_id,sample_id,metric,value,unit,wall_time,monotonic_ns,window_seconds,source,scope,boundary,estimated,validity,reason"]
        let iso = ISO8601DateFormatter()
        for s in snapshot.samples {
            let fields: [String] = [s.sessionID.uuidString, s.id.uuidString, s.metric.rawValue,
                                    s.value.map { String($0) } ?? "", s.unit,
                                    iso.string(from: s.wallTime), String(describing: s.monotonicNanoseconds),
                                    String(s.windowSeconds), s.source, s.scope, s.boundary ?? "",
                                    String(s.estimated), s.validity.rawValue, s.reason ?? ""]
            rows.append(fields.map { escape($0) }.joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
    public static func json(_ snapshot: SessionSnapshot) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }
}
