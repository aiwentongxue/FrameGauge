import Foundation
import SQLite3

public struct SessionHistoryItem: Sendable, Identifiable {
    public let session: SessionRecord
    public let frameCount: Int
    public let sampleCount: Int
    public let evidenceLevel: FrameEvidenceLevel?
    public let eligibleFrames: Int?
    public let segmentCount: Int
    public let durationSeconds: Double
    public let hasWindowFPS: Bool
    public var id: UUID { session.id }

    public var displayName: String { GameDisplayNames.localized(session.gameIdentity?.displayName ?? session.target.name) }
    public var hasFrameAnalysis: Bool { evidenceLevel != nil }
}

public struct SelectedRangeStatistics: Sendable {
    public let scope: StatisticsScope
    public let statistics: FrameStatistics?
    public let rawFrameCount: Int
    public let gapCount: Int
    public let reason: String?
}

/// Read-only analytics access. It uses its own SQLite connection so a large
/// frame query cannot block the recorder's writes. Statistics are always
/// computed from the stored raw rows, never from downsampled chart points.
public actor AnalyticsQueryService {
    public let url: URL
    nonisolated(unsafe) private var db: OpaquePointer?
    private var analysisCache: [UUID: FrameAnalysisResult] = [:]
    private var chartCache: [String: FrameChartSeries] = [:]
    private var chartCacheOrder: [String] = []
    private let chartCacheLimit = 8

    public init(url: URL) throws {
        self.url = url
        var handle: OpaquePointer?
        var opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
        if opened, !Self.canPrepare(handle) {
            // A WAL database without -shm/-wal cannot be prepared by a
            // strictly read-only handle. Fall back to a read-write handle
            // whose only action is creating the shared-memory sidecar; the
            // connection is then pinned with PRAGMA query_only=ON.
            sqlite3_close(handle)
            handle = nil
            opened = false
        }
        if !opened {
            let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
            guard rc == SQLITE_OK else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                if let handle { sqlite3_close(handle) }
                throw StoreError.database("Cannot open analytics database: \(message) [\(url.path)]")
            }
        }
        db = handle
        try Self.execute(db, "PRAGMA query_only=ON;")
    }

    private static func canPrepare(_ db: OpaquePointer?) -> Bool {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master;", -1, &statement, nil)
        if let statement { sqlite3_finalize(statement) }
        return rc == SQLITE_OK
    }

    deinit { if let db { sqlite3_close(db) } }

    private static func execute(_ db: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(error)
            throw StoreError.database(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.database(String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }

    private func bind(_ text: String, at index: Int32, to statement: OpaquePointer?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, text, -1, transient)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(type, from: data)
    }

    private func payload(_ statement: OpaquePointer?, column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }

    private func tableExists(_ name: String) throws -> Bool {
        let statement = try prepare("SELECT name FROM sqlite_master WHERE type='table' AND name=?")
        defer { sqlite3_finalize(statement) }
        bind(name, at: 1, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    // MARK: history

    public func history() throws -> [SessionHistoryItem] {
        let statement = try prepare("SELECT payload,id FROM sessions ORDER BY started DESC")
        defer { sqlite3_finalize(statement) }
        var sessions: [SessionRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            sessions.append(try decode(SessionRecord.self, from: payload(statement, column: 0)))
        }
        var result: [SessionHistoryItem] = []
        for session in sessions {
            let frameCount = try count(table: "frames", sessionID: session.id)
            let sampleCount = try count(table: "samples", sessionID: session.id)
            let windowFPS = try hasWindowFPS(sessionID: session.id)
            let analysis = session.state.isFinalized && (frameCount > 0 || windowFPS)
                ? try? resolveAnalysis(for: session)
                : try? storedAnalysis(sessionID: session.id)
            result.append(SessionHistoryItem(
                session: session, frameCount: frameCount, sampleCount: sampleCount,
                evidenceLevel: analysis?.level, eligibleFrames: analysis?.eligibleFrames,
                segmentCount: analysis?.segments.count ?? 0,
                durationSeconds: (session.endedAt ?? session.startDateFallback).timeIntervalSince(session.startedAt),
                hasWindowFPS: windowFPS))
        }
        return result
    }

    private func hasWindowFPS(sessionID: UUID) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM samples WHERE session_id=? AND metric='fps' LIMIT 1")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func count(table: String, sessionID: UUID) throws -> Int {
        guard try tableExists(table) else { return 0 }
        let statement = try prepare("SELECT COUNT(*) FROM \(table) WHERE session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    // MARK: analysis

    public func storedAnalysis(sessionID: UUID) throws -> FrameAnalysisResult? {
        if let cached = analysisCache[sessionID] { return cached }
        guard try tableExists("frame_analysis") else { return nil }
        guard let analysis = try TelemetryStore.readSealedFrameAnalysis(db, id: sessionID) else { return nil }
        analysisCache[sessionID] = analysis
        return analysis
    }

    public func analysis(sessionID: UUID) throws -> FrameAnalysisResult {
        guard let session = try session(id: sessionID) else { throw StoreError.sessionMissing }
        return try resolveAnalysis(for: session)
    }

    private func resolveAnalysis(for session: SessionRecord, samples suppliedSamples: [MetricSample]? = nil) throws -> FrameAnalysisResult {
        if let cached = try storedAnalysis(sessionID: session.id) { return cached }
        let frames = try allFrames(sessionID: session.id)
        let samples = try suppliedSamples ?? allSamples(sessionID: session.id)
        let analysis = FrameAnalyzer.analyze(session: session, frames: frames, samples: samples)
        if session.state.isFinalized { analysisCache[session.id] = analysis }
        return analysis
    }

    public func session(id: UUID) throws -> SessionRecord? {
        let statement = try prepare("SELECT payload FROM sessions WHERE id=?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try decode(SessionRecord.self, from: payload(statement, column: 0))
    }

    public func conditionOverride(sessionID: UUID) throws -> SessionConditionOverride? {
        guard try tableExists("session_conditions") else { return nil }
        let statement = try prepare("SELECT payload FROM session_conditions WHERE session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try decode(SessionConditionOverride.self, from: payload(statement, column: 0))
    }

    public func benchmarkGroups() throws -> [BenchmarkGroup] {
        guard try tableExists("benchmark_groups") else { return [] }
        let statement = try prepare("SELECT payload FROM benchmark_groups ORDER BY updated DESC")
        defer { sqlite3_finalize(statement) }
        var groups: [BenchmarkGroup] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            groups.append(try decode(BenchmarkGroup.self, from: payload(statement, column: 0)))
        }
        return groups
    }

    public func analytics(sessionID: UUID) throws -> SessionAnalytics {
        guard let session = try session(id: sessionID) else { throw StoreError.sessionMissing }
        let samples = try allSamples(sessionID: sessionID)
        let markers = try decodeRows(EventMarker.self, table: "markers", sessionID: sessionID)
        let issues = try decodeRows(CollectorIssue.self, table: "issues", sessionID: sessionID)
        let scenes = try decodeRows(SceneSegment.self, table: "scenes", sessionID: sessionID)
        let batches = try decodeRows(HUDBatchEvidence.self, table: "hud_batches", sessionID: sessionID)
        let analysis = try resolveAnalysis(for: session, samples: samples)
        let override = try? conditionOverride(sessionID: sessionID)
        return SessionAnalyticsBuilder.build(session: session, samples: samples, markers: markers,
                                             issues: issues, scenes: scenes, batches: batches,
                                             analysis: analysis, override: override)
    }

    private func allSamples(sessionID: UUID) throws -> [MetricSample] {
        guard try tableExists("samples") else { return [] }
        let statement = try prepare("SELECT payload FROM samples WHERE session_id=? ORDER BY timestamp,id")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        var samples: [MetricSample] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            samples.append(try decode(MetricSample.self, from: payload(statement, column: 0)))
        }
        return samples
    }

    private func decodeRows<T: Decodable>(_ type: T.Type, table: String, sessionID: UUID) throws -> [T] {
        guard try tableExists(table) else { return [] }
        let ordering = table == "hud_batches" ? "rowid" : "timestamp,id"
        let statement = try prepare("SELECT payload FROM \(table) WHERE session_id=? ORDER BY \(ordering)")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        var rows: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(try decode(type, from: payload(statement, column: 0)))
        }
        return rows
    }

    private func allFrames(sessionID: UUID) throws -> [FrameSample] {
        guard try tableExists("frames") else { return [] }
        let statement = try prepare("SELECT payload FROM frames WHERE session_id=? ORDER BY rowid")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        var frames: [FrameSample] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            frames.append(try decode(FrameSample.self, from: payload(statement, column: 0)))
        }
        return frames
    }

    // MARK: frames

    public func frameCount(sessionID: UUID) throws -> Int {
        try count(table: "frames", sessionID: sessionID)
    }

    private func frameRowID(_ frameID: UUID, sessionID: UUID) throws -> Int64? {
        let statement = try prepare("SELECT rowid FROM frames WHERE id=? AND session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(frameID.uuidString, at: 1, to: statement)
        bind(sessionID.uuidString, at: 2, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : nil
    }

    private struct RowRange {
        let startRow: Int64
        let endRow: Int64
    }

    private func rowRange(for segment: VerifiedFrameSegment, sessionID: UUID) throws -> RowRange? {
        guard let first = try frameRowID(segment.firstFrameID, sessionID: sessionID),
              let last = try frameRowID(segment.lastFrameID, sessionID: sessionID),
              first <= last else { return nil }
        return RowRange(startRow: first, endRow: last)
    }

    private func chartSegment(for scope: StatisticsScope, analysis: FrameAnalysisResult) -> VerifiedFrameSegment? {
        switch scope.kind {
        case .fullSession:
            return analysis.fullStatistics != nil && analysis.segments.count == 1 ? analysis.segments.first : nil
        case .verifiedSegment:
            return analysis.segments.first { $0.id == scope.segmentID }
        case .selectedRange, .aggregateWindow, .unavailable:
            return nil
        }
    }

    /// Streams rows in pages and feeds the decimating builder. Only the
    /// requested viewport is read; the returned points are real frames.
    public func frameChart(sessionID: UUID, scope: StatisticsScope, axisMode: ChartAxisMode,
                           longThresholdMS: Double, maxPoints: Int = 1600,
                           viewport: ClosedRange<Int>? = nil) async throws -> FrameChartSeries {
        let cacheKey = "\(sessionID.uuidString)|\(scope.fingerprint)|\(axisMode.rawValue)|\(maxPoints)|\(viewport?.lowerBound ?? -1)-\(viewport?.upperBound ?? -1)|\(longThresholdMS)"
        guard scope.sessionID == sessionID, scope.kind.isFrameDerived,
              let session = try session(id: sessionID) else {
            return FrameChartSeries(sessionID: sessionID, scope: scope, axisMode: axisMode, runs: [], gaps: [],
                                    rawFrameCount: 0, plottedPointCount: 0, excludedFrameCount: 0,
                                    longFrameThresholdMS: longThresholdMS, peakIntervalMS: nil,
                                    sourceNote: "该统计范围没有逐帧数据。")
        }
        if let cached = chartCache[cacheKey] { return cached }
        let analysis = try resolveAnalysis(for: session)
        let segment = chartSegment(for: scope, analysis: analysis)
        let count = segment?.statistics.validCount ?? 0
        let firstOffset = max(0, viewport?.lowerBound ?? 0)
        let lastOffset = min(count - 1, viewport?.upperBound ?? (count - 1))
        let chartRanges = segment.map {
            [FrameChartRange(startFrameIndex: 0, endFrameIndex: count - 1, segmentID: $0.id)]
        } ?? []
        var builder = FrameChartBuilder(sessionID: sessionID, scope: scope, axisMode: axisMode,
                                        maxPoints: maxPoints, longThresholdMS: longThresholdMS,
                                        expectedFrames: max(0, lastOffset - firstOffset + 1), ranges: chartRanges)
        if firstOffset <= lastOffset, let segment, let range = try rowRange(for: segment, sessionID: sessionID) {
            try await streamRows(sessionID: sessionID, range: range, offsets: firstOffset...lastOffset, builder: &builder)
        }
        let series = builder.finish()
        guard session.state.isFinalized else { return series }
        if let cached = chartCache[cacheKey] { return cached }
        chartCache[cacheKey] = series
        chartCacheOrder.append(cacheKey)
        while chartCacheOrder.count > chartCacheLimit {
            let stale = chartCacheOrder.removeFirst()
            chartCache.removeValue(forKey: stale)
        }
        return series
    }

    private func streamRows(sessionID: UUID, range: RowRange, offsets: ClosedRange<Int>,
                            builder: inout FrameChartBuilder) async throws {
        let pageSize = 2000
        let startOffset = offsets.lowerBound
        let endOffset = offsets.upperBound
        var offset = startOffset
        var lastRowID: Int64? = nil
        while offset <= endOffset {
            try Task.checkCancellation()
            let remaining = endOffset - offset + 1
            let limit = min(pageSize, remaining)
            let sql: String
            if let last = lastRowID {
                sql = "SELECT rowid,payload FROM frames WHERE session_id=? AND rowid>? AND rowid<=? ORDER BY rowid LIMIT ?"
                let statement = try prepare(sql)
                defer { sqlite3_finalize(statement) }
                bind(sessionID.uuidString, at: 1, to: statement)
                sqlite3_bind_int64(statement, 2, last)
                sqlite3_bind_int64(statement, 3, range.endRow)
                sqlite3_bind_int(statement, 4, Int32(limit))
                try consumeRows(statement, startFrameIndex: offset, builder: &builder,
                                      rowCount: &offset, endOffset: endOffset, lastRowID: &lastRowID)
            } else {
                sql = "SELECT rowid,payload FROM frames WHERE session_id=? AND rowid BETWEEN ? AND ? ORDER BY rowid LIMIT ? OFFSET ?"
                let statement = try prepare(sql)
                defer { sqlite3_finalize(statement) }
                bind(sessionID.uuidString, at: 1, to: statement)
                sqlite3_bind_int64(statement, 2, range.startRow)
                sqlite3_bind_int64(statement, 3, range.endRow)
                sqlite3_bind_int(statement, 4, Int32(limit))
                sqlite3_bind_int64(statement, 5, Int64(startOffset))
                try consumeRows(statement, startFrameIndex: offset, builder: &builder,
                                      rowCount: &offset, endOffset: endOffset, lastRowID: &lastRowID)
            }
            await Task.yield()
        }
    }

    private func consumeRows(_ statement: OpaquePointer?, startFrameIndex: Int, builder: inout FrameChartBuilder,
                             rowCount: inout Int, endOffset: Int, lastRowID: inout Int64?) throws {
        var read = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(statement, 0)
            let frame = try decode(FrameSample.self, from: payload(statement, column: 1))
            builder.add(frame, frameIndex: startFrameIndex + read)
            lastRowID = rowID
            read += 1
            rowCount += 1
            if rowCount > endOffset { break }
        }
        if read == 0 { rowCount = endOffset + 1 }
    }

    /// A selection can only narrow one verified run. HUD sequence numbers may
    /// repeat after a reset, so the query also uses that run's stored row bounds.
    public func selectedRangeStatistics(sessionID: UUID, startSequence: Int64, endSequence: Int64,
                                        segmentID: UUID? = nil) throws -> SelectedRangeStatistics {
        guard let session = try session(id: sessionID) else { throw StoreError.sessionMissing }
        let label = "选区 \(startSequence)–\(endSequence)"
        func unavailable(_ reason: String) -> SelectedRangeStatistics {
            let scope = StatisticsScope(kind: .selectedRange, sessionID: sessionID, segmentID: segmentID,
                                        label: label, detail: "单一可信分段内的 HUD 帧选区",
                                        firstSequence: startSequence, lastSequence: endSequence)
            return SelectedRangeStatistics(scope: scope, statistics: nil, rawFrameCount: 0, gapCount: 0, reason: reason)
        }
        guard startSequence <= endSequence else { return unavailable("选区范围无效") }
        let analysis = try resolveAnalysis(for: session)
        let matches = analysis.segments.filter { segment in
            (segmentID == nil || segment.id == segmentID)
                && segment.firstSequence <= endSequence && segment.lastSequence >= startSequence
        }
        guard matches.count == 1, let segment = matches.first,
              segment.firstSequence <= startSequence, endSequence <= segment.lastSequence,
              let range = try rowRange(for: segment, sessionID: sessionID) else {
            return unavailable("选区必须位于同一个可信分段内")
        }
        let statement = try prepare("""
            SELECT payload FROM frames WHERE session_id=? AND rowid BETWEEN ? AND ?
            AND sequence BETWEEN ? AND ? ORDER BY rowid
            """)
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        sqlite3_bind_int64(statement, 2, range.startRow)
        sqlite3_bind_int64(statement, 3, range.endRow)
        sqlite3_bind_int64(statement, 4, startSequence)
        sqlite3_bind_int64(statement, 5, endSequence)
        var frames: [FrameSample] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            frames.append(try decode(FrameSample.self, from: payload(statement, column: 0)))
        }
        guard let first = frames.first, let last = frames.last,
              let statistics = FrameStatisticsEngine.calculate(frames, longThresholdMS: session.longFrameThresholdMS ?? 33.33),
              statistics.validCount == frames.count else {
            return unavailable("选区内没有可核对的有效帧")
        }
        let gapCount = statistics.missingSequenceCount
        let enrichedScope = StatisticsScope(kind: .selectedRange, sessionID: sessionID, segmentID: segment.id, label: label,
                                            detail: "\(statistics.validCount) 个可信帧 · 序号 \(first.sequence)–\(last.sequence)",
                                            frameCount: statistics.validCount, durationSeconds: statistics.durationSeconds,
                                            firstSequence: first.sequence, lastSequence: last.sequence)
        return SelectedRangeStatistics(scope: enrichedScope, statistics: statistics, rawFrameCount: frames.count,
                                       gapCount: gapCount, reason: gapCount > 0 ? "选区包含 \(gapCount) 个缺失帧号，成绩只基于有效帧" : nil)
    }

    // MARK: metrics

    public func metricChartSeries(sessionID: UUID, maxPointsPerSeries: Int = 1200) throws -> [MetricChartSeries] {
        MetricChartBuilder.build(samples: try allSamples(sessionID: sessionID), maxPointsPerSeries: maxPointsPerSeries)
    }

    public func clearChartCache() {
        chartCache.removeAll()
        chartCacheOrder.removeAll()
    }
}

private extension SessionRecord {
    /// A missing end date must not silently become "now" inside analytics
    /// historical queries; interrupted sessions use their start time.
    var startDateFallback: Date { endedAt ?? startedAt }
}
