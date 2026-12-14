import Foundation

/// The frequency bands of obadh-lm, read from `obadh-lm.obnlm`.
///
/// obadh-lm splits its vocabulary into bands by frequency. A word in the
/// first band is scored from the head the engine computes once per context.
/// A word in a later (tail) band is scored against that band's normaliser,
/// which the engine also computes once per context, the first time a word
/// of the band is asked about there. The session keeps these with each
/// context it holds and with the last four it left, and restores them when
/// it comes back (obadh_engine 1.0.1, `src/neural.rs`: `log_probs_of`,
/// `keep_context`, `restore_context`).
///
/// Scoring one word of every tail band after a text therefore leaves every
/// normaliser a later score after that text needs. `representatives` are
/// those words: for each tail band, the first of its words that is already
/// in the engine's model form (NFC, Bangla letters only, no joiners), so
/// the engine reads it as that very word.
///
/// The layout read is `OBNEURALLM_V1`, version 1. A file in any other shape
/// gives no bands; preparing a context then costs the model's step only.
/// What is read never changes an answer, only when its work is done.
public struct LanguageModelBands: Equatable, Sendable {
    /// The first word id of each band, then the vocabulary size.
    public let edges: [Int]
    /// One word of each tail band, in band order.
    public let representatives: [String]

    public static let fileName = "obadh-lm.obnlm"

    private static let magic = Array("OBNEURALLM_V1".utf8) + [0, 0, 0]
    private static let headerLength = 104
    private static let tableEntryLength = 56
    /// How far into a band to look for a word in model form.
    private static let search = 64

    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    public init?(data: Data) {
        func u32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= data.count else { return nil }
            var value: UInt32 = 0
            for index in 0..<4 { value |= UInt32(data[data.startIndex + at + index]) << (8 * index) }
            return Int(value)
        }
        func align16(_ value: Int) -> Int { (value + 15) & ~15 }
        guard data.count >= Self.headerLength,
              data.prefix(16).elementsEqual(Self.magic),
              u32(16) == 1,
              let vocabulary = u32(20), let bands = u32(48), (1...4).contains(bands),
              let tensors = u32(92), let textLength = u32(96)
        else { return nil }
        var edges: [Int] = []
        for index in 0...bands {
            guard let edge = u32(52 + 4 * index) else { return nil }
            edges.append(edge)
        }
        guard edges.first == 0, edges.last == vocabulary, zip(edges, edges.dropFirst()).allSatisfy({ $0 < $1 })
        else { return nil }
        let offsetsAt = align16(align16(Self.headerLength) + tensors * Self.tableEntryLength)
        let textAt = offsetsAt + 4 * (vocabulary + 1)
        guard textAt + textLength <= data.count else { return nil }
        func word(_ id: Int) -> String? {
            guard let start = u32(offsetsAt + 4 * id), let end = u32(offsetsAt + 4 * id + 4),
                  start < end, end <= textLength else { return nil }
            let bytes = data[(data.startIndex + textAt + start)..<(data.startIndex + textAt + end)]
            return String(bytes: bytes, encoding: .utf8)
        }
        var representatives: [String] = []
        for band in 1..<bands {
            let ids = edges[band]..<min(edges[band + 1], edges[band] + Self.search)
            guard let found = ids.lazy.compactMap(word).first(where: Self.isModelForm) else { return nil }
            representatives.append(found)
        }
        self.edges = edges
        self.representatives = representatives
    }

    /// Whether the engine reads `word` as itself: in NFC, with every scalar a
    /// Bangla letter or sign (U+0980 to U+09FF), so no joiner either.
    public static func isModelForm(_ word: String) -> Bool {
        let scalars = Array(word.unicodeScalars)
        return !scalars.isEmpty
            && scalars.allSatisfy { (0x0980...0x09FF).contains($0.value) }
            && Array(word.precomposedStringWithCanonicalMapping.unicodeScalars) == scalars
    }
}
