import Foundation

/// What one swipe decoded to.
public struct SwipeReading: Sendable, Equatable {
    /// The words the swipe may be, best first. The first is what the swipe
    /// commits.
    public var candidates: [SwipeCandidate] = []
    /// The best few of them, kept for the next swipe's look-back.
    public var readings: [SwipeCandidate] = []
    /// When this swipe made another reading of the previous one clearly more
    /// likely, that reading. `candidates` are then read after it.
    public var revisedPrevious: String?

    public init(candidates: [SwipeCandidate] = [], readings: [SwipeCandidate] = [], revisedPrevious: String? = nil) {
        self.candidates = candidates
        self.readings = readings
        self.revisedPrevious = revisedPrevious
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
    /// The gesture's best readings with their scores, the written word first,
    /// kept so the next swipe can weigh them again (look-back). Empty once the
    /// user has chosen a reading: a chosen word is never changed.
    var readings: [SwipeCandidate] = []
    /// The end of the document right after the insertion. The commit is only
    /// acted on while the document still ends this way.
    let contextTail: String
    /// The text before the insertion, whole, as it was read before it: the
    /// spaces the swipe added are not in it.
    let textBefore: String
    /// What learning the word returned, so deleting or swapping it takes that back.
    var receipt: LearnReceipt?

    static let tailLength = 128

    init(
        word: String, alternatives: [String], readings: [SwipeCandidate] = [],
        contextBefore: String?, insertsSpaces: Bool
    ) {
        self.word = word
        self.alternatives = alternatives
        self.readings = readings.first?.text == word ? readings : []
        inserted = Self.insertion(for: word, contextBefore: contextBefore, insertsSpaces: insertsSpaces)
        textBefore = contextBefore ?? ""
        contextTail = String((textBefore + inserted).suffix(Self.tailLength))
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

    /// The text before the word itself, as the engine learns it after: the
    /// text before the insertion and the space the swipe set before the word.
    var textBeforeWord: String {
        textBefore + (inserted.hasPrefix(" ") ? " " : "")
    }

    /// `text` without as many Unicode scalars at its end as `suffix` has.
    /// Trimming by scalars, not characters, keeps a conjunct that formed across
    /// the join (ক্ + ষ) from taking a letter of the text before with it.
    private static func dropping(scalarsOf suffix: String, from text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.dropLast(suffix.unicodeScalars.count)))
    }

    /// What the next swipe needs to weigh this word again: its readings and,
    /// for each, the text before the cursor as it would be had that reading
    /// been written. Nil unless the word is still exactly as the swipe left
    /// it, with its automatic space, at the end of `contextBefore`.
    func lookBack(contextBefore: String?) -> SwipeLookBackState? {
        guard readings.count > 1, endsWithAutomaticSpace, isIntact(contextBefore: contextBefore),
              let contextBefore,
              contextBefore.unicodeScalars.suffix(inserted.unicodeScalars.count).elementsEqual(inserted.unicodeScalars)
        else { return nil }
        let before = Self.dropping(scalarsOf: inserted, from: contextBefore)
        let leading = inserted.hasPrefix(" ") ? " " : ""
        return SwipeLookBackState(
            readings: readings,
            contexts: readings.map { before + leading + $0.text + " " })
    }

    /// The commit after `alternative` replaces the word: the old word takes
    /// the alternative's place in the list.
    func replacing(with alternative: String) -> SwipeCommit {
        let leading = inserted.hasPrefix(" ") ? " " : ""
        let trailing = inserted.hasSuffix(" ") && inserted.count > word.count ? " " : ""
        let replacement = leading + alternative + trailing
        let before = Self.dropping(scalarsOf: inserted, from: contextTail)
        return SwipeCommit(
            inserted: replacement, word: alternative,
            alternatives: alternatives.map { $0 == alternative ? word : $0 },
            contextTail: String((before + replacement).suffix(Self.tailLength)),
            textBefore: textBefore)
    }

