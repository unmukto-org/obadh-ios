import Foundation
import XCTest
@testable import ObadhKeyboardCore

/// Round-trips the real generated `emoji-bn-search.bin` through the Swift
/// decoder, so a generator or format mismatch fails here rather than on device.
final class BanglaEmojiSearchStoreTests: XCTestCase {

    private func loadSearchStore() throws -> BanglaEmojiSearchStore {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("Resources/ObadhModels/emoji/emoji-bn-search.bin")
        return try XCTUnwrap(BanglaEmojiSearchStore(data: try Data(contentsOf: url)))
    }

    func testBanglaSearchMatchesExactPrefixAndMisses() throws {
        let store = try loadSearchStore()
        XCTAssertFalse(store.search("হাসি", limit: 20).isEmpty, "exact token")
        XCTAssertFalse(store.search("ফুল", limit: 20).isEmpty, "exact token")
        XCTAssertFalse(store.search("হাস", limit: 20).isEmpty, "prefix (হাসি/হাসা/…)")
        XCTAssertTrue(store.search("এইটাশব্দনা", limit: 20).isEmpty, "miss")
        XCTAssertTrue(store.search("", limit: 20).isEmpty)
        // ZWNJ inside the query must not change results.
        XCTAssertEqual(store.search("হা\u{200c}সি", limit: 20), store.search("হাসি", limit: 20))
    }

    func testBanglaSearchFuzzyFallbackToleratesTypos() throws {
        let store = try loadSearchStore()
        let correct = store.search("হাসি", limit: 20)
        XCTAssertFalse(correct.isEmpty)
        // A close typo (শ for স) recovers via the vocabulary edit-distance fallback.
        XCTAssertFalse(store.search("হাশি", limit: 20).isEmpty, "fuzzy fallback should recover a close typo")
        // An exact hit must NOT change (fuzzy only runs on a miss).
        XCTAssertEqual(store.search("হাসি", limit: 20), correct)
        // Gibberish far from any token still returns nothing.
        XCTAssertTrue(store.search("এইটাখুবইঅদ্ভুতগিবারিশ", limit: 20).isEmpty)
    }
}
