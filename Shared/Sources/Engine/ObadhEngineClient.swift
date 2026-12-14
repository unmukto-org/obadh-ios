import Foundation
import ObadhBridge

/// The engine's C ABI (version 4, the vendored `obadh.h`).
///
/// Handles:
/// - `ObadhEngine` (deterministic transliteration of free text: search queries).
/// - One `ObadhModel` for every model file. It is immutable and thread-safe,
///   so model calls take no lock; it is opened once and kept for the
///   process. obadh-lm is memory-mapped in place.
/// - `ObadhPersonal` (the user's store) and the `ObadhSession` that borrows
///   it. The session answers for one thread at a time and the store must not
///   change during a session call, so both sit behind one lock. The keyboard
///   calls them from its serial engine queue; the lock only guards misuse.
final class ObadhEngineClient: KeyboardEngine, PersonalStoreHandle, @unchecked Sendable {
    static let shared = ObadhEngineClient()

    /// The directory of the model files in a bundle (scripts/fetch-models.sh).
    static let modelDirectoryName = "ObadhEngine"

    /// Guards the model pointer and what opening it found; the pointer is
    /// read on every model call, from any thread.
    private let handleLock = NSLock()
    private var modelHandle: OpaquePointer?
    private var openedParts = ModelParts()
    private var openedStatus: UInt32 = 0

    private let engineHandle: OpaquePointer?
    /// Guards the session and the personal store.
    private let stateLock = NSLock()
    private let personalHandle: OpaquePointer?
    private var sessionHandle: OpaquePointer?
    private var modelOpened = false
    /// One word of each obadh-lm tail band, for `prepareContext`.
    private var bandWords: [String] = []
    /// The time the personal store's evidence is read and written at, in
    /// seconds since 1970. Tests comparing two clients give both one time.
    private let clock: @Sendable () -> UInt64

    init(clock: @escaping @Sendable () -> UInt64 = ObadhEngineClient.systemTime) {
        precondition(obadh_abi_version() == 4, "ObadhBridge was built against a different engine C ABI")
        engineHandle = obadh_engine_new()
        personalHandle = obadh_personal_new()
        self.clock = clock
    }