    private init(inserted: String, word: String, alternatives: [String], contextTail: String, textBefore: String) {
        self.inserted = inserted
        self.word = word
        self.alternatives = alternatives
        self.contextTail = contextTail
        self.textBefore = textBefore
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
    /// Asks obadh-lm how well each word fits after a text. Nil when the model
    /// cannot say.
    typealias ContextScores = @Sendable (_ words: [String], _ before: String) -> [SwipeContextScore]?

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
    /// The contexts prepared for the swipe in progress, until its finger-up,
    /// and the work that prepares them, until the next preparation.
    private var prepared: [String] = []
    private var preparation: [DispatchWorkItem] = []
    /// How long the last delivered decode took on its queue, including the
    /// context scoring and, the first time, mapping the vocabulary.
    private(set) var lastDecodeSeconds: TimeInterval = 0

    init(lexiconURL: URL?, queue: DispatchQueue) {
        decoding = Decoding(url: lexiconURL)
        self.queue = queue
    }

    /// False when the vocabulary is not in the bundle.
    var isAvailable: Bool { decoding.url != nil }

    /// Whether a decode is still out.
    var hasPending: Bool { pending != nil }

    /// While the finger is still down, queues `prepare` for each of
    /// `contexts` (`SwipeLookBack.preparationOrder`), one item each, so the
    /// work that depends only on the text is done before the finger-up asks
    /// for it. The vocabulary is mapped first when it is not mapped. A decode
    /// whose contexts are these keeps the work queued ahead of it; any other
    /// decode drops it, and anything else that needs the queue first calls
    /// `cancelPreparation`.
    func prepare(contexts: [String], prepare: @escaping @Sendable (String) -> Void) {
        cancelPreparation()
        let items = Self.preparation(decoding: decoding, contexts: contexts, prepare: prepare)
        prepared = contexts
        preparation = items
        items.forEach { queue.async(execute: $0) }
    }

    /// The preparation's work items, built outside the main actor (see `work`).
    private nonisolated static func preparation(
        decoding: Decoding, contexts: [String], prepare: @escaping @Sendable (String) -> Void
    ) -> [DispatchWorkItem] {
        [DispatchWorkItem(block: TypingSignposts.queued("swipe_map") { _ = decoding.loaded() })]
            + contexts.map { context in DispatchWorkItem(block: TypingSignposts.queued("swipe_prepare") { prepare(context) }) }
    }

    /// Drops the preparation that has not started, even once its swipe's
    /// decode is queued; one already running finishes. Answers do not depend
    /// on it.
    func cancelPreparation() {
        preparation.forEach { $0.cancel() }
        preparation = []
        prepared = []
    }

    /// Decodes `trace` on the session's queue. `scores` runs there too.
    ///
    /// `before` is the text before the cursor. When it holds anything, the
    /// decoder's candidates are re-ranked by how well each follows it; in an
    /// empty field, or when `scores` has no answer, the decoder's own order
    /// stands. `previous` is the swipe before this one if it may still change.
    func decode(
        _ trace: [SwipePoint],
        geometry: SwipeKeyboardGeometry,
        limit: Int,
        before: String = "",
        previous: SwipeLookBackState? = nil,
        scores: @escaping ContextScores = { _, _ in nil },
        completion: @escaping @MainActor (SwipeReading) -> Void
    ) {
        finishPending()
        // The preparation queued ahead is this decode's own work when it was
        // for these contexts; otherwise it would only delay the decode. What
        // has not started stays cancellable: a key that comes before the
        // decode is done waits for the decode only, which then does just the
        // share of that work it needs.
        if prepared != SwipeLookBack.preparationOrder(before: before, previous: previous) {
            cancelPreparation()
        }
        prepared = []
        let job = Pending()
        job.completion = completion
        let work = Self.work(decoding: decoding, job: job, trace: trace, geometry: geometry,
                             limit: limit, before: before, previous: previous, scores: scores)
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
        decoding: Decoding, job: Pending, trace: [SwipePoint], geometry: SwipeKeyboardGeometry,
        limit: Int, before: String, previous: SwipeLookBackState?, scores: @escaping ContextScores
    ) -> DispatchWorkItem {
        DispatchWorkItem(block: TypingSignposts.queued("swipe_decode") {
            let started = DispatchTime.now().uptimeNanoseconds
            guard let decoder = decoding.loaded() else { return }
            let rescorer = SwipeContextRescorer()
            let pool = decoder.decode(trace, geometry: geometry, limit: max(limit, rescorer.poolSize))
            let reading = SwipeLookBack.read(
                pool, limit: limit, before: before, previous: previous, rescorer: rescorer, scores: scores)
            job.store(reading, seconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
        })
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
