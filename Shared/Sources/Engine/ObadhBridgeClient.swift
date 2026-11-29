import Foundation
import ObadhBridge

struct ObadhModelConfiguration: Equatable {
    let autocorrectAvailable: Bool
    let autosuggestAvailable: Bool
}

/// Bridges Swift to the engine's C ABI (`obadh_engine`'s `cabi` feature — the
/// vendored `obadh.h`, ABI v2). The engine defines and owns every entry point;
/// this type only manages the opaque handles and marshals strings across the
/// boundary.
///
/// The ABI has no internal locking and forbids using a SINGLE handle from two
/// threads at once. That is a per-handle contract, so each handle carries its own
/// lock. Do NOT collapse these back into one mutex: the handles share no state,
/// and a single lock puts the keystroke path behind the FST search.
///
/// Measured against the real models (release Rust, `PerKeystrokeCostBench`):
/// `transliterate` on `engineHandle` costs ~0.001 ms, while one background
/// `compositionSuggestions` traversal on `autocorrectHandle` costs 1.3-5.3 ms and
/// `detailedCorrections` about the same again. Under one lock, every keystroke's
/// 1 microsecond of work queued behind milliseconds of unrelated FST traversal.
/// On a fast phone that still fit between keystrokes; on a slower one it did not,
/// and the backlog — hence the latency — grew without bound while typing.
/// No method takes more than one lock, so there is no lock-ordering hazard.
final class ObadhBridgeClient: BanglaTypingEngine, @unchecked Sendable {
    static let shared = ObadhBridgeClient()

    private let engineLock = NSLock()
    private let autocorrectLock = NSLock()
    private let autosuggestLock = NSLock()
    private var engineHandle: OpaquePointer?
    private var autocorrectHandle: OpaquePointer?
    private var autosuggestHandle: OpaquePointer?

    private init() {}

    deinit {
        // Never runs for the shared singleton, but keeps the handle lifecycle
        // correct (and the *_free symbols honestly used) if an instance is ever
        // created and released.
        if let engineHandle { obadh_engine_free(engineHandle) }
        if let autocorrectHandle { obadh_autocorrect_free(autocorrectHandle) }
        if let autosuggestHandle { obadh_autosuggest_free(autosuggestHandle) }
    }

    // MARK: - Configuration

    /// Each handle is opened under its own lock, sequentially rather than nested, so
    /// no call site ever holds two locks at once.
    func configureModels(in bundle: Bundle) -> ObadhModelConfiguration {
        assert(obadh_abi_version() == 3, "ObadhBridge built against a different engine C ABI")

        engineLock.lock()
        if engineHandle == nil {
            engineHandle = obadh_engine_new()
        }
        engineLock.unlock()

        autocorrectLock.lock()
        if autocorrectHandle == nil {
            autocorrectHandle = openAutocorrect(in: bundle)
        }
        let autocorrectAvailable = autocorrectHandle != nil
        autocorrectLock.unlock()

        autosuggestLock.lock()
        if autosuggestHandle == nil {
            autosuggestHandle = openAutosuggest(in: bundle)
        }
        let autosuggestAvailable = autosuggestHandle != nil
        autosuggestLock.unlock()

        #if DEBUG
        print("[Obadh] autocorrect fingerprint: \(autocorrectFingerprint()), autosuggest fingerprint: \(autosuggestFingerprint())")
        #endif

        return ObadhModelConfiguration(
            autocorrectAvailable: autocorrectAvailable,
            autosuggestAvailable: autosuggestAvailable
        )
    }

    /// Content fingerprint of the loaded `bn.fst`, or 0 if unavailable. A stable
    /// hash of the artifact bytes: pin it in a test so a silent artifact swap on an
    /// engine bump fails loudly instead of degrading suggestions unnoticed.
    func autocorrectFingerprint() -> UInt64 {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        return autocorrectFingerprintLocked()
    }

    /// Content fingerprint of the loaded autosuggest n-gram artifact, or 0 if
    /// unavailable. See `autocorrectFingerprint()`.
    func autosuggestFingerprint() -> UInt64 {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        return autosuggestFingerprintLocked()
    }

