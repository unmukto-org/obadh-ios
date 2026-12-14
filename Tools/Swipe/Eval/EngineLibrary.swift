import Foundation
import ObadhKeyboardCore

/// The engine's C ABI (version 4), loaded from a dynamic library at run time so
/// the Swift package does not have to link Rust. The library is the keyboard's
/// own bridge crate built for the Mac, so it holds obadh_engine exactly as
/// published on crates.io (Cargo.lock):
///
///     cargo rustc --manifest-path rust/ObadhBridge/Cargo.toml --release --locked --crate-type cdylib
///
/// The model directory is the one scripts/fetch-models.sh fills from
/// models.lock (Resources/ObadhEngine).
final class EngineLibrary {
    private typealias AbiVersion = @convention(c) () -> UInt32
    private typealias ModelOpen = @convention(c) (
        UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> OpaquePointer?
    fileprivate typealias Free = @convention(c) (OpaquePointer?) -> Void
    fileprivate typealias PersonalNew = @convention(c) () -> OpaquePointer?
    fileprivate typealias SessionNew = @convention(c) (OpaquePointer?, OpaquePointer?) -> OpaquePointer?
    fileprivate typealias Suggest = @convention(c) (
        OpaquePointer?, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int, UInt32, UInt64,
        UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<UInt32>?) -> Int
    fileprivate typealias Score = @convention(c) (
        OpaquePointer?, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int,
        UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<UInt32>?) -> Int

    fileprivate let model: OpaquePointer
    private let freeModel: Free
    fileprivate let freePersonal: Free
    fileprivate let freeSession: Free
    fileprivate let personalNew: PersonalNew
    fileprivate let sessionNew: SessionNew
    fileprivate let suggest: Suggest
    fileprivate let score: Score

    init(library: String, models directory: String) throws {
        guard let handle = dlopen(library, RTLD_NOW) else {
            throw Self.failure(1, "cannot load \(library): \(String(cString: dlerror()))")
        }
        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let address = dlsym(handle, name) else { throw Self.failure(2, "\(library) has no \(name)") }
            return unsafeBitCast(address, to: type)
        }
        let version = try symbol("obadh_abi_version", as: AbiVersion.self)()
        guard version == 4 else { throw Self.failure(3, "\(library) has C ABI \(version), not 4") }
        let open = try symbol("obadh_model_open", as: ModelOpen.self)
        freeModel = try symbol("obadh_model_free", as: Free.self)
        freePersonal = try symbol("obadh_personal_free", as: Free.self)
        freeSession = try symbol("obadh_session_free", as: Free.self)
        personalNew = try symbol("obadh_personal_new", as: PersonalNew.self)
        sessionNew = try symbol("obadh_session_new", as: SessionNew.self)
        suggest = try symbol("obadh_session_suggest", as: Suggest.self)
        score = try symbol("obadh_session_score", as: Score.self)
        let path = Array(directory.utf8)
        var status: UInt32 = 0, parts: UInt32 = 0
        guard let model = open(path, path.count, &status, &parts) else {
            throw Self.failure(4, "cannot open the models in \(directory) (status \(status))")
        }
        // Bit 2: obadh-lm.
        guard parts & 4 != 0 else {
            freeModel(model)
            throw Self.failure(5, "\(directory) has no usable obadh-lm.obnlm")
        }
        self.model = model
    }

    deinit { freeModel(model) }

    fileprivate static func failure(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "swipe-eval", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// A session of its own, with an empty personal store, as one keyboard
    /// holds. Each reader of the benchmark gets one, so its model state
    /// follows its own text as the keyboard's follows the field.
    func session() throws -> Session { try Session(library: self) }

    final class Session {
        private let library: EngineLibrary
        private let personal: OpaquePointer
        private let handle: OpaquePointer
        private var buffer = [UInt8](repeating: 0, count: 16384)

        fileprivate init(library: EngineLibrary) throws {
            guard let personal = library.personalNew() else {
                throw EngineLibrary.failure(6, "cannot make a personal store")
            }
            guard let handle = library.sessionNew(library.model, personal) else {
                library.freePersonal(personal)
                throw EngineLibrary.failure(6, "cannot start an engine session")
            }
            self.library = library
            self.personal = personal
            self.handle = handle
        }

        deinit {
            library.freeSession(handle)
            library.freePersonal(personal)
        }

        private func call(_ body: (UnsafeMutablePointer<UInt8>, Int) -> Int) -> [UInt8]? {
            var needed = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
            if needed > buffer.count {
                buffer = [UInt8](repeating: 0, count: needed)
                needed = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
            }
            guard needed >= 4, needed <= buffer.count else { return nil }
            return Array(buffer[0..<needed])
        }

        private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
                | UInt32(bytes[offset + 3]) << 24
        }

        /// obadh-lm's own next words after `context`, best first, at most eight.
        func suggestions(after context: String, limit: Int) -> [String] {
            let input = Array(context.utf8)
            let suggest = library.suggest
            guard let bytes = call({ out, cap in
                suggest(handle, input, input.count, nil, 0, UInt32(limit), 0, out, cap, nil)
            }) else { return [] }
            var output: [String] = []
            var offset = 4
            for _ in 0..<Self.u32(bytes, 0) {
                guard offset + 4 <= bytes.count else { break }
                let length = Int(Self.u32(bytes, offset))
                guard offset + 4 + length + 5 <= bytes.count else { break }
                output.append(String(decoding: bytes[(offset + 4)..<(offset + 4 + length)], as: UTF8.self))
                offset += 4 + length + 5 // the text, then [u8 flags][f32 score]
            }
            return output
        }

        /// How obadh-lm scores each of `words` after `context`: exactly the
        /// keyboard's `obadh_session_score` call. Nil when it gives no answer.
        func scores(for words: [String], after context: String) -> [SwipeContextScore]? {
            let input = Array(context.utf8)
            var packed: [UInt8] = []
            func append(_ value: Int) {
                for index in 0..<4 { packed.append(UInt8(truncatingIfNeeded: UInt32(value) >> (8 * index))) }
            }
            append(words.count)
            for word in words {
                append(word.utf8.count)
                packed.append(contentsOf: word.utf8)
            }
            let score = library.score
            guard let bytes = call({ out, cap in
                score(handle, input, input.count, packed, packed.count, out, cap, nil)
            }), Int(Self.u32(bytes, 0)) == words.count, bytes.count == 4 + 5 * words.count else { return nil }
            return (0..<words.count).map { index in
                let offset = 4 + 5 * index
                let flags = bytes[offset + 4]
                return SwipeContextScore(
                    logProbability: Float(bitPattern: Self.u32(bytes, offset)),
                    known: flags & 1 != 0, suppressed: flags & 2 != 0)
            }
        }
    }
}
