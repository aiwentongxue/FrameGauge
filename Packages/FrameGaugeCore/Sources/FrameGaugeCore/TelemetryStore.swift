import Foundation
import SQLite3

public enum StoreError: Error, LocalizedError, Sendable {
    case database(String)
    case sessionMissing
    public var errorDescription: String? {
        switch self { case .database(let message): message; case .sessionMissing: "Session not found" }
    }
}

public actor TelemetryStore {
    public let url: URL
    nonisolated(unsafe) private var db: OpaquePointer?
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
            """)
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
        let statement = try prepare("INSERT OR REPLACE INTO sessions(id,started,state,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(session.id.uuidString, at: 1, to: statement)
        sqlite3_bind_double(statement, 2, session.startedAt.timeIntervalSince1970)
        bind(session.state.rawValue, at: 3, to: statement)
        try bind(encode(session), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func append(_ samples: [MetricSample]) throws {
        guard !samples.isEmpty else { return }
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
    public func saveScene(_ scene: SceneSegment) throws {
        let statement = try prepare("INSERT OR REPLACE INTO scenes(id,session_id,timestamp,payload) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(statement) }
        bind(scene.id.uuidString, at: 1, to: statement)
        bind(scene.sessionID.uuidString, at: 2, to: statement)
        sqlite3_bind_double(statement, 3, scene.startedAt.timeIntervalSince1970)
        try bind(encode(scene), at: 4, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database(String(cString: sqlite3_errmsg(db))) }
    }
    public func framePage(id: UUID, offset: Int, limit: Int = 1000) throws -> [FrameSample] {
        let statement = try prepare("SELECT payload FROM frames WHERE session_id=? ORDER BY timestamp,sequence LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(max(1, min(limit, 10_000))))
        sqlite3_bind_int(statement, 3, Int32(max(0, offset)))
        var result: [FrameSample] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(try decode(FrameSample.self, from: payload(statement, column: 0))) }
        return result
    }
    private func page<T: Decodable>(_ type: T.Type, table: String, id: UUID, offset: Int, limit: Int = 1000) throws -> [T] {
        let ordering = table == "frames" ? "timestamp,sequence,id" : "timestamp,id"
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
        let ordering = table == "frames" ? "timestamp,sequence,id" : "timestamp,id"
        let statement = try prepare("SELECT payload FROM \(table) WHERE session_id=? ORDER BY \(ordering) LIMIT ? OFFSET ?")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, at: 1, to: statement)
        sqlite3_bind_int(statement, 2, Int32(limit))
        sqlite3_bind_int(statement, 3, Int32(offset))
        var result: [Data] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(payload(statement, column: 0)) }
        return result
    }
    public func exportFramesCSV(id: UUID, to url: URL) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw StoreError.database("Cannot create CSV") }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try output.write(contentsOf: Data(SessionExporter.frameCSVHeader.utf8))
        var offset = 0
        while true {
            let frames = try page(FrameSample.self, table: "frames", id: id, offset: offset)
            if frames.isEmpty { break }
            try output.write(contentsOf: Data(frames.map(SessionExporter.frameCSVRow).joined().utf8))
            offset += frames.count
            await Task.yield()
        }
    }
    public func exportSamplesCSV(id: UUID, to url: URL) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw StoreError.database("Cannot create CSV") }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try output.write(contentsOf: Data(SessionExporter.metricCSVHeader.utf8))
        var offset = 0
        while true {
            let samples = try page(MetricSample.self, table: "samples", id: id, offset: offset)
            if samples.isEmpty { break }
            try output.write(contentsOf: Data(samples.map(SessionExporter.metricCSVRow).joined().utf8))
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
        for (name, table) in [("samples", "samples"), ("markers", "markers"), ("issues", "issues"), ("frames", "frames"), ("scenes", "scenes")] {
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
        try write("}\n")
    }
    public func addMarker(_ marker: EventMarker) throws {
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
        let framesQuery = try prepare("SELECT payload FROM frames WHERE session_id=? ORDER BY timestamp,sequence")
        defer { sqlite3_finalize(framesQuery) }
        bind(id.uuidString, at: 1, to: framesQuery)
        var frames: [FrameSample] = []
        while sqlite3_step(framesQuery) == SQLITE_ROW { frames.append(try decode(FrameSample.self, from: payload(framesQuery, column: 0))) }
        let scenesQuery = try prepare("SELECT payload FROM scenes WHERE session_id=? ORDER BY timestamp")
        defer { sqlite3_finalize(scenesQuery) }
        bind(id.uuidString, at: 1, to: scenesQuery)
        var scenes: [SceneSegment] = []
        while sqlite3_step(scenesQuery) == SQLITE_ROW { scenes.append(try decode(SceneSegment.self, from: payload(scenesQuery, column: 0))) }
        return SessionSnapshot(session: session, samples: samples, markers: markers, issues: issues, frames: frames, scenes: scenes)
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
