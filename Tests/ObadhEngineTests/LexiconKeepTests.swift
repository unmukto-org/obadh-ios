import Foundation
import Testing

/// The words the frequency-ratio auto-insert gate is designed to correct are
/// themselves lexicon entries, so anything that treated "is a lexicon word" as
/// final would silence the gate for exactly its main case.
@Suite(.serialized)
struct LexiconKeepTests {
    let engine = EngineTestBundle.client

    @Test(arguments: [
        ("মানুস", "মানুষ"),
        ("বন্দু", "বন্ধু"),
    ])
    func gateTargetsAreThemselvesLexiconWords(typed: String, corrected: String) {
        let typedFrequency = engine.frequency(of: typed)
        let correctedFrequency = engine.frequency(of: corrected)
        // Both in the lexicon, the typed one far rarer: exactly the shape the
        // frequency-ratio gate fires on.
        #expect(typedFrequency > 0, "\(typed) is not a lexicon word")
        #expect(correctedFrequency > typedFrequency * 100)
    }
}
