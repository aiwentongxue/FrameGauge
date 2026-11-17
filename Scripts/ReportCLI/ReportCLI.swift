import Foundation
import FrameGaugeCore

@main
struct ReportCLI {
    static func main() async throws {
        var dbPath = ProcessInfo.processInfo.environment["FRAMEGAUGE_ANALYTICS_DB"] ?? ""
        var sessionPrefix: String?
        var output = FileManager.default.currentDirectoryPath + "/report.png"
        var theme = ReportTheme.darkProfessional
        var width = 3840
        var mode = "report"
        var includeTechnical = false
        var comparePrefixes: [String]?
        let args = Array(CommandLine.arguments.dropFirst())
        var index = 0
        while index < args.count {
            let arg = args[index]
            func next() -> String { index += 1; return index < args.count ? args[index] : "" }
            switch arg {
            case "--db": dbPath = next()
            case "--session": sessionPrefix = next()
            case "--out": output = next()
            case "--theme": theme = next() == "light" ? .lightMinimal : .darkProfessional
            case "--width": width = Int(next()) ?? 3840
            case "--mode": mode = next()
            case "--technical": includeTechnical = true
            case "--sessions": comparePrefixes = next().split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            default: break
            }
            index += 1
        }
        guard !dbPath.isEmpty else {
            FileHandle.standardError.write(Data("missing --db or FRAMEGAUGE_ANALYTICS_DB\n".utf8))
            exit(2)
        }
        let url = URL(fileURLWithPath: (dbPath as NSString).expandingTildeInPath)
        let service = try AnalyticsQueryService(url: url)
        let history = try await service.history()
        if let comparePrefixes {
            let selected = try comparePrefixes.map { prefix -> SessionHistoryItem in
                guard let item = history.first(where: { $0.session.id.uuidString.lowercased().hasPrefix(prefix.lowercased()) }) else {
                    throw NSError(domain: "FrameGaugeReportCLI", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "session not found: \(prefix)"])
                }
                return item
            }
            var analytics: [SessionAnalytics] = []
            for item in selected {
                analytics.append(try await service.analytics(sessionID: item.session.id))
            }
            let comparison = BenchmarkComparisonEngine.compare(analytics)
            let report = ComparisonReportBuilder.make(comparison)
            let outputURL = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
            try await MainActor.run {
                try ComparisonReportPNGRenderer.render(report, columns: comparison.columns, to: outputURL,
                                                        width: width, theme: theme)
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "columns": comparison.columns.map { $0.name },
                "rows": comparison.rows.count,
                "warnings": comparison.warnings,
                "output": outputURL.path,
                "width": width
            ], options: [.sortedKeys])
            print(String(data: data, encoding: .utf8)!)
            return
        }
        let chosen = history.first { item in
            sessionPrefix == nil || item.session.id.uuidString.lowercased().hasPrefix(sessionPrefix!.lowercased())
        }
        guard let chosen else {
            FileHandle.standardError.write(Data("session not found; available:\n".utf8))
            for item in history {
                let line = "\(item.session.id.uuidString.prefix(8)) \(item.displayName) frames=\(item.frameCount) eligible=\(item.eligibleFrames ?? -1) segments=\(item.segmentCount)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            exit(3)
        }
        let started = Date()
        let analytics = try await service.analytics(sessionID: chosen.session.id)
        let scope = analytics.defaultScope
        let statistics = analytics.statistics(for: scope)
        let chartStarted = Date()
        let frameChart = try await service.frameChart(sessionID: chosen.session.id, scope: scope,
                                                      axisMode: .relativeTime, longThresholdMS: 33.33, viewport: nil)
        let metrics = try await service.metricChartSeries(sessionID: chosen.session.id)
        let preparedAt = Date()
        let outputURL = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
        let modeValue = mode
        try await MainActor.run {
            if modeValue == "report" {
                let options = ReportOptions(theme: theme, includeTechnicalSources: includeTechnical)
                let report = BenchmarkReportBuilder.makeReport(
                    analytics: analytics, scope: scope, statistics: statistics,
                    frameChart: frameChart, metricSeries: metrics, options: options)
                try ReportPNGRenderer.render(report, to: outputURL, width: width, includeCharts: true)
            } else {
                let target: ChartExportService.Target
                switch modeValue {
                case "fps": target = .fps
                case "frameTime": target = .frameTime
                case "utilization": target = .utilization
                case "power": target = .power
                case "memory": target = .memory
                case "windowFPS": target = .windowFPS
                default: target = .fps
                }
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: statistics,
                                              frameChart: frameChart, metricSeries: metrics,
                                              target: target, theme: theme, width: width, to: outputURL)
            }
        }
        let finished = Date()
        let result: [String: Any] = [
            "session": chosen.session.id.uuidString,
            "game": chosen.displayName,
            "scope": scope.label,
            "rawFrames": chosen.frameCount,
            "validFrames": statistics?.validCount ?? 0,
            "averageFPS": statistics?.averageFPS ?? -1,
            "onePercentLow": statistics?.onePercentLowFPS ?? -1,
            "p99MS": statistics?.p99MS ?? -1,
            "chartPoints": frameChart.totalPlotPoints,
            "chartRuns": frameChart.runs.count,
            "metricSeries": metrics.count,
            "loadSeconds": preparedAt.timeIntervalSince(started),
            "renderSeconds": finished.timeIntervalSince(preparedAt),
            "totalSeconds": finished.timeIntervalSince(started),
            "output": outputURL.path,
            "width": width
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(data: data, encoding: .utf8)!)
    }
}
