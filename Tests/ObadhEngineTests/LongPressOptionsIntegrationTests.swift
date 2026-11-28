import Foundation
import Testing

private final class LongPressBundleToken {}

/// Long-press choices checked against the real engine (the oracle that
/// generated the option table).
@Suite(.serialized)
struct LongPressOptionsIntegrationTests {
    let engine = ObadhBridgeClient.shared
    let catalog: LongPressCatalog?

    init() {
        let bundle = Bundle(for: LongPressBundleToken.self)
        _ = ObadhBridgeClient.shared.configureModels(in: bundle)
        catalog = bundle.url(forResource: "longpress-options-v1", withExtension: "json", subdirectory: "ObadhModels/longpress")
            .flatMap(LongPressCatalog.load(from:))
    }

    private func choices(_ key: String, after buffer: String) throws -> [LongPressChoice] {
        let catalog = try #require(catalog)
        return catalog.choices(forKey: key, buffer: buffer, transliterate: engine.transliterate)
    }

    @Test func everyOfferedChoiceTypesExactlyItsCharacter() throws {
        let catalog = try #require(catalog)
        for buffer in ["", "k", "ka", "kar", "bangl", "a", "i"] {
            for key in catalog.keys.keys {
                for choice in try choices(key, after: buffer) {
                    let before = engine.transliterate(buffer).precomposedStringWithCanonicalMapping
                    let after = engine.transliterate(buffer + choice.sequence).precomposedStringWithCanonicalMapping
                    #expect(after == before + choice.character, "\(key) after \(buffer): \(choice)")
                }
            }
        }
    }

    @Test func aWordStartOffersIndependentFormsNotSigns() throws {
        let t = try choices("t", after: "").map(\.character)
        #expect(t.contains("ট") && t.contains("ত") && t.contains("থ"))
        let a = try choices("a", after: "").map(\.character)
        #expect(!a.contains("া"), "A dependent sign cannot start a word")
        #expect(!t.contains("ৎ"), "খণ্ড ত cannot start a word")
        let midWord = try choices("t", after: "bhO").map(\.character)
        #expect(midWord.contains("ৎ"), "খণ্ড ত is offered inside a word")
    }

    @Test func afterAConsonantANewConsonantIsSealedNotJoined() throws {
        let t = try #require(try choices("t", after: "k").first { $0.character == "ট" })
        #expect(engine.transliterate("k" + t.sequence) == "কট")
    }

    @Test func aKeyWithOnlyOneOptionHasNoPopup() throws {
        #expect(try choices("f", after: "").isEmpty)
        #expect(try choices("h", after: "k").isEmpty)
    }
}
