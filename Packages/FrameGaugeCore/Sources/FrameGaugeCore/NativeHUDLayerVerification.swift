import Foundation

/// The HUD supplies the frame intervals. The surrounding system observations
/// establish which native Metal configuration was active for that batch.
public struct NativeHUDLayerProof: Codable, Sendable {
    public let configuration: MetalLayerConfiguration
    public let firstObservation: Date
    public let lastObservation: Date
    public let hudEmittedAt: Date
}

struct NativeHUDLayerVerification {
    private var observations: [MetalWindowReading] = []
    var latestObservation: Date? { observations.last?.wallTime }

    mutating func observe(_ reading: MetalWindowReading) {
        if let latestObservation, reading.wallTime <= latestObservation { return }
        observations.append(reading)
        observations.removeAll { reading.wallTime.timeIntervalSince($0.wallTime) > 8 }
    }

    func proof(for batch: HUDFrameBatch, sessionStart: Date) -> NativeHUDLayerProof? {
        let duration = batch.intervalsMS.reduce(0) { $0 + max(0, $1) } / 1_000
        guard duration.isFinite, duration > 0, let emittedAt = batch.nativeEmittedAt else { return nil }
        let batchStart = emittedAt.addingTimeInterval(-duration)
        guard batchStart >= sessionStart,
              let first = observations.lastIndex(where: { $0.wallTime <= batchStart }),
              let last = observations.firstIndex(where: { $0.wallTime >= emittedAt }),
              first < last, let configuration = observations[first].unnamedConfiguration else { return nil }
        // The collector polls every second. A missed poll, different
        // configuration, or observation without a unique layer breaks proof.
        for index in (first + 1)...last {
            let reading = observations[index]
            guard reading.unnamedConfiguration == configuration,
                  reading.wallTime.timeIntervalSince(observations[index - 1].wallTime) <= 1.75 else { return nil }
        }
        return NativeHUDLayerProof(configuration: configuration, firstObservation: observations[first].wallTime,
                                   lastObservation: observations[last].wallTime, hudEmittedAt: emittedAt)
    }
}
