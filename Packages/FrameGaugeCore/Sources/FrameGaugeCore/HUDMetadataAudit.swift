import Foundation

/// Answers "can every stored frame be traced to a batch and a file position?"
/// without inventing metadata for sessions that never captured it.
public struct HUDMetadataAudit: Codable, Sendable {
    public let sessionID: UUID
    public let totalFrames: Int
    public let traceableFrames: Int
    public let untraceableFrames: Int
    public let batchCount: Int
    public let traceableBatchCount: Int
    public let batchLinkRate: Double?
    public let fileRotations: Int
    public let truncations: Int
    public let filesObserved: Int
    public let missingReasons: [String: Int]
    public let offsetSources: [String: Int]
    public let sequenceOutsideBatch: Int
    public let processMismatch: Int
    public let sourceMismatch: Int
    public let offsetOrderViolations: Int
    public let csvFrameCount: Int?

    public var isComplete: Bool { untraceableFrames == 0 && totalFrames > 0 }
    public var summary: String {
        let rate = batchLinkRate.map { String(format: "%.2f%%", 100 * $0) } ?? "—"
        return "frames=\(totalFrames) traceable=\(traceableFrames) untraceable=\(untraceableFrames) " +
            "batches=\(batchCount) linked=\(rate) rotations=\(fileRotations) truncations=\(truncations) " +
            "offset_source=\(offsetSources) reasons=\(missingReasons)"
    }
}

public enum HUDMetadataAuditor {
    public static func audit(session: SessionRecord, frames: [FrameSample], batches: [HUDBatchEvidence],
                             sources: [HUDLogSource], issues: [CollectorIssue] = [], csvFrameCount: Int? = nil) -> HUDMetadataAudit {
        let batchMap = Dictionary(uniqueKeysWithValues: batches.map { ($0.id, $0) })
        var missing: [String: Int] = [:]
        var offsetSources: [String: Int] = [:]
        var traceable = 0
        var outside = 0, processMismatch = 0, sourceMismatch = 0
        for frame in frames {
            guard let batchID = frame.batchID else {
                missing["missing batch id", default: 0] += 1
                offsetSources["none", default: 0] += 1
                continue
            }
            guard let batch = batchMap[batchID] else {
                missing["batch not found", default: 0] += 1
                offsetSources["none", default: 0] += 1
                continue
            }
            let frameOffset = frame.logFileNumber != nil && frame.logFileOffset != nil
            let source: String
            if frameOffset { source = "frame" }
            else if batch.hasFileLocation { source = "batch" }
            else { source = "none" }
            offsetSources[source, default: 0] += 1

            if batch.process.id != session.target.id || frame.process.id != session.target.id {
                processMismatch += 1
                missing["PID 或启动时间不匹配", default: 0] += 1
                continue
            }
            if batch.sourceID != frame.sourceID {
                sourceMismatch += 1
                missing["批次与帧来源不一致", default: 0] += 1
                continue
            }
            let last = batch.firstSequence + Int64(max(0, batch.frameCount - 1))
            if frame.sequence < batch.firstSequence || frame.sequence > last {
                outside += 1
                missing["帧序号不在批次范围内", default: 0] += 1
                continue
            }
            guard batch.hasFileLocation else {
                missing[FrameStatisticsEngine.hudSourceID == batch.sourceID
                        ? "来源无文件位置（stderr Relay）" : "来源无文件位置", default: 0] += 1
                continue
            }
            traceable += 1
        }
        var orderViolations = 0
        let ordered = batches.sorted { ($0.ordinal ?? 0) < ($1.ordinal ?? 0) }
        var lastOffset: [String: UInt64] = [:]
        for batch in ordered {
            guard let offset = batch.fileOffset, let number = batch.fileNumber else { continue }
            let key = "\(number)-\(batch.generation ?? 0)"
            if let previous = lastOffset[key], offset <= previous { orderViolations += 1 }
            lastOffset[key] = offset
        }
        // Old sessions predate `hud_log_sources`; batch file numbers still
        // identify how many log files were read, so use both without inventing.
        let distinctFiles = Set(sources.compactMap { $0.fileNumber }).union(batches.compactMap { $0.fileNumber })
        let rotations = max(0, distinctFiles.count - 1)
        let truncations = issues.filter { $0.message.localizedCaseInsensitiveContains("truncat") }.count
        let traceableBatches = batches.filter(\.hasFileLocation).count
        let linked = batches.isEmpty ? nil : Double(frames.filter { frame in batchMap[frame.batchID ?? UUID()] != nil }.count) / Double(max(1, frames.count))
        return HUDMetadataAudit(sessionID: session.id, totalFrames: frames.count,
                                traceableFrames: traceable, untraceableFrames: frames.count - traceable,
                                batchCount: batches.count, traceableBatchCount: traceableBatches,
                                batchLinkRate: linked, fileRotations: rotations, truncations: truncations,
                                filesObserved: distinctFiles.count, missingReasons: missing,
                                offsetSources: offsetSources, sequenceOutsideBatch: outside,
                                processMismatch: processMismatch, sourceMismatch: sourceMismatch,
                                offsetOrderViolations: orderViolations, csvFrameCount: csvFrameCount)
    }
}
