import Foundation

@objc public protocol PowerMetricsXPC {
    func start(_ reply: @escaping (Bool, String?) -> Void)
    func stop(_ reply: @escaping () -> Void)
    func drain(_ reply: @escaping (Data, String?) -> Void)
}

public struct PowerMetricReading: Codable, Sendable {
    public let metric: MetricID
    public let value: Double
    public let unit: String
    public let sourceKey: String
    public init(metric: MetricID, value: Double, unit: String, sourceKey: String) {
        self.metric = metric; self.value = value; self.unit = unit; self.sourceKey = sourceKey
    }
}

public enum PowerMetricsParser {
    public static func parse(_ plist: Data) -> [PowerMetricReading] {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) else { return [] }
        var readings: [PowerMetricReading] = []
        func visit(_ item: Any, path: String) {
            if let dictionary = item as? [String: Any] {
                for (key, value) in dictionary { visit(value, path: path.isEmpty ? key : "\(path).\(key)") }
            } else if let array = item as? [Any] {
                for (index, value) in array.enumerated() { visit(value, path: "\(path)[\(index)]") }
            } else if let number = item as? NSNumber {
                let metric: MetricID? = switch path.lowercased() {
                case "processor.cpu_power": .cpuPower
                case "processor.gpu_power": .gpuPower
                default: nil
                }
                guard let metric else { return }
                // powermetrics reports subsystem power in mW and frequency in MHz.
                let value = metric.unit == "W" ? number.doubleValue / 1000 : number.doubleValue
                if value.isFinite && value >= 0 { readings.append(PowerMetricReading(metric: metric, value: value, unit: metric.unit, sourceKey: path)) }
            }
        }
        visit(root, path: "")
        return readings
    }
}
