import Foundation

/// What one swipe decoded to.
public struct SwipeReading: Sendable, Equatable {
    /// The words the swipe may be, best first: the decoder's own order. The
    /// first is what the swipe commits.
    public var candidates: [SwipeCandidate] = []

    public init(candidates: [SwipeCandidate] = []) {
        self.candidates = candidates
    }
}

/// What a swipe put into the document, remembered until the next edit so that
/// backspace can take the whole word back and the suggestion bar can swap it
/// for another reading of the same gesture.
struct SwipeCommit: Equatable {
    /// Exactly the text inserted, spaces included.
    let inserted: String
    let word: String
    /// Other readings of the gesture, best first.
    var alternatives: [String]
    /// The end of the document right after the insertion. The commit is only
    /// acted on while the document still ends this way.
    let contextTail: String
    /// What learning the word returned, so deleting or swapping it takes that back.
    var receipt: LearnReceipt?

    static let tailLength = 128

    init(word: String, alternatives: [String], contextBefore: String?, insertsSpaces: Bool) {
        self.word = word
        self.alternatives = alternatives
        inserted = Self.insertion(for: word, contextBefore: contextBefore, insertsSpaces: insertsSpaces)
        contextTail = String(((contextBefore ?? "") + inserted).suffix(Self.tailLength))
    }

    /// A swiped word is a whole word: it is set off from the text before it,
    /// and followed by a space so the next word can begin at once.
    static func insertion(for word: String, contextBefore: String?, insertsSpaces: Bool) -> String {
        guard insertsSpaces else { return word }
        let needsLeadingSpace = contextBefore?.last.map { !$0.isWhitespace } ?? false
        return (needsLeadingSpace ? " " : "") + word + " "
    }

    /// Punctuation that belongs to the word before it. The space after a
    /// swiped word was a guess that another word follows; when one of these
    /// follows instead, the space goes.
    static func attachesToPrecedingWord(_ symbol: String) -> Bool {
        ["\u{0964}", ".", ",", "?", "!", ";", ")"].contains(symbol)
    }

    /// Whether the swipe left a space of its own at the end.
    var endsWithAutomaticSpace: Bool { inserted.hasSuffix(" ") && inserted != " " }

    /// Whether the document still ends with what the swipe inserted.
    func isIntact(contextBefore: String?) -> Bool {
        guard let contextBefore else { return false }
        return String(contextBefore.suffix(Self.tailLength)) == contextTail
    }

    /// The text before the swiped word, spaces it added excluded.
    var textBefore: String {
        String(contextTail.dropLast(inserted.count))
    }

    /// The commit after `alternative` replaces the word: the old word takes
    /// the alternative's place in the list.
    func replacing(with alternative: String) -> SwipeCommit {
        let leading = inserted.hasPrefix(" ") ? " " : ""
        let trailing = inserted.hasSuffix(" ") && inserted.count > word.count ? " " : ""
        let replacement = leading + alternative + trailing
        let before = String(contextTail.dropLast(inserted.count))
        return SwipeCommit(
            inserted: replacement, word: alternative,
            alternatives: alternatives.map { $0 == alternative ? word : $0 },
            contextTail: String((before + replacement).suffix(Self.tailLength)))
    }

    private init(inserted: String, word: String, alternatives: [String], contextTail: String) {
        self.inserted = inserted
        self.word = word
        self.alternatives = alternatives
        self.contextTail = contextTail
    }
}

/// Runs swipe decodes off the main thread and hands each result back on it, in
/// order.
///
/// A decode takes about a millisecond, far less than the gap before the next
/// touch, but nothing may ever be typed ahead of a swiped word. So any input
/// that arrives while a decode is still out calls `finishPending`, which waits
/// for it and delivers its result first.
@MainActor
final class SwipeTypingSession {
    private final class Decoding: @unchecked Sendable {
        private let lock = NSLock()
        private var decoder: SwipeDecoder?
        private var attempted = false
        let url: URL?

        init(url: URL?) { self.url = url }

        /// The vocabulary is mapped the first time a swipe needs it.
        func loaded() -> SwipeDecoder? {
            lock.lock()
            defer { lock.unlock() }
            if !attempted {
                attempted = true
                decoder = url.flatMap { try? SwipeLexicon(contentsOf: $0) }.map { SwipeDecoder(lexicon: $0) }
            }
            return decoder
        }
    }

    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = SwipeReading()
        private var elapsed: TimeInterval = 0
        var work: DispatchWorkItem?
        var completion: (@MainActor (SwipeReading) -> Void)?

        func store(_ reading: SwipeReading, seconds: TimeInterval) {
            lock.lock()
            stored = reading
            elapsed = seconds
            lock.unlock()
        }

        func seconds() -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return elapsed
        }

        func result() -> SwipeReading {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private let decoding: Decoding
    private let queue: DispatchQueue
    private var pending: Pending?
    /// How long the last delivered decode took on its queue, including, the
    /// first time, mapping the vocabulary.
    private(set) var lastDecodeSeconds: TimeInterval = 0

    init(lexiconURL: URL?, queue: DispatchQueue) {
        decoding = Decoding(url: lexiconURL)
        self.queue = queue
    }

    /// False when the vocabulary is not in the bundle.
    var isAvailable: Bool { decoding.url != nil }

    /// Decodes `trace` on the session's queue. The decoder's own order is the
    /// result: its first reading is what the swipe commits.
    func decode(
        _ trace: [SwipePoint],
        geometry: SwipeKeyboardGeometry,
        limit: Int,
        completion: @escaping @MainActor (SwipeReading) -> Void
    ) {
        finishPending()
        let job = Pending()
        job.completion = completion
        let work = Self.work(decoding: decoding, job: job, trace: trace, geometry: geometry, limit: limit)
        job.work = work
        pending = job
        queue.async(execute: work)
        work.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.deliver(job) }
        }
    }

    /// The decode itself. Built outside the main actor: a closure written
    /// inside a main-actor method is taken to run there, and the runtime stops
    /// the process when it finds it on another queue.
    private nonisolated static func work(
        decoding: Decoding, job: Pending, trace: [SwipePoint], geometry: SwipeKeyboardGeometry, limit: Int
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            let started = DispatchTime.now().uptimeNanoseconds
            guard let decoder = decoding.loaded() else { return }
            let candidates = decoder.decode(trace, geometry: geometry, limit: limit)
            job.store(SwipeReading(candidates: candidates),
                      seconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
        }
    }

    /// Waits for a decode that is still out and delivers its result now.
    func finishPending() {
        guard let job = pending else { return }
        job.work?.wait()
        deliver(job)
    }

    /// Drops a decode that is still out; its result is never delivered.
    func cancelPending() {
        pending?.work?.cancel()
        pending?.completion = nil
        pending = nil
    }

    private func deliver(_ job: Pending) {
        guard let completion = job.completion else { return }
        job.completion = nil
        if pending === job { pending = nil }
        lastDecodeSeconds = job.seconds()
        completion(job.result())
    }
}
