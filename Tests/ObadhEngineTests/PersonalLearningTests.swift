import Foundation
import Testing

/// Learning, undo and the shared store against the real engine: what a word
/// typed in the keyboard does to later suggestions, how a backspace takes it
/// back, and how a clear from the app wins over a keyboard that is still
/// running (engine design 5.1, 5.4 and 11.13).
///
/// Each test uses its own client, store and directory, so nothing here touches
/// the shared client or the App Group.
@Suite(.serialized)
struct PersonalLearningTests {
    /// Not in the lexicon, and Bangla, so the engine learns it.
    static let word = "খটখটানয়"
    static let context = "আমি "

    private func client() -> ObadhEngineClient {
        let client = ObadhEngineClient()
        client.openModel(in: EngineTestBundle.bundle)
        return client
    }

    private func temporaryStore() throws -> PersonalStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("obadh-personal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return PersonalStore(directory: directory)
    }

    private func learnedAfterContext(_ client: ObadhEngineClient) -> Bool {
        client.nextWords(committed: Self.context, limit: 8).contains { $0.text == Self.word && $0.personal }
    }

    private func teach(_ client: ObadhEngineClient, times: Int = 3) -> [UInt64] {
        (0..<times).map { _ in client.learn(committed: Self.context, word: Self.word, event: .explicitKeep) }
    }

    @Test func aKeptWordIsLearnedAndProtectedAndUndoTakesItBack() {
        let client = client()
        #expect(!client.isProtected(Self.word))
        #expect(!learnedAfterContext(client))
        let receipts = teach(client)
        #expect(receipts.allSatisfy { $0 != 0 })
        #expect(client.isProtected(Self.word))
        #expect(learnedAfterContext(client))
        for receipt in receipts { client.unlearn(receipt) }
        #expect(!client.isProtected(Self.word))
        #expect(!learnedAfterContext(client))
    }

    @Test func nothingIsLearnedFromTextThatIsNotABanglaWord() {
        let client = client()
        #expect(client.learn(committed: "", word: ":)", event: .typed) == 0)
        #expect(client.learn(committed: "", word: "hello", event: .typed) == 0)
        #expect(client.learn(committed: "", word: "", event: .typed) == 0)
    }

    @Test func whatOneKeyboardSavesTheNextOneLoads() throws {
        let store = try temporaryStore()
        let first = client()
        let firstSync = PersonalSync(store: store, handle: first)
        firstSync.load()
        #expect(firstSync.state == .ready)
        _ = teach(first)
        firstSync.noteLearned()
        firstSync.save()
        #expect(store.storeURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)

        let second = client()
        let secondSync = PersonalSync(store: store, handle: second)
        secondSync.load()
        #expect(secondSync.state == .ready)
        #expect(second.isProtected(Self.word))
        #expect(learnedAfterContext(second))
    }

    /// The app clears while a keyboard holds learned words in memory: the
    /// keyboard is told and forgets, and nothing it saves afterwards brings
    /// the words back.
    @Test func aClearFromTheAppWinsOverARunningKeyboard() throws {
        let store = try temporaryStore()
        let keyboard = client()
        let sync = PersonalSync(store: store, handle: keyboard)
        sync.load()
        _ = teach(keyboard)
        sync.noteLearned()
        sync.save()

        let marker = try #require(store.requestClear().generation)
        #expect(marker == 1)
        #expect(store.storeURL.map { FileManager.default.fileExists(atPath: $0.path) } == false)

        sync.honourClearMarker()
        #expect(keyboard.generation == marker)
        #expect(!keyboard.isProtected(Self.word))
        #expect(!learnedAfterContext(keyboard))
        // A learn and a save after the clear write the cleared generation only.
        #expect(keyboard.learn(committed: "", word: "নতুনশব্দটা", event: .typed) != 0)
        sync.noteLearned()
        sync.save()
        let fresh = client()
        PersonalSync(store: store, handle: fresh).load()
        #expect(fresh.generation == marker)
        #expect(!fresh.isProtected(Self.word))
    }

    /// The keyboard missed the notification (it was not running, or the post
    /// was lost): its next save finds the marker ahead of it, clears instead of
    /// writing, and the old words stay gone.
    @Test func aKeyboardThatMissedTheClearNeverWritesTheOldWordsBack() throws {
        let store = try temporaryStore()
        let keyboard = client()
        let sync = PersonalSync(store: store, handle: keyboard)
        sync.load()
        _ = teach(keyboard)
        sync.noteLearned()

        let marker = try #require(store.requestClear().generation)
        sync.save()
        #expect(keyboard.generation == marker)
        #expect(!keyboard.isProtected(Self.word))
        #expect(store.storeURL.map { FileManager.default.fileExists(atPath: $0.path) } == false)

        let fresh = client()
        PersonalSync(store: store, handle: fresh).load()
        #expect(!fresh.isProtected(Self.word))
    }

    /// A store written before a clear the app made while no keyboard ran (the
    /// store file is back, the marker is ahead) loads empty.
    @Test func aStoreOlderThanTheMarkerLoadsEmpty() throws {
        let store = try temporaryStore()
        let writer = client()
        _ = teach(writer)
        let bytes = writer.exportStore()
        _ = try #require(store.requestClear().generation)
        try bytes.write(to: try #require(store.storeURL))

        let reader = client()
        let sync = PersonalSync(store: store, handle: reader)
        sync.load()
        #expect(sync.state == .ready)
        #expect(reader.generation == 1)
        #expect(!reader.isProtected(Self.word))
    }

    @Test func anUnreadableStoreIsMovedAsideAndTypingStartsFresh() throws {
        let store = try temporaryStore()
        let url = try #require(store.storeURL)
        try Data("not a personal store".utf8).write(to: url)
        let keyboard = client()
        let sync = PersonalSync(store: store, handle: keyboard)
        sync.load()
        #expect(sync.state == .ready)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let aside = try FileManager.default.contentsOfDirectory(atPath: try #require(store.directory).path)
            .filter { $0.hasPrefix(PersonalStore.storeName + ".unreadable-") }
        #expect(aside.count == 1)
    }
}
