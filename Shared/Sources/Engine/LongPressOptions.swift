import Foundation

/// One Bangla character a long-pressed Roman key can offer, with the Roman
/// signals (in preference order) that produce it in Obadh's phonetic scheme.
/// Generated from Obadh's own rule tables with the engine as the oracle.
struct LongPressOption: Codable, Equatable {
    let char: String
    let signals: [String]
    /// A sign that only attaches to a preceding letter (kars, hasant, ফলা).
    let dependent: Bool
}

/// A choice ready to offer: the character shown and the Roman sequence that,
/// appended to the word being typed, produces exactly that character.
struct LongPressChoice: Equatable {
    let character: String
    let sequence: String
}

struct LongPressCatalog: Codable {
    let version: Int
    let keys: [String: [LongPressOption]]

    static func load(from url: URL) -> LongPressCatalog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LongPressCatalog.self, from: data)
    }

    /// The choices for a long-pressed key, given the Roman buffer of the word in
    /// progress. A choice is offered only if the engine confirms that appending
    /// its sequence yields the current output followed by exactly that
    /// character. Signals are tried bare first, then sealed with `o` (a new
    /// consonant after a consonant), then with `,,` (after a mark), all bare
    /// before any `o`, all `o` before any `,,`. Fewer than two choices means
    /// a long press has nothing to add over a tap, so none are returned.
    func choices(
        forKey key: String,
        buffer: String,
        transliterate: (String) -> String
    ) -> [LongPressChoice] {
        guard let options = keys[key.lowercased()] else { return [] }
        let base = transliterate(buffer).precomposedStringWithCanonicalMapping
        var seen = Set<String>()
        var choices: [LongPressChoice] = []
        for option in options {
            if buffer.isEmpty, option.dependent || Self.neverWordInitial.contains(option.char) { continue }
            guard !seen.contains(option.char) else { continue }
            let expected = (base + option.char).precomposedStringWithCanonicalMapping
            let candidates = ["", "o", ",,"].flatMap { seal in option.signals.map { seal + $0 } }
            if let sequence = candidates.first(where: {
                transliterate(buffer + $0).precomposedStringWithCanonicalMapping == expected
            }) {
                seen.insert(option.char)
                choices.append(LongPressChoice(character: option.char, sequence: sequence))
            }
        }
        return choices.count >= 2 ? choices : []
    }

    /// Letters that can follow another letter but never begin a word: খণ্ড ত
    /// (ৎ) closes a syllable.
    static let neverWordInitial: Set<String> = ["ৎ"]
}