    static let systemTime: @Sendable () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970)) }

    deinit {
        if let sessionHandle { obadh_session_free(sessionHandle) }
        if let personalHandle { obadh_personal_free(personalHandle) }
        if let modelHandle { obadh_model_free(modelHandle) }
        if let engineHandle { obadh_engine_free(engineHandle) }
    }

    // MARK: - Opening

    /// Opens the model directory once; later calls return what the first one
    /// loaded. Without a usable lexicon there is no model: typing still works,
    /// with the literal only.
    @discardableResult
    func openModel(in bundle: Bundle) -> ModelParts {
        openModel(at: bundle.url(forResource: Self.modelDirectoryName, withExtension: nil))
    }

    @discardableResult
    func openModel(at directory: URL?) -> ModelParts {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !modelOpened else { return parts }
        modelOpened = true
        var status: UInt32 = 8
        var bits: UInt32 = 0
        let opened = directory.flatMap { directory -> OpaquePointer? in
            let path = Array(directory.path.utf8)
            return path.withUnsafeBufferPointer { path in
                TypingSignposts.call("model_open") { obadh_model_open(path.baseAddress, path.count, &status, &bits) }
            }
        }
        sessionHandle = opened.flatMap { obadh_session_new($0, personalHandle) }
        if opened != nil, bits & 4 != 0, let directory {
            bandWords = LanguageModelBands(
                contentsOf: directory.appendingPathComponent(LanguageModelBands.fileName))?.representatives ?? []
        }
        handleLock.lock()
        modelHandle = opened
        openedStatus = opened == nil ? status : 0
        openedParts = opened == nil ? ModelParts() : ModelParts(bits: bits)
        let result = openedParts
        handleLock.unlock()
        return result
    }

    /// What the open loaded; all false before it, or without a lexicon.
    var parts: ModelParts {
        handleLock.lock()
        defer { handleLock.unlock() }
        return openedParts
    }

    /// Why there is no model (8 unreadable, 9 invalid); 0 when there is one.
    var openStatus: UInt32 {
        handleLock.lock()
        defer { handleLock.unlock() }
        return openedStatus
    }

    private var model: OpaquePointer? {
        handleLock.lock()
        defer { handleLock.unlock() }
        return modelHandle
    }

    /// Identity of the whole opened set; 0 without a model.
    var modelFingerprint: UInt64 {
        obadh_model_fingerprint(model)
    }

    static var engineVersion: String {
        String(decoding: readBytes(capacity: 64) { obadh_engine_version($0, $1) }, as: UTF8.self)
    }

    // MARK: - Sessionless

    func literal(forKeys keys: String) -> String {
        if PreeditBound.contains(keys) {
            var keys = keys
            var status: UInt32 = 0
            let literal = keys.withUTF8 { input in
                String(decoding: TypingSignposts.call("transliterate_keys") {
                    Self.readBytes { out, cap in
                        obadh_transliterate_keys(input.baseAddress, input.count, out, cap, &status)
                    }
                }, as: UTF8.self)
            }
            if status != PreeditBound.tooLongStatus { return literal }
        }
        // Past the bound the bounded call answers nothing; the same text comes
        // from the unbounded transliterator, with the escape applied first.
        return transliterate(PreeditBound.escaped(keys))
    }

    /// Free text, escapes as given (`obadh_transliterate`).
    func transliterate(_ text: String) -> String {
        var text = text
        return text.withUTF8 { input in
            String(decoding: Self.readBytes { out, cap in
                obadh_transliterate(engineHandle, input.baseAddress, input.count, out, cap)
            }, as: UTF8.self)
        }
    }

    func smiley(_ keys: String) -> SmileyMatch {
        guard !keys.isEmpty else { return .none }
        var keys = keys
        return keys.withUTF8 { input in
            EngineRecords.smiley(TypingSignposts.call("smiley") {
                Self.readBytes(capacity: Int(OBADH_SMILEY_MAX_BYTES)) { out, cap in
                    obadh_smiley(input.baseAddress, input.count, 1, out, cap, nil)
                }
            })
        }
    }

    // MARK: - Model

    func detailed(keys: String, limit: Int) -> [DetailedCorrection] {
        guard let model, !keys.isEmpty else { return [] }
        var keys = keys
        let limit = UInt32(min(8, max(1, limit)))
        return keys.withUTF8 { input in
            EngineRecords.detailedCorrections(TypingSignposts.call("model_detailed") {
                Self.readBytes { out, cap in
                    obadh_model_detailed(model, input.baseAddress, input.count, limit, out, cap, nil)
                }
            })
        }
    }

    func alternatives(for word: String, limit: Int) -> [String] {
        guard let model, !word.isEmpty else { return [] }
        var word = word
        let limit = UInt32(min(8, max(1, limit)))
        return word.withUTF8 { input in
            EngineRecords.stringList(TypingSignposts.call("model_alternatives") {
                Self.readBytes { out, cap in
                    obadh_model_alternatives(model, input.baseAddress, input.count, limit, out, cap)
                }
            })
        }
    }

    func frequency(of word: String) -> UInt64 {
        guard let model, !word.isEmpty else { return 0 }
        var word = word
        return word.withUTF8 { input in
            TypingSignposts.call("model_frequency") { obadh_model_frequency(model, input.baseAddress, input.count) }
        }
    }

    func wordEmoji(endingWith text: String) -> WordEmojiMatch {
        guard let model, !text.isEmpty else { return .none }
        var text = text
        return text.withUTF8 { input in
            EngineRecords.wordEmoji(TypingSignposts.call("model_word_emoji") {
                Self.readBytes(capacity: Int(OBADH_WORD_EMOJI_MAX_BYTES)) { out, cap in
                    obadh_model_word_emoji(model, input.baseAddress, input.count, out, cap, nil)
                }
            })
        }
    }

    // MARK: - Session

    /// A rank answer is computed in full by every call, so the buffer is large
    /// enough for the biggest one on the first try.
    private static let rankCapacity = 16_384

    func rank(committed: String, keys: String, gateLimit: Int) -> RankedCandidates {
        guard !keys.isEmpty else { return RankedCandidates() }
        var committed = committed
        var keys = keys
        let gateLimit = UInt32(min(8, max(1, gateLimit)))
        let now = clock()
        return withSession { session in
            committed.withUTF8 { context in
                keys.withUTF8 { input in
                    EngineRecords.rank(TypingSignposts.call("session_rank") {
                        Self.readBytes(capacity: Self.rankCapacity) { out, cap in
                            obadh_session_rank(session, context.baseAddress, context.count,
                                               input.baseAddress, input.count, now, 1, gateLimit, out, cap, nil)
                        }
                    }, gate: true)
                }
            }
        } ?? RankedCandidates()
    }

    func nextWords(committed: String, limit: Int) -> [NextWord] {
        var committed = committed
        let limit = UInt32(min(8, max(1, limit)))
        let now = clock()
        return withSession { session in
            committed.withUTF8 { context in
                EngineRecords.nextWords(TypingSignposts.call("session_suggest") {
                    Self.readBytes { out, cap in
                        obadh_session_suggest(session, context.baseAddress, context.count,
                                              nil, 0, limit, now, out, cap, nil)
                    }
                })
            }
        } ?? []
    }

    func score(committed: String, words: [String]) -> [WordScore] {
        guard !words.isEmpty else { return [] }
        var committed = committed
        let packed = EngineRecords.packStringList(Array(words.prefix(64)))
        return withSession { session in
            committed.withUTF8 { context in
                packed.withUnsafeBufferPointer { list in
                    EngineRecords.scores(TypingSignposts.call("session_score") {
                        Self.readBytes { out, cap in
                            obadh_session_score(session, context.baseAddress, context.count,
                                                list.baseAddress, list.count, out, cap, nil)
                        }
                    })
                }
            }
        } ?? []
    }

    func sync(committed: String) {
        var committed = committed
        _ = withSession { session in
            committed.withUTF8 { context in
                TypingSignposts.call("session_sync") { obadh_session_sync(session, context.baseAddress, context.count) }
            }
        }
    }

    func prepareContext(committed: String) {
        let words = withSession { _ in bandWords } ?? []
        if words.isEmpty {
            sync(committed: committed)
        } else {
            _ = score(committed: committed, words: words)
        }
    }

    /// One word of each obadh-lm tail band; empty without the model.
    var preparationWords: [String] {
        withSession { _ in bandWords } ?? []
    }

    private func withSession<T>(_ body: (OpaquePointer) -> T) -> T? {
        lockState()
        defer { stateLock.unlock() }
        guard let sessionHandle else { return nil }
        return body(sessionHandle)
    }

    // MARK: - Personal

    func learn(committed: String, word: String, event: LearnEvent) -> UInt64 {
        guard !word.isEmpty else { return 0 }
        var committed = committed
        var word = word
        let model = self.model
        let now = clock()
        lockState()
        defer { stateLock.unlock() }
        return committed.withUTF8 { context in
            word.withUTF8 { text in
                TypingSignposts.call("personal_learn") {
                    obadh_personal_learn(personalHandle, model, context.baseAddress, context.count,
                                         text.baseAddress, text.count, event.rawValue, now, nil)
                }
            }
        }
    }

    func unlearn(_ receipt: UInt64) {
        guard receipt != 0 else { return }
        lockState()
        defer { stateLock.unlock() }
        _ = TypingSignposts.call("personal_unlearn") { obadh_personal_unlearn(personalHandle, receipt) }
    }

    func isProtected(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        var word = word
        let now = clock()
        lockState()
        defer { stateLock.unlock() }
        return word.withUTF8 { input in
            TypingSignposts.call("personal_is_protected") {
                obadh_personal_is_protected(personalHandle, input.baseAddress, input.count, now)
            }
        } == 1
    }

    func importStore(_ bytes: Data, marker: UInt64, now: UInt64) -> UInt32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return bytes.withUnsafeBytes { buffer in
            obadh_personal_import(personalHandle, buffer.bindMemory(to: UInt8.self).baseAddress,
                                  buffer.count, marker, now)
        }
    }

    func exportStore() -> Data {
        lockState()
        defer { stateLock.unlock() }
        let export = TypingSignposts.begin("personal_export")
        defer { TypingSignposts.end(export) }
        let needed = obadh_personal_export(personalHandle, nil, 0)
        guard needed > 0 else { return Data() }
        var data = Data(count: needed)
        let written = data.withUnsafeMutableBytes { buffer in
            obadh_personal_export(personalHandle, buffer.bindMemory(to: UInt8.self).baseAddress, needed)
        }
        return written == needed ? data : Data()
    }

    var generation: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return obadh_personal_generation(personalHandle)
    }

    func clear(generation: UInt64) {
        stateLock.lock()
        defer { stateLock.unlock() }
        obadh_personal_clear(personalHandle, generation)
    }

    /// Takes `stateLock`, with the wait for it as an `engine_lock` interval
    /// in DEBUG builds.
    private func lockState() {
        let waiting = TypingSignposts.begin("engine_lock")
        stateLock.lock()
        TypingSignposts.end(waiting)
    }

    // MARK: - Marshalling

    /// Calls a size-reporting C writer with a stack buffer, and once more with
    /// an exact one only when the result does not fit.
    private static func readBytes(
        capacity: Int = 4096,
        _ write: (UnsafeMutablePointer<UInt8>?, Int) -> Int
    ) -> [UInt8] {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { scratch -> [UInt8] in
            let required = write(scratch.baseAddress, scratch.count)
            guard required > 0 else { return [] }
            if required <= scratch.count {
                return Array(UnsafeBufferPointer(start: scratch.baseAddress, count: required))
            }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: required) { large -> [UInt8] in
                let written = write(large.baseAddress, large.count)
                guard written == required else { return [] }
                return Array(UnsafeBufferPointer(start: large.baseAddress, count: written))
            }
        }
    }
}
