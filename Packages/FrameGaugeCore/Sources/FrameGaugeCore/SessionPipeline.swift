import Foundation

/// Serializes HUD batches from the log reader into the recording actor. One
/// consumer preserves log order; `close()` plus `drain()` gives stop a
/// deterministic cut-off instead of a sleep.
public final class FrameIngestQueue: @unchecked Sendable {
    public struct Item: Sendable {
        public let batch: HUDFrameBatch
        public let process: ProcessIdentity
        public let sourceID: String
        public init(batch: HUDFrameBatch, process: ProcessIdentity, sourceID: String) {
            self.batch = batch; self.process = process; self.sourceID = sourceID
        }
    }

    private let lock = NSLock()
    private var pending: [Item] = []
    private var consumerRunning = false
    private var inFlight = false
    private var closed = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var delivered = 0
    private var droppedAfterClose = 0
    private let handler: @Sendable (Item) async -> Void

    public init(handler: @escaping @Sendable (Item) async -> Void) { self.handler = handler }

    public func post(_ item: Item) {
        lock.lock()
        guard !closed else {
            droppedAfterClose += 1
            lock.unlock()
            return
        }
        pending.append(item)
        let start = !consumerRunning
        if start { consumerRunning = true }
        lock.unlock()
        if start { Task { await self.consume() } }
    }

    /// Async-safe: lock work happens in synchronous helpers so no lock is held
    /// across an `await`.
    private func consume() async {
        while let item = takeNext() {
            await handler(item)
            finishItem()
        }
    }

    private func takeNext() -> Item? {
        lock.lock()
        if pending.isEmpty {
            consumerRunning = false
            let waiters = drainWaiters
            drainWaiters = []
            lock.unlock()
            waiters.forEach { $0.resume() }
            return nil
        }
        let item = pending.removeFirst()
        inFlight = true
        lock.unlock()
        return item
    }

    private func finishItem() {
        lock.lock()
        inFlight = false
        delivered += 1
        lock.unlock()
    }

    public func close() {
        lock.lock(); closed = true; lock.unlock()
    }

    /// Returns once every accepted batch has been handed to the coordinator.
    public func drain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enqueueDrainWaiter(continuation)
        }
    }

    private func enqueueDrainWaiter(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if pending.isEmpty && !inFlight && !consumerRunning {
            lock.unlock(); continuation.resume(); return
        }
        drainWaiters.append(continuation)
        lock.unlock()
    }

    public var statistics: (delivered: Int, queued: Int, droppedAfterClose: Int) {
        lock.lock(); defer { lock.unlock() }
        return (delivered, pending.count, droppedAfterClose)
    }
}

/// Holds HUD batches produced by a controlled launch until the recorder has a
/// session. Batches are delivered synchronously in arrival order on attach.
public final class HUDBatchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var buffer: [HUDFrameBatch] = []
    private var sink: (@Sendable (HUDFrameBatch) -> Void)?
    public init() {}
    public func post(_ batch: HUDFrameBatch) {
        lock.lock()
        guard ready, let sink else { buffer.append(batch); lock.unlock(); return }
        lock.unlock()
        sink(batch)
    }
    public func attach(_ sink: @escaping @Sendable (HUDFrameBatch) -> Void) {
        lock.lock()
        self.sink = sink; ready = true
        let pending = buffer; buffer = []
        lock.unlock()
        pending.forEach(sink)
    }
    public func close() {
        lock.lock(); ready = false; sink = nil; buffer = []; lock.unlock()
    }
    public var queued: Int { lock.lock(); defer { lock.unlock() }; return buffer.count }
}

/// Health readings taken after a session has been sealed. They are stored in a
/// diagnostic table so a finished performance session cannot change.
public struct LogMonitorRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let monitorRunID: UUID
    public let sessionID: UUID?
    public let observedAt: Date
    public let path: String
    public let fileNumber: UInt64
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let growthBytesPerSecond: Double
    public let volumeFreeBytes: UInt64
    public let alert: ExternalLogAlert
    public let windowSeconds: Double
    public init(monitorRunID: UUID, sessionID: UUID?, path: String, health: ExternalLogHealth) {
        id = UUID(); self.monitorRunID = monitorRunID; self.sessionID = sessionID
        observedAt = health.observedAt; self.path = path; fileNumber = health.fileNumber
        logicalBytes = health.logicalBytes; allocatedBytes = health.allocatedBytes
        growthBytesPerSecond = health.growthBytesPerSecond; volumeFreeBytes = health.volumeFreeBytes
        alert = health.alert; windowSeconds = health.windowSeconds
    }
}
