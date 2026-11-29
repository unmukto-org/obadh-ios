import Foundation
import ObadhKeyboardCore

/// The engine's next-word model, loaded from a dynamic library at run time so
/// the Swift package does not have to link Rust. Build it in obadh_engine with
/// `cargo build --release --features cabi`.
final class EngineLibrary {
    private typealias Open = @convention(c) (UnsafePointer<UInt8>?, Int) -> OpaquePointer?
    private typealias Free = @convention(c) (OpaquePointer?) -> Void
    private typealias Suggest = @convention(c) (
        OpaquePointer?, UnsafePointer<UInt8>?, Int, Int, UnsafeMutablePointer<UInt8>?, Int) -> Int
    private typealias Score = @convention(c) (
        OpaquePointer?, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UInt8>?, Int) -> Int

    private let model: OpaquePointer
    private let free: Free
    private let suggest: Suggest
    private let score: Score
    private var buffer = [UInt8](repeating: 0, count: 8192)

    init(library: String, model path: String) throws {
        guard let handle = dlopen(library, RTLD_NOW) else {
            throw NSError(domain: "swipe-eval", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "cannot load \(library): \(String(cString: dlerror()))"])
        }
        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let address = dlsym(handle, name) else {
                throw NSError(domain: "swipe-eval", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "\(library) has no \(name); build it from the context-scoring engine"])
            }
            return unsafeBitCast(address, to: type)
        }
        let open = try symbol("obadh_autosuggest_open", as: Open.self)
        free = try symbol("obadh_autosuggest_free", as: Free.self)
        suggest = try symbol("obadh_autosuggest_suggest_for_context", as: Suggest.self)
        score = try symbol("obadh_autosuggest_score_candidates", as: Score.self)
        let bytes = Array(path.utf8)
        guard let model = open(bytes, bytes.count) else {
            throw NSError(domain: "swipe-eval", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "cannot open the next-word model at \(path)"])
        }
        self.model = model
    }

    deinit { free(model) }

    /// The model's own next words after `context`, best first.
    func suggestions(after context: String, limit: Int) -> [String] {
        let input = Array(context.utf8)
        let needed = suggest(model, input, input.count, limit, &buffer, buffer.count)
        guard needed >= 4, needed <= buffer.count else { return [] }
        func word(_ offset: Int) -> Int {
            Int(buffer[offset]) | Int(buffer[offset + 1]) << 8 | Int(buffer[offset + 2]) << 16 | Int(buffer[offset + 3]) << 24
        }
        var output: [String] = []
        var offset = 4
        for _ in 0..<word(0) {
            let length = word(offset)
            output.append(String(decoding: buffer[(offset + 4)..<(offset + 4 + length)], as: UTF8.self))
            offset += 4 + length
        }
        return output
    }

    /// How the model scores each of `words` after `context`.
    func scores(for words: [String], after context: String) -> [SwipeContextScore]? {
        let input = Array(context.utf8), packed = SwipeContextScore.pack(words)
        let needed = score(model, input, input.count, packed, packed.count, &buffer, buffer.count)
        guard needed > 0, needed <= buffer.count else { return nil }
        return SwipeContextScore.parse(Array(buffer[0..<needed]), count: words.count)
    }
}
