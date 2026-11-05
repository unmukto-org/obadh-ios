#if DEBUG
import Foundation
import QuartzCore
import os

/// Opt-in request/handler timing. Nothing here measures physical presentation,
/// vibration onset or host paint. No key text, document text or coordinates saved.
@MainActor
final class TypingTiming {
    static let shared = TypingTiming()
    struct Origin: Sendable, Equatable { let session: UInt64; let contact: UInt64? }
    struct Event: Codable, Sendable {
        let sequence: UInt64
        let stage: String
        let time: Double
        let contact: UInt64?
        let hardwareTime: Double?
        let generation: Int?
        let detail: String?
        let suppressed: Bool?
        let frameTimestamp: Double?
        let targetTimestamp: Double?
    }
    struct Benchmark: Codable, Sendable {
        let iterations: Int
        let disabledNanosecondsPerCall: Double
        let enabledNanosecondsPerCall: Double
        let scope = "Synchronous recorder call only, not total instrumentation, UI, GPU, or export overhead"
    }
    struct Snapshot: Codable, Sendable {
        let schemaVersion = 1
        let session: UInt64
        let recordingID: String
        let capacity: Int
        let droppedEvents: UInt64
        let enabled: Bool
        let clock = "CACurrentMediaTime receipt/request timestamps; UITouch hardware timestamps recorded separately; frame timestamps are opportunities, not visibility"
        let uptimeAtStart: Double
        let mediaTimeAtStart: Double
        let recorderCalls: UInt64
        let recorderTotalSeconds: Double
        let recorderMaximumSeconds: Double
        let benchmark: Benchmark?
        let events: [Event]
    }

    private(set) var isEnabled = false
    private(set) var currentOrigin: Origin?
    private var session: UInt64 = 0
    private var recordingID = "not-started"
    private var nextContact: UInt64 = 0
    private var identities: [ObjectIdentifier: Origin] = [:]
    private var ring: [Event?] = []
    private var head = 0
    private var count = 0
    private var sequence: UInt64 = 0
    private var dropped: UInt64 = 0
    private var calls: UInt64 = 0
    private var totalCost = 0.0
    private var maximumCost = 0.0
    private var startUptime = 0.0
    private var startMediaTime = 0.0
    private var lastBenchmark: Benchmark?
    private var dumpNumber = 0
    private let exportQueue = DispatchQueue(label: "org.unmukto.obadh.typing-timing-export", qos: .utility)
    private let log = Logger(subsystem: "org.unmukto.obadh.keyboard", category: "typing-timing")
    let capacity: Int

    init(capacity: Int = 8192) { self.capacity = max(1, capacity) }

    func start() {
        session &+= 1
        recordingID = UUID().uuidString
        nextContact = 0; identities.removeAll(keepingCapacity: true); currentOrigin = nil
        ring = Array(repeating: nil, count: capacity)
        head = 0; count = 0; sequence = 0; dropped = 0
        calls = 0; totalCost = 0; maximumCost = 0; lastBenchmark = nil
        startUptime = ProcessInfo.processInfo.systemUptime
        startMediaTime = CACurrentMediaTime()
        isEnabled = true
        record("recording_start")
    }
    func stop() { record("recording_stop"); isEnabled = false; identities.removeAll(); currentOrigin = nil }