    private func autocorrectFingerprintLocked() -> UInt64 {
        guard let autocorrectHandle else { return 0 }
        return obadh_autocorrect_fingerprint(autocorrectHandle)
    }

    private func autosuggestFingerprintLocked() -> UInt64 {
        guard let autosuggestHandle else { return 0 }
        return obadh_autosuggest_fingerprint(autosuggestHandle)
    }

    private func openAutocorrect(in bundle: Bundle) -> OpaquePointer? {
        guard
            let fstURL = bundle.url(
                forResource: "bn",
                withExtension: "fst",
                subdirectory: "ObadhModels/autocorrect"
            ),
            let loanwordURL = bundle.url(
                forResource: "en_bn_loanwords",
                withExtension: "fst",
                subdirectory: "ObadhModels/autocorrect"
            )
        else {
            return nil
        }

        let fstPath = Array(fstURL.path.utf8)
        let loanwordPath = Array(loanwordURL.path.utf8)
        let handle = fstPath.withUnsafeBufferPointer { fstBuffer in
            loanwordPath.withUnsafeBufferPointer { loanwordBuffer in
                obadh_autocorrect_open(
                    fstBuffer.baseAddress,
                    fstBuffer.count,
                    loanwordBuffer.baseAddress,
                    loanwordBuffer.count
                )
            }
        }
        // The learned channel is optional: without it the engine keeps its
        // rule-based channels, so a missing file degrades rather than fails.
        if let handle,
           let translitURL = bundle.url(
               forResource: "translit",
               withExtension: "bin",
               subdirectory: "ObadhModels/autocorrect"
           ) {
            let translitPath = Array(translitURL.path.utf8)
            _ = translitPath.withUnsafeBufferPointer {
                obadh_autocorrect_load_transliteration(handle, $0.baseAddress, $0.count)
            }
        }
        return handle
    }

    /// Content fingerprint of the loaded transliteration model, or 0 if none.
    func transliterationFingerprint() -> UInt64 {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        guard let autocorrectHandle else { return 0 }
        return obadh_autocorrect_transliteration_fingerprint(autocorrectHandle)
    }

    private func openAutosuggest(in bundle: Bundle) -> OpaquePointer? {
        guard
            let artifactURL = bundle.url(
                forResource: "autosuggest-ngram-c64",
                withExtension: "bin",
                subdirectory: "ObadhModels/autosuggest"
            )
        else {
            return nil
        }
        let artifactPath = Array(artifactURL.path.utf8)
        return artifactPath.withUnsafeBufferPointer { artifactBuffer in
            obadh_autosuggest_open(artifactBuffer.baseAddress, artifactBuffer.count)
        }
    }

    // MARK: - Transliteration

    func transliterate(_ input: String) -> String {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard let engineHandle else { return "" }
        var input = input
        return input.withUTF8 { inputBuffer in
            readString { outputPtr, capacity in
                obadh_transliterate(engineHandle, inputBuffer.baseAddress, inputBuffer.count, outputPtr, capacity)
            }
        }
    }

    // MARK: - Autocorrect

