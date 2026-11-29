import Foundation
import SQLite3

public enum StoreError: Error, LocalizedError, Sendable {
    case database(String)
    case sessionMissing
    case sessionFinalized
    case sessionUnknown
    public var errorDescription: String? {
        switch self {
        case .database(let message): message
        case .sessionMissing: "Session not found"
        case .sessionFinalized: "Session is already finalized; late writes are rejected"
        case .sessionUnknown: "Session has no open recording state"
        }
    }
}

public actor TelemetryStore {
    public let url: URL
    nonisolated(unsafe) private var db: OpaquePointer?
    /// Sessions whose recording state is still open. Terminal sessions reject
    /// late sample, frame and batch writes at the storage boundary.
    private var openSessions: Set<UUID> = []
    /// Sessions already sealed in this database. A terminal record must never
    /// be reopened by a stray `saveSession` carrying an older live state.
    private var closedSessions: Set<UUID> = []
    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            throw StoreError.database("Cannot open SQLite database")
        }
        try Self.execute(db, "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;")
        try Self.execute(db, """
            CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, started REAL NOT NULL, state TEXT NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS samples (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), timestamp REAL NOT NULL, metric TEXT NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS samples_session_time ON samples(session_id, timestamp);
            CREATE TABLE IF NOT EXISTS markers (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS issues (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS frames (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), source TEXT NOT NULL, sequence INTEGER NOT NULL, timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS frames_session_sequence ON frames(session_id, source, sequence);
            CREATE TABLE IF NOT EXISTS scenes (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS hud_batches (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), ordinal INTEGER, timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS hud_batches_session_order ON hud_batches(session_id, ordinal, timestamp);
            CREATE TABLE IF NOT EXISTS frame_analysis (session_id TEXT PRIMARY KEY REFERENCES sessions(id), version INTEGER NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS hud_log_sources (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id), file_number INTEGER, generation INTEGER, timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS hud_log_sources_session ON hud_log_sources(session_id, timestamp);
            CREATE TABLE IF NOT EXISTS log_monitor (id TEXT PRIMARY KEY, monitor_run TEXT NOT NULL, session_id TEXT, timestamp REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS log_monitor_run_time ON log_monitor(monitor_run, timestamp);
            CREATE TABLE IF NOT EXISTS session_conditions (session_id TEXT PRIMARY KEY REFERENCES sessions(id), updated REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS benchmark_groups (id TEXT PRIMARY KEY, updated REAL NOT NULL, payload BLOB NOT NULL);
            """)
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id,state FROM sessions", -1, &statement, nil) == SQLITE_OK {
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let identifier = sqlite3_column_text(statement, 0),
                      let storedState = sqlite3_column_text(statement, 1),
                      let id = UUID(uuidString: String(cString: identifier)) else { continue }
                switch String(cString: storedState) {
                case RecordingState.completed.rawValue, RecordingState.failed.rawValue, RecordingState.idle.rawValue:
                    closedSessions.insert(id)
                default: break
                }
            }
        }
    }
    deinit { if let db { sqlite3_close(db) } }
    public static func defaultURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.iven.framegauge", isDirectory: true).appendingPathComponent("telemetry.sqlite")
    }
    private static func execute(_ db: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(error)
            throw StoreError.database(message)
        }
    }
    private func execute(_ sql: String) throws { try Self.execute(db, sql) }
    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
        return statement
    }
    private func bind(_ text: String, at index: Int32, to statement: OpaquePointer?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, text, -1, transient)
    }
    private func bind(_ data: Data, at index: Int32, to statement: OpaquePointer?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = data.withUnsafeBytes { bytes in sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(data.count), transient) }
    }
    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(value)
    }
    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(type, from: data)
    }
    private func payload(_ statement: OpaquePointer?, column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
    public func saveSession(_ session: SessionRecord) throws {
        if [.preparing, .recording, .stopping].contains(session.state), closedSessions.contains(session.id) {
            throw StoreError.sessionFinalized
        }
        let statement = try prepare("INSERT OR REPLACE INTO sessions(id,started,state,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(session.id.uuidString, at: 1, to: statement)
        sqlite3_bind_double(statement, 2, session.startedAt.timeIntervalSince1970)
        bind(session.state.rawValue, at: 3, to: statement)
        try bind(encode(session), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
        switch session.state {
        case .preparing, .recording, .stopping:
            openSessions.insert(session.id); closedSessions.remove(session.id)
        case .completed, .failed, .idle:
            openSessions.remove(session.id); closedSessions.insert(session.id)
        }
    }
    private func requireOpen(_ sessionID: UUID) throws {
        guard openSessions.contains(sessionID) else { throw StoreError.sessionFinalized }
    }
    /// Writes the final session row and its analysis in one transaction, then
    /// closes the session to further ordinary writes.
    public func finalizeSession(_ session: SessionRecord, analysis: FrameAnalysisResult?) throws {
        // Only a session still open for writing may be sealed. If another
        // writer already closed it, refuse instead of overwriting its record.
        try requireOpen(session.id)
        try execute("BEGIN IMMEDIATE")
        do {
            if let analysis {
                let statement = try prepare("INSERT OR REPLACE INTO frame_analysis(session_id,version,payload) VALUES(?,?,?)")
                defer { sqlite3_finalize(statement) }
                bind(session.id.uuidString, at: 1, to: statement)
                sqlite3_bind_int(statement, 2, Int32(analysis.version))
                try bind(encode(analysis), at: 3, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            let statement = try prepare("INSERT OR REPLACE INTO sessions(id,started,state,payload) VALUES(?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            bind(session.id.uuidString, at: 1, to: statement)
            sqlite3_bind_double(statement, 2, session.startedAt.timeIntervalSince1970)
            bind(session.state.rawValue, at: 3, to: statement)
            try bind(encode(session), at: 4, to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
        openSessions.remove(session.id)
        closedSessions.insert(session.id)
    }
    public func append(_ samples: [MetricSample]) throws {
        guard !samples.isEmpty else { return }
        for sessionID in Set(samples.map(\.sessionID)) { try requireOpen(sessionID) }
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("INSERT INTO samples(id,session_id,timestamp,metric,payload) VALUES(?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            for sample in samples {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                bind(sample.id.uuidString, at: 1, to: statement)
                bind(sample.sessionID.uuidString, at: 2, to: statement)
                sqlite3_bind_double(statement, 3, sample.wallTime.timeIntervalSince1970)
                bind(sample.metric.rawValue, at: 4, to: statement)
                try bind(encode(sample), at: 5, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func appendFrames(_ frames: [FrameSample]) throws {
        guard !frames.isEmpty else { return }
        for sessionID in Set(frames.map(\.sessionID)) { try requireOpen(sessionID) }
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("INSERT INTO frames(id,session_id,source,sequence,timestamp,payload) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            for frame in frames {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                bind(frame.id.uuidString, at: 1, to: statement)
                bind(frame.sessionID.uuidString, at: 2, to: statement)
                bind(frame.sourceID, at: 3, to: statement)
                sqlite3_bind_int64(statement, 4, frame.sequence)
                sqlite3_bind_double(statement, 5, frame.logBatchTime.timeIntervalSince1970)
                try bind(encode(frame), at: 6, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func appendHUDBatches(_ batches: [HUDBatchEvidence]) throws {
        guard !batches.isEmpty else { return }
        for sessionID in Set(batches.map(\.sessionID)) { try requireOpen(sessionID) }
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("INSERT INTO hud_batches(id,session_id,ordinal,timestamp,payload) VALUES(?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            for batch in batches {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                bind(batch.id.uuidString, at: 1, to: statement)
                bind(batch.sessionID.uuidString, at: 2, to: statement)
                if let ordinal = batch.ordinal { sqlite3_bind_int64(statement, 3, ordinal) }
                else { sqlite3_bind_null(statement, 3) }
                sqlite3_bind_double(statement, 4, batch.receivedAt.timeIntervalSince1970)
                try bind(encode(batch), at: 5, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func saveFrameAnalysis(_ analysis: FrameAnalysisResult, sessionID: UUID) throws {
        let statement = try prepare("INSERT OR REPLACE INTO frame_analysis(session_id,version,payload) VALUES(?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(analysis.version))
        try bind(encode(analysis), at: 3, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func frameAnalysis(id: UUID) throws -> FrameAnalysisResult {
        if let analysis = try Self.readSealedFrameAnalysis(db, id: id) { return analysis }
        return try snapshot(id: id).frameAnalysis
    }

    /// The history reader and all export paths use the same persisted results.
    /// Older versions are re-analyzed from source rows without rewriting the archive.
    static func readSealedFrameAnalysis(_ db: OpaquePointer?, id: UUID) throws -> FrameAnalysisResult? {
        var statement: OpaquePointer?
        let sql = """
            SELECT a.payload FROM frame_analysis a JOIN sessions s ON s.id=a.session_id
            WHERE a.session_id=? AND a.version=? AND s.state IN ('idle','completed','failed')
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.database(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, id.uuidString, -1, transient)
        sqlite3_bind_int(statement, 2, Int32(FrameAnalysisResult.currentVersion))
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
            throw StoreError.database(String(cString: sqlite3_errmsg(db)))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let payload = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        let analysis = try decoder.decode(FrameAnalysisResult.self, from: payload)
        return analysis.version == FrameAnalysisResult.currentVersion ? analysis : nil
    }
    public func saveConditionOverride(_ override: SessionConditionOverride) throws {
        let statement = try prepare("INSERT OR REPLACE INTO session_conditions(session_id,updated,payload) VALUES(?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(override.sessionID.uuidString, at: 1, to: statement)
        sqlite3_bind_double(statement, 2, override.updatedAt.timeIntervalSince1970)
        try bind(encode(override), at: 3, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func conditionOverride(sessionID: UUID) throws -> SessionConditionOverride? {
        let statement = try prepare("SELECT payload FROM session_conditions WHERE session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(sessionID.uuidString, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try decode(SessionConditionOverride.self, from: payload(statement, column: 0))
    }
    public func saveBenchmarkGroup(_ group: BenchmarkGroup) throws {
        let statement = try prepare("INSERT OR REPLACE INTO benchmark_groups(id,updated,payload) VALUES(?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(group.id.uuidString, at: 1, to: statement)
        sqlite3_bind_double(statement, 2, group.updatedAt.timeIntervalSince1970)
        try bind(encode(group), at: 3, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func benchmarkGroups() throws -> [BenchmarkGroup] {
        let statement = try prepare("SELECT payload FROM benchmark_groups ORDER BY updated DESC")
        defer { sqlite3_finalize(statement) }
        var groups: [BenchmarkGroup] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            groups.append(try decode(BenchmarkGroup.self, from: payload(statement, column: 0)))
        }
        return groups
    }
    public func deleteBenchmarkGroup(id: UUID) throws {
        let statement = try prepare("DELETE FROM benchmark_groups WHERE id=?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func saveScene(_ scene: SceneSegment) throws {
        try requireOpen(scene.sessionID)
        let statement = try prepare("INSERT OR REPLACE INTO scenes(id,session_id,timestamp,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(scene.id.uuidString, at: 1, to: statement)
        bind(scene.sessionID.uuidString, at: 2, to: statement)
        sqlite3_bind_double(statement, 3, scene.startedAt.timeIntervalSince1970)
        try bind(encode(scene), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func framePage(id: UUID, offset: Int, limit: Int = 1000) throws -> [FrameSample] {
        let statement = try prepare("SELECT payload FROM frames WHERE session_id=? ORDER BY rowid LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(max(1, min(limit, 10_000))))
        sqlite3_bind_int(statement, 3, Int32(max(0, offset)))
        var result: [FrameSample] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(FrameSample.self, from: payload(statement, column: 0))) }
        return result
    }
    private func page<T: Decodable>(_ type: T.Type, table: String, id: UUID, offset: Int, limit: Int = 1000) throws -> [T] {
        let ordering = table == "frames" ? "rowid" : (table == "hud_batches" ? "rowid" : "timestamp,id")
        let statement = try prepare("SELECT payload FROM \(table) WHERE session_id=? ORDER BY \(ordering) LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(limit))
        sqlite3_bind_int(statement, 3, Int32(offset))
        var result: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(type, from: payload(statement, column: 0))) }
        return result
    }
    private func rawPage(table: String, id: UUID, offset: Int, limit: Int = 1000) throws -> [Data] {
        let ordering = table == "frames" ? "rowid" : (table == "hud_batches" ? "rowid" : "timestamp,id")
        let statement = try prepare("SELECT payload FROM \(table) WHERE session_id=? ORDER BY \(ordering) LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(limit))
        sqlite3_bind_int(statement, 3, Int32(offset))
        var result: [Data] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(payload(statement, column: 0)) }
        return result
    }
    private func frameRowsPage(id: UUID, offset: Int, limit: Int = 1000) throws -> [(Int64, FrameSample)] {
        let statement = try prepare("SELECT rowid,payload FROM frames WHERE session_id=? ORDER BY rowid LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(limit))
        sqlite3_bind_int(statement, 3, Int32(offset))
        var rows: [(Int64, FrameSample)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((sqlite3_column_int64(statement, 0), try decode(FrameSample.self, from: payload(statement, column: 1))))
        }
        return rows
    }
    private func frameRowID(id: UUID, sessionID: UUID) throws -> Int64? {
        let statement = try prepare("SELECT rowid FROM frames WHERE id=? AND session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        bind(sessionID.uuidString, at: 2, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : nil
    }
    public func exportFramesCSV(id: UUID, to url: URL) async throws {
        let analysis = try frameAnalysis(id: id)
        let session = try sessions().first(where: { $0.id == id })
        var batchMap: [UUID: HUDBatchEvidence] = [:]
        while true {
            let batches = try page(HUDBatchEvidence.self, table: "hud_batches", id: id, offset: batchMap.count)
            if batches.isEmpty { break }
            for batch in batches { batchMap[batch.id] = batch }
        }
        var ranges: [(Int64, Int64, UUID)] = []
        for segment in analysis.segments {
            if let first = try frameRowID(id: segment.firstFrameID, sessionID: id),
               let last = try frameRowID(id: segment.lastFrameID, sessionID: id), first <= last {
                ranges.append((first, last, segment.id))
            }
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw StoreError.database("Cannot create CSV") }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try output.write(contentsOf: Data(SessionExporter.frameCSVHeader.utf8))
        var offset = 0
        while true {
            let rows = try frameRowsPage(id: id, offset: offset)
            if rows.isEmpty { break }
            let lines = rows.map { entry in
                let (row, frame) = entry
                let batch = frame.batchID.flatMap { batchMap[$0] }
                return SessionExporter.frameCSVRow(frame, segmentID: ranges.first(where: { row >= $0.0 && row <= $0.1 })?.2,
                                                   game: session?.gameIdentity, batch: batch)
            }
            try output.write(contentsOf: Data(lines.joined().utf8))
            offset += rows.count
            await Task.yield()
        }
    }
    public func exportSamplesCSV(id: UUID, to url: URL) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw StoreError.database("Cannot create CSV") }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try output.write(contentsOf: Data(SessionExporter.metricCSVHeader.utf8))
        let game = try sessions().first(where: { $0.id == id })?.gameIdentity
        var offset = 0
        while true {
            let samples = try page(MetricSample.self, table: "samples", id: id, offset: offset)
            if samples.isEmpty { break }
            try output.write(contentsOf: Data(samples.map { SessionExporter.metricCSVRow($0, game: game) }.joined().utf8))
            offset += samples.count
            await Task.yield()
        }
    }
    public func exportSessionJSON(id: UUID, to url: URL) async throws {
        guard let session = try sessions().first(where: { $0.id == id }) else { throw StoreError.sessionMissing }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw StoreError.database("Cannot create JSON") }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        func write(_ string: String) throws { try output.write(contentsOf: Data(string.utf8)) }
        try write("{\"session\":")
        try output.write(contentsOf: encoder.encode(session))
        for (name, table) in [("samples", "samples"), ("markers", "markers"), ("issues", "issues"), ("frames", "frames"), ("scenes", "scenes"), ("hudBatches", "hud_batches")] {
            try write(",\"\(name)\":[")
            var offset = 0
            var first = true
            while true {
                let values = try rawPage(table: table, id: id, offset: offset)
                if values.isEmpty { break }
                for value in values {
                    if !first { try write(",") }
                    try output.write(contentsOf: value)
                    first = false
                }
                offset += values.count
                await Task.yield()
            }
            try write("]")
        }
        let method = SessionSnapshot(session: session, samples: [], markers: [], issues: []).frameStatisticsMethod
        try write(",\"frameStatisticsMethod\":")
        try output.write(contentsOf: encoder.encode(method))
        try write(",\"frameAnalysis\":")
        try output.write(contentsOf: encoder.encode(try frameAnalysis(id: id)))
        try write("}\n")
    }
    public func addMarker(_ marker: EventMarker) throws {
        try requireOpen(marker.sessionID)
        let statement = try prepare("INSERT INTO markers(id,session_id,timestamp,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(marker.id.uuidString, at: 1, to: statement)
        bind(marker.sessionID.uuidString, at: 2, to: statement)
        sqlite3_bind_double(statement, 3, marker.wallTime.timeIntervalSince1970)
        try bind(encode(marker), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func addIssue(_ issue: CollectorIssue) throws {
        let statement = try prepare("INSERT INTO issues(id,session_id,timestamp,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(issue.id.uuidString, at: 1, to: statement)
        bind(issue.sessionID.uuidString, at: 2, to: statement)
        sqlite3_bind_double(statement, 3, issue.wallTime.timeIntervalSince1970)
        try bind(encode(issue), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func appendHUDLogSources(_ sources: [HUDLogSource]) throws {
        guard !sources.isEmpty else { return }
        for sessionID in Set(sources.map(\.sessionID)) { try requireOpen(sessionID) }
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("INSERT INTO hud_log_sources(id,session_id,file_number,generation,timestamp,payload) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            for source in sources {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                bind(source.id.uuidString, at: 1, to: statement)
                bind(source.sessionID.uuidString, at: 2, to: statement)
                if let number = source.fileNumber { sqlite3_bind_int64(statement, 3, Int64(number)) }
                else { sqlite3_bind_null(statement, 3) }
                if let generation = source.generation { sqlite3_bind_int64(statement, 4, Int64(generation)) }
                else { sqlite3_bind_null(statement, 4) }
                sqlite3_bind_double(statement, 5, source.observedAt.timeIntervalSince1970)
                try bind(encode(source), at: 6, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func hudLogSources(id: UUID) throws -> [HUDLogSource] {
        let statement = try prepare("SELECT payload FROM hud_log_sources WHERE session_id=? ORDER BY timestamp,id")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        var result: [HUDLogSource] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(HUDLogSource.self, from: payload(statement, column: 0))) }
        return result
    }
    /// Diagnostic log health after a session is sealed. Deliberately separate
    /// from `samples` so a finished session cannot grow.
    public func appendLogMonitor(_ records: [LogMonitorRecord]) throws {
        guard !records.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("INSERT INTO log_monitor(id,monitor_run,session_id,timestamp,payload) VALUES(?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            for record in records {
                sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                bind(record.id.uuidString, at: 1, to: statement)
                bind(record.monitorRunID.uuidString, at: 2, to: statement)
                if let sessionID = record.sessionID { bind(sessionID.uuidString, at: 3, to: statement) }
                else { sqlite3_bind_null(statement, 3) }
                sqlite3_bind_double(statement, 4, record.observedAt.timeIntervalSince1970)
                try bind(encode(record), at: 5, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func logMonitorRecords(monitorRun: UUID) throws -> [LogMonitorRecord] {
        let statement = try prepare("SELECT payload FROM log_monitor WHERE monitor_run=? ORDER BY timestamp,id")
        defer { sqlite3_finalize(statement) }
        bind(monitorRun.uuidString, at: 1, to: statement)
        var result: [LogMonitorRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(LogMonitorRecord.self, from: payload(statement, column: 0))) }
        return result
    }
    public func integrityCheck() throws -> String {
        let statement = try prepare("PRAGMA integrity_check")
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows.isEmpty ? "unknown" : rows.joined(separator: "; ")
    }
    public func foreignKeyViolations() throws -> Int {
        let statement = try prepare("PRAGMA foreign_key_check")
        defer { sqlite3_finalize(statement) }
        var count = 0
        while sqlite3_step(statement) == SQLITE_ROW { count += 1 }
        return count
    }
    public func sessions() throws -> [SessionRecord] {
        let statement = try prepare("SELECT payload FROM sessions ORDER BY started DESC")
        defer { sqlite3_finalize(statement) }
        var result: [SessionRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(SessionRecord.self, from: payload(statement, column: 0))) }
        return result
    }
    public func snapshot(id: UUID) throws -> SessionSnapshot {
        guard let session = try sessions().first(where: { $0.id == id }) else { throw StoreError.sessionMissing }
        let samplesQuery = try prepare("SELECT payload FROM samples WHERE session_id=? ORDER BY timestamp,id")
        defer { sqlite3_finalize(samplesQuery) }
        bind(id.uuidString, at: 1, to: samplesQuery)
        var samples: [MetricSample] = []
        while sqlite3_step(samplesQuery) == SQLITE_ROW { samples.append(try decode(MetricSample.self, from: payload(samplesQuery, column: 0))) }
        let markersQuery = try prepare("SELECT payload FROM markers WHERE session_id=? ORDER BY timestamp")
        defer { sqlite3_finalize(markersQuery) }
        bind(id.uuidString, at: 1, to: markersQuery)
        var markers: [EventMarker] = []
        while sqlite3_step(markersQuery) == SQLITE_ROW { markers.append(try decode(EventMarker.self, from: payload(markersQuery, column: 0))) }
        let issuesQuery = try prepare("SELECT payload FROM issues WHERE session_id=? ORDER BY timestamp")
        defer { sqlite3_finalize(issuesQuery) }
        bind(id.uuidString, at: 1, to: issuesQuery)
        var issues: [CollectorIssue] = []
        while sqlite3_step(issuesQuery) == SQLITE_ROW { issues.append(try decode(CollectorIssue.self, from: payload(issuesQuery, column: 0))) }
        let framesQuery = try prepare("SELECT payload FROM frames WHERE session_id=? ORDER BY rowid")
        defer { sqlite3_finalize(framesQuery) }
        bind(id.uuidString, at: 1, to: framesQuery)
        var frames: [FrameSample] = []
        while sqlite3_step(framesQuery) == SQLITE_ROW { frames.append(try decode(FrameSample.self, from: payload(framesQuery, column: 0))) }
        let scenesQuery = try prepare("SELECT payload FROM scenes WHERE session_id=? ORDER BY timestamp")
        defer { sqlite3_finalize(scenesQuery) }
        bind(id.uuidString, at: 1, to: scenesQuery)
        var scenes: [SceneSegment] = []
        while sqlite3_step(scenesQuery) == SQLITE_ROW { scenes.append(try decode(SceneSegment.self, from: payload(scenesQuery, column: 0))) }
        let batchesQuery = try prepare("SELECT payload FROM hud_batches WHERE session_id=? ORDER BY rowid")
        defer { sqlite3_finalize(batchesQuery) }
        bind(id.uuidString, at: 1, to: batchesQuery)
        var batches: [HUDBatchEvidence] = []
        while sqlite3_step(batchesQuery) == SQLITE_ROW { batches.append(try decode(HUDBatchEvidence.self, from: payload(batchesQuery, column: 0))) }
        let analysis = try Self.readSealedFrameAnalysis(db, id: id)
        return SessionSnapshot(session: session, samples: samples, markers: markers, issues: issues,
                               frames: frames, scenes: scenes, hudBatches: batches, frameAnalysis: analysis)
    }
    public func recoverInterruptedSessions() throws {
        for var session in try sessions() where session.state == .recording || session.state == .preparing || session.state == .stopping {
            session.state = .failed; session.endedAt = Date(); session.stopReason = "App exited before recording finished"
            try saveSession(session)
        }
    }
    public func sampleCount(id: UUID) throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM samples WHERE session_id=?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }
}
