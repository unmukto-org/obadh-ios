import Foundation
#if DEBUG
import os
import QuartzCore
#endif

/// Signpost intervals on the way from a key to what the keyboard shows, in
/// DEBUG builds: the key's handler on the main thread, each piece of work on
/// the engine queue (its wait in the queue, then its run), each engine call,
/// the hop back to the main thread, the suggestion bar's update and the next
/// frame after it. Release builds run the bare work; every function here then
/// passes its work through untouched.
///
/// Read them in Instruments (os_signpost) or with
/// `log stream --signpost --predicate 'category == "typing-path"'`; see
/// docs/typing-timing.md.
enum TypingSignposts {
    #if DEBUG
    static let signposter = OSSignposter(subsystem: "org.unmukto.obadh.keyboard", category: "typing-path")
    #endif

    /// An interval begun and not ended.
    struct Interval: @unchecked Sendable {
        #if DEBUG
        let name: StaticString
        let state: OSSignpostIntervalState
        #endif
    }

    static func begin(_ name: StaticString, _ detail: @autoclosure () -> String = "") -> Interval {
        #if DEBUG
        let id = signposter.makeSignpostID()
        let text = detail()
        return Interval(name: name, state: signposter.beginInterval(name, id: id, "\(text, privacy: .public)"))
        #else
        return Interval()
        #endif
    }

    static func end(_ interval: Interval) {
        #if DEBUG
        signposter.endInterval(interval.name, interval.state)
        #endif
    }

    static func event(_ name: StaticString, _ detail: @autoclosure () -> String = "") {
        #if DEBUG
        let text = detail()
        signposter.emitEvent(name, id: signposter.makeSignpostID(), "\(text, privacy: .public)")
        #endif
    }

    /// An engine call: the interval around it.
    @inline(__always)
    static func call<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        #if DEBUG
        let interval = begin(name)
        defer { end(interval) }
        #endif
        return try body()
    }

    /// Work about to be queued for the engine queue: an `engine_wait`
    /// interval from the moment it is queued until it starts (one never
    /// ended was cancelled), then an interval named `name` while it runs,
    /// with the same signpost ID.
    static func queued(_ name: StaticString, _ body: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        #if DEBUG
        let id = signposter.makeSignpostID()
        let label = "\(name)"
        let wait = Interval(name: "engine_wait", state: signposter.beginInterval("engine_wait", id: id, "\(label, privacy: .public)"))
        return {
            end(wait)
            let run = Interval(name: name, state: signposter.beginInterval(name, id: id))
            body()
            end(run)
        }
        #else
        return body
        #endif
    }

    /// An event at the next frame the main thread's display link sees after
    /// the call, with that frame's target time.
    @MainActor static func nextFrame(_ name: StaticString) {
        #if DEBUG && canImport(UIKit)
        FrameProbe.fire(name)
        #endif
    }
}

#if DEBUG && canImport(UIKit)
/// One display link callback, then gone.
@MainActor private final class FrameProbe: NSObject {
    private static var live: Set<FrameProbe> = []
    private let name: StaticString
    private var link: CADisplayLink?

    private init(name: StaticString) { self.name = name }

    static func fire(_ name: StaticString) {
        let probe = FrameProbe(name: name)
        let link = CADisplayLink(target: probe, selector: #selector(tick(_:)))
        probe.link = link
        live.insert(probe)
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        TypingSignposts.event(name, String(format: "target %.6f", link.targetTimestamp))
        link.invalidate()
        self.link = nil
        Self.live.remove(self)
    }
}
#endif