    /// The active-typing candidate bar: deterministic baseline first, then
    /// corrections. Always non-empty for real input so the user can keep exactly
    /// what they typed.
    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        guard let autocorrectHandle else { return [] }
        var romanInput = romanInput
        let boundedLimit = max(0, limit)
        return romanInput.withUTF8 { inputBuffer in
            readStringList { outputPtr, capacity in
                obadh_compose_suggestions(autocorrectHandle, inputBuffer.baseAddress, inputBuffer.count, boundedLimit, outputPtr, capacity)
            }
        }
    }

    /// Ranked corrections for `roman` with full provenance — the records the
    /// auto-insert gate is built on. Decodes the engine's packed list:
    /// [u32 count] then per record [u32 len][utf8][u8 source][u16 edit]
    /// [u16 repair, 0xFFFF = none][u64 frequency][u16 confidence, 0xFFFF = none],
    /// all little-endian.
    func detailedCorrections(for romanInput: String, limit: Int) -> [DetailedCorrection] {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        guard let autocorrectHandle else { return [] }
        var romanInput = romanInput
        let boundedLimit = max(0, limit)
        let bytes = romanInput.withUTF8 { inputBuffer in
            readBytes { outputPtr, capacity in
                obadh_autocorrect_suggest_detailed(
                    autocorrectHandle,
                    inputBuffer.baseAddress,
                    inputBuffer.count,
                    boundedLimit,
                    outputPtr,
                    capacity
                )
            }
        }
        return Self.parseDetailedCorrections(bytes)
    }

    static func parseDetailedCorrections(_ bytes: [UInt8]) -> [DetailedCorrection] {
        guard bytes.count >= 4 else { return [] }
        func readUInt32(at offset: Int) -> Int {
            Int(UInt32(bytes[offset])
                | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16
                | UInt32(bytes[offset + 3]) << 24)
        }
        func readUInt16(at offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        }
        func readUInt64(at offset: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<8 {
                value |= UInt64(bytes[offset + i]) << (8 * i)
            }
            return value
        }

        let count = readUInt32(at: 0)
        var offset = 4
        var items: [DetailedCorrection] = []
        items.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 4 <= bytes.count else { break }
            let length = readUInt32(at: offset)
            offset += 4
            guard offset + length + 1 + 2 + 2 + 8 + 2 <= bytes.count else { break }
            let text = String(decoding: bytes[offset..<offset + length], as: UTF8.self)
            offset += length
            let source = bytes[offset]
            offset += 1
            let editCost = readUInt16(at: offset)
            offset += 2
            let repairRaw = readUInt16(at: offset)
            offset += 2
            let frequency = readUInt64(at: offset)
            offset += 8
            let confidenceRaw = readUInt16(at: offset)
            offset += 2
            items.append(DetailedCorrection(
                text: text,
                source: source,
                editCost: editCost,
                romanRepairCost: repairRaw == 0xFFFF ? nil : repairRaw,
                frequency: frequency,
                confidence: confidenceRaw == 0xFFFF ? nil : confidenceRaw
            ))
        }
        return items
    }

    /// Lexicon frequency of `word` (0 if it is not an entry). Presence is `> 0`;
    /// no entry is stored with frequency 0. The count is the baseline signal a
    /// frequency-ratio auto-insert gate needs.
    func wordFrequency(_ word: String) -> UInt64 {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        guard let autocorrectHandle else { return 0 }
        var word = word
        return word.withUTF8 { buffer in
            obadh_autocorrect_word_frequency(autocorrectHandle, buffer.baseAddress, buffer.count)
        }
    }

    /// Whether `word` is an exact entry in the autocorrect lexicon (`bn.fst`).
    func isLexiconWord(_ word: String) -> Bool {
        wordFrequency(word) > 0
    }

    /// Lexicon alternatives for an already-committed Bangla word under the cursor
    /// (a re-correction menu; lexicon-only, no Roman repairs).
    func wordAlternatives(for banglaWord: String, limit: Int) -> [String] {
        autocorrectLock.lock()
        defer { autocorrectLock.unlock() }
        guard let autocorrectHandle else { return [] }
        var banglaWord = banglaWord
        let boundedLimit = max(0, limit)
        return banglaWord.withUTF8 { buffer in
            readStringList { outputPtr, capacity in
                obadh_autocorrect_word_alternatives(autocorrectHandle, buffer.baseAddress, buffer.count, boundedLimit, outputPtr, capacity)
            }
        }
    }

    // MARK: - Autosuggest

    /// Stateless next-word suggestions for an explicit context (the mid-cursor
    /// path). Model-only — does not use or mutate the session's learned state.
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return [] }
        var context = context
        let boundedLimit = max(0, limit)
        return context.withUTF8 { buffer in
            readStringList { outputPtr, capacity in
                obadh_autosuggest_suggest_for_context(autosuggestHandle, buffer.baseAddress, buffer.count, boundedLimit, outputPtr, capacity)
            }
        }
    }

    /// How well each of the caller's own candidate words follows `context`,
    /// in the engine's packed form: `packedCandidates` is a string list
    /// (`[u32 count]` then `[u32 len][bytes]` each) and the answer one 10-byte
    /// record per candidate (see `obadh_autosuggest_score_candidates`). Empty
    /// when the model is missing or cannot score. Model-only and stateless.
    func autosuggestCandidateScores(packedCandidates: [UInt8], after context: String) -> [UInt8] {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return [] }
        var context = context
        return context.withUTF8 { buffer in
            readBytes { outputPtr, capacity in
                obadh_autosuggest_score_candidates(
                    autosuggestHandle, buffer.baseAddress, buffer.count,
                    packedCandidates, packedCandidates.count, outputPtr, capacity)
            }
        }
    }

    /// Next-word suggestions for the current session context, with the personal
    /// overlay's learned words merged in.
    func autosuggestSessionSuggestions(limit: Int) -> [String] {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return [] }
        let boundedLimit = max(0, limit)
        return readStringList { outputPtr, capacity in
            obadh_autosuggest_suggest(autosuggestHandle, boundedLimit, outputPtr, capacity)
        }
    }

    /// Commit a token into the session context, learning it into the personal
    /// overlay. Word-protection for auto-insert lives app-side (`LearnedWordStore`).
    @discardableResult
    func commitAutosuggestToken(_ token: String) -> Bool {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return false }
        var token = token
        return token.withUTF8 { buffer in
            obadh_autosuggest_commit(autosuggestHandle, buffer.baseAddress, buffer.count) == 1
        }
    }

    func clearAutosuggestSession() {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return }
        obadh_autosuggest_clear_session(autosuggestHandle)
    }

    func clearPersonalAutosuggest() {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return }
        obadh_autosuggest_clear_personal(autosuggestHandle)
    }

    func exportPersonalAutosuggestSnapshot() -> Data? {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle else { return nil }
        let bytes = readBytes { outputPtr, capacity in
            obadh_autosuggest_export_personal(autosuggestHandle, outputPtr, capacity)
        }
        return bytes.isEmpty ? nil : Data(bytes)
    }

    @discardableResult
    func importPersonalAutosuggestSnapshot(_ data: Data) -> Bool {
        autosuggestLock.lock()
        defer { autosuggestLock.unlock() }
        guard let autosuggestHandle, !data.isEmpty else { return false }
        return data.withUnsafeBytes { inputBuffer in
            obadh_autosuggest_import_personal(
                autosuggestHandle,
                inputBuffer.bindMemory(to: UInt8.self).baseAddress,
                inputBuffer.count
            ) == 1
        }
    }

    // MARK: - Marshalling

    /// Words and suggestion lists are short, so a stack scratch buffer usually
    /// satisfies the whole call in a single crossing with zero heap allocation.
    private static let scratchCapacity = 1024

    /// Invokes a size-reporting C writer into a stack buffer, growing once only if
    /// the output does not fit. The ABI returns the required length and copies only
    /// when capacity is sufficient, so this is a single crossing in the common case.
    private func readBytes(_ write: (UnsafeMutablePointer<UInt8>?, Int) -> Int) -> [UInt8] {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.scratchCapacity) { scratch -> [UInt8] in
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

    private func readString(_ write: (UnsafeMutablePointer<UInt8>?, Int) -> Int) -> String {
        String(decoding: readBytes(write), as: UTF8.self)
    }

    /// Reads a packed string list — `[u32 count]` then `count` × `[u32 len][bytes]`,
    /// little-endian, no delimiter — so a candidate may contain any byte (even a
    /// newline) and an empty string round-trips faithfully.
    private func readStringList(_ write: (UnsafeMutablePointer<UInt8>?, Int) -> Int) -> [String] {
        parseStringList(readBytes(write))
    }

    private func parseStringList(_ bytes: [UInt8]) -> [String] {
        guard bytes.count >= 4 else { return [] }
        func readUInt32(at offset: Int) -> Int {
            Int(UInt32(bytes[offset])
                | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16
                | UInt32(bytes[offset + 3]) << 24)
        }

        let count = readUInt32(at: 0)
        var offset = 4
        var items: [String] = []
        items.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 4 <= bytes.count else { break }
            let length = readUInt32(at: offset)
            offset += 4
            guard offset + length <= bytes.count else { break }
            items.append(String(decoding: bytes[offset..<offset + length], as: UTF8.self))
            offset += length
        }
        return items
    }
}
