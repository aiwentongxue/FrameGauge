import XCTest
@testable import FrameGaugeCore
import Foundation

/// These tests only run when real sample databases are supplied via
/// environment variables, so the normal suite stays portable.
final class AnalyticsRealDataTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func database(_ key: String, fallback: String? = nil) throws -> URL {
        let path = env[key] ?? fallback ?? ""
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("未提供 \(key) 真实样本数据库")
        }
        return URL(fileURLWithPath: path)
    }

    func testMainLibraryRealSessions() async throws {
        let url = try database("FRAMEGAUGE_ANALYTICS_DB",
                               fallback: NSHomeDirectory() + "/Library/Application Support/com.iven.framegauge/telemetry.sqlite")
        let service = try AnalyticsQueryService(url: url)
        let history = try await service.history()
        print("REAL main history=\(history.count)")
        for item in history.prefix(8) {
            print("  \(item.session.gameIdentity?.displayName ?? item.session.target.name) frames=\(item.frameCount) eligible=\(item.eligibleFrames ?? -1) segments=\(item.segmentCount) level=\(item.evidenceLevel?.rawValue ?? "nil") window=\(item.hasWindowFPS)")
        }
        guard let zzz = history.first(where: { $0.frameCount == 5531 }) else {
            XCTFail("未找到 5531 帧的绝区零样本"); return
        }
        let started = CFAbsoluteTimeGetCurrent()
        let analytics = try await service.analytics(sessionID: zzz.id)
        print("REAL 99s analytics took \(CFAbsoluteTimeGetCurrent() - started)s level=\(analytics.analysis.level.rawValue) total=\(analytics.analysis.totalFrames) eligible=\(analytics.analysis.eligibleFrames) segments=\(analytics.analysis.segments.count) default=\(analytics.defaultScope.label) frameCount=\(analytics.defaultScope.frameCount ?? -1)")
        XCTAssertEqual(analytics.analysis.totalFrames, 5531)
        XCTAssertEqual(analytics.analysis.segments.count, 24)
        XCTAssertEqual(analytics.defaultScope.kind, .verifiedSegment)
        XCTAssertEqual(analytics.defaultScope.frameCount, 531)
        if let stats = analytics.statistics(for: analytics.defaultScope) {
            print("REAL 99s longest avg=\(stats.averageFPS) low=\(stats.onePercentLowFPS) p95=\(stats.p95MS) p99=\(stats.p99MS)")
            XCTAssertEqual(stats.validCount, 531)
        } else { XCTFail("缺少最长分段统计") }
        let chartStart = CFAbsoluteTimeGetCurrent()
        let chart = try await service.frameChart(sessionID: zzz.id, scope: analytics.defaultScope,
                                                 axisMode: .relativeTime, longThresholdMS: 33.33, maxPoints: 1600)
        print("REAL 99s chart took \(CFAbsoluteTimeGetCurrent() - chartStart)s points=\(chart.plottedPointCount) runs=\(chart.runs.count) gaps=\(chart.gaps.count) raw=\(chart.rawFrameCount) peak=\(chart.peakIntervalMS ?? -1)")
        XCTAssertLessThanOrEqual(chart.plottedPointCount, 1800)
        XCTAssertEqual(chart.rawFrameCount, 531)
        XCTAssertFalse(chart.isEmpty)
    }

    func testGenshinTenMinuteSample() async throws {
        let url = try database("FRAMEGAUGE_GENSHIN_DB",
                               fallback: FileManager.default.currentDirectoryPath + "/../../Samples/CrossOver25-Genshin-v032-Run1-10m-Verified/recording.sqlite")
        let service = try AnalyticsQueryService(url: url)
        let history = try await service.history()
        print("REAL genshin history=\(history.count)")
        for item in history.prefix(5) {
            print("  \(item.session.gameIdentity?.displayName ?? item.session.target.name) frames=\(item.frameCount) eligible=\(item.eligibleFrames ?? -1) segments=\(item.segmentCount) level=\(item.evidenceLevel?.rawValue ?? "nil")")
        }
        guard let genshin = history.max(by: { $0.frameCount < $1.frameCount }) else {
            XCTFail("样本库没有会话"); return
        }
        let started = CFAbsoluteTimeGetCurrent()
        let analytics = try await service.analytics(sessionID: genshin.id)
        print("REAL genshin analytics took \(CFAbsoluteTimeGetCurrent() - started)s total=\(analytics.analysis.totalFrames) eligible=\(analytics.analysis.eligibleFrames) segments=\(analytics.analysis.segments.count) longest=\(analytics.analysis.segments.map { $0.statistics.validCount }.max() ?? -1) default=\(analytics.defaultScope.label) frameCount=\(analytics.defaultScope.frameCount ?? -1)")
        XCTAssertEqual(analytics.analysis.totalFrames, 35961)
        XCTAssertEqual(analytics.analysis.eligibleFrames, 35601)
        XCTAssertEqual(analytics.analysis.segments.count, 20)
        XCTAssertEqual(analytics.analysis.segments.map { $0.statistics.validCount }.max(), 3596)
        XCTAssertEqual(genshin.eligibleFrames, analytics.analysis.eligibleFrames)
        XCTAssertEqual(genshin.segmentCount, analytics.analysis.segments.count)
        XCTAssertEqual(analytics.defaultScope.kind, .verifiedSegment)
        XCTAssertNil(analytics.analysis.fullStatistics)
        let chartStart = CFAbsoluteTimeGetCurrent()
        let chart = try await service.frameChart(sessionID: genshin.id, scope: analytics.defaultScope,
                                                 axisMode: .relativeTime, longThresholdMS: 33.33, maxPoints: 1600)
        print("REAL genshin chart took \(CFAbsoluteTimeGetCurrent() - chartStart)s points=\(chart.plottedPointCount) runs=\(chart.runs.count) gaps=\(chart.gaps.count) raw=\(chart.rawFrameCount)")
        XCTAssertLessThanOrEqual(chart.plottedPointCount, 1800)
        XCTAssertEqual(chart.rawFrameCount, 3596)
        XCTAssertFalse(chart.isEmpty)
        // 选区统计必须来自原始帧，不得来自降采样点
        let selection = try await service.selectedRangeStatistics(sessionID: genshin.id, startSequence: 0, endSequence: 0)
        XCTAssertNil(selection.statistics)
        let first = try XCTUnwrap(analytics.analysis.segments.first)
        let selected = try await service.selectedRangeStatistics(sessionID: genshin.id, startSequence: first.firstSequence,
                                                                 endSequence: first.lastSequence, segmentID: first.id)
        print("REAL genshin selection valid=\(selected.statistics?.validCount ?? -1) raw=\(selected.rawFrameCount) gaps=\(selected.gapCount)")
        XCTAssertEqual(selected.statistics?.validCount, first.statistics.validCount)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appendingPathComponent("recording.sqlite")
        try FileManager.default.copyItem(at: url, to: copy)
        let store = try TelemetryStore(url: copy)
        let json = directory.appendingPathComponent("export.json")
        let csv = directory.appendingPathComponent("frames.csv")
        try await store.exportSessionJSON(id: genshin.id, to: json)
        try await store.exportFramesCSV(id: genshin.id, to: csv)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let exported = try decoder.decode(SessionSnapshot.self, from: Data(contentsOf: json)).frameAnalysis
        XCTAssertEqual(exported.version, analytics.analysis.version)
        XCTAssertEqual(exported.eligibleFrames, analytics.analysis.eligibleFrames)
        XCTAssertEqual(exported.segments.map(\.id), analytics.analysis.segments.map(\.id))
        XCTAssertEqual(exported.segments.map(\.statistics.onePercentLowFPS),
                       analytics.analysis.segments.map(\.statistics.onePercentLowFPS))
        let csvRows = try String(contentsOf: csv, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(csvRows.count - 1, analytics.analysis.totalFrames)
        XCTAssertEqual(csvRows.dropFirst().filter { $0.contains(",\"true\",") }.count, analytics.analysis.eligibleFrames)
    }
}