    func receiveDown(_ identity: ObjectIdentifier, hardwareTime: Double, receiptTime: Double? = nil) {
        guard isEnabled else { return }
        guard identities[identity] == nil else { return }
        // Real UIKit has few simultaneous fingers. Bound rejected contacts too.
        guard identities.count < 128 else { record("contact_capacity_exceeded"); return }
        nextContact &+= 1
        let origin = Origin(session: session, contact: nextContact)
        identities[identity] = origin
        record("touch_down", at: receiptTime, origin: origin, hardwareTime: hardwareTime)
    }
    func receiveEnd(_ identity: ObjectIdentifier, hardwareTime: Double, cancelled: Bool, receiptTime: Double? = nil) {
        guard isEnabled else { return }
        let origin = identities.removeValue(forKey: identity)
        withOrigin(origin) { record(cancelled ? "touch_cancel" : "touch_up", at: receiptTime, hardwareTime: hardwareTime) }
    }
    func cancelTracked(_ identity: ObjectIdentifier, origin: Origin?) {
        guard isEnabled, let origin, origin.session == session else { return }
        if identities[identity] == origin { identities.removeValue(forKey: identity) }
        record("tracking_cancel", origin: origin)
    }
    func captureOrigin() -> Origin? {
        isEnabled ? Origin(session: session, contact: currentOrigin?.contact) : nil
    }
    func origin(for identity: ObjectIdentifier) -> Origin? { isEnabled ? identities[identity] : nil }
    func push(_ origin: Origin?) -> Origin? {
        let old = currentOrigin
        if isEnabled { currentOrigin = origin?.session == session ? origin : nil }
        return old
    }
    func restore(_ origin: Origin?) { if isEnabled { currentOrigin = origin?.session == session ? origin : nil } }
    func withOrigin<T>(_ origin: Origin?, _ body: () -> T) -> T {
        let old = push(origin); defer { restore(old) }; return body()
    }
    func finishSuggestion(origin: Origin?, generation: Int, applied: Bool) {
        guard isEnabled, let origin, origin.session == session else { return }
        record("suggestion_generation_end", origin: origin, generation: generation, detail: applied ? "applied" : "stale_or_detached")
    }

    @inline(never)
    func record(_ stage: String, at timestamp: Double? = nil, origin: Origin? = nil, hardwareTime: Double? = nil,
                generation: Int? = nil, detail: String? = nil, suppressed: Bool? = nil,
                frameTimestamp: Double? = nil, targetTimestamp: Double? = nil) {
        guard isEnabled else { return }
        let start = CACurrentMediaTime()
        let owner = origin ?? currentOrigin
        // An async result from a previous recording must not contaminate this one.
        if let owner, owner.session != session { return }
        sequence &+= 1
        let event = Event(sequence: sequence, stage: stage, time: timestamp ?? start, contact: owner?.contact,
                          hardwareTime: hardwareTime, generation: generation, detail: detail, suppressed: suppressed,
                          frameTimestamp: frameTimestamp, targetTimestamp: targetTimestamp)
        if count < capacity { ring[(head + count) % capacity] = event; count += 1 }
        else { ring[head] = event; head = (head + 1) % capacity; dropped &+= 1 }
        let cost = CACurrentMediaTime() - start
        calls &+= 1; totalCost += cost; maximumCost = max(maximumCost, cost)
    }

    func snapshot() -> Snapshot {
        Snapshot(session: session, recordingID: recordingID, capacity: capacity, droppedEvents: dropped, enabled: isEnabled,
                 uptimeAtStart: startUptime, mediaTimeAtStart: startMediaTime,
                 recorderCalls: calls, recorderTotalSeconds: totalCost, recorderMaximumSeconds: maximumCost,
                 benchmark: lastBenchmark, events: (0..<count).compactMap { ring[(head + $0) % capacity] })
    }

    /// A separate recorder instance keeps the real trace intact. Microbenchmark
    /// includes loop/call overhead; it is not an observer-on/off UI experiment.
    func benchmark(iterations: Int = 20_000) -> Benchmark {
        let n = max(1, iterations), probe = TypingTiming(capacity: 256)
        let offStart = CACurrentMediaTime()
        for _ in 0..<n { probe.record("benchmark") }
        let off = CACurrentMediaTime() - offStart
        probe.start()
        let onStart = CACurrentMediaTime()
        for _ in 0..<n { probe.record("benchmark") }
        let on = CACurrentMediaTime() - onStart
        let result = Benchmark(iterations: n, disabledNanosecondsPerCall: off * 1e9 / Double(n),
                               enabledNanosecondsPerCall: on * 1e9 / Double(n))
        lastBenchmark = result
        return result
    }

    @discardableResult
    func dump(to directory: URL? = nil) -> URL? {
        guard let caches = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        dumpNumber += 1
        let url = caches.appendingPathComponent("obadh-debug", isDirectory: true)
            .appendingPathComponent("typing-timing-\(recordingID)-\(dumpNumber).json")
        let copy = snapshot(), log = self.log
        // Encoding and atomic disk writes happen only on explicit dump, off-main.
        exportQueue.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(copy).write(to: url, options: [.atomic])
                log.notice("OBADH-TIMING exported \(url.path, privacy: .public)")
            } catch { log.error("OBADH-TIMING export failed: \(String(describing: error), privacy: .public)") }
        }
        return url
    }
}
#endif
