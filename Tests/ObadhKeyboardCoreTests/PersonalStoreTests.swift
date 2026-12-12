import Foundation
import XCTest
@testable import ObadhKeyboardCore

/// The file side of the personal store: the clear marker, saving, the states a
/// keyboard meets (locked device, no Full Access, a damaged file), and the
/// one-time removal of what the 0.x releases learned. The engine's own import
/// and clear rules are faked here and tested for real in ObadhEngineTests.
final class PersonalStoreTests: XCTestCase {
    /// Mirrors the engine's rules: an import older than the marker loads empty
    /// at the marker, a newer one is refused (13), anything else not written by
    /// `exportStore` is corrupt (12).
    private final class FakeHandle: PersonalStoreHandle {
        var words: [String] = []
        var generation: UInt64 = 0
        var imports = 0

        func importStore(_ bytes: Data, marker: UInt64, now: UInt64) -> UInt32 {
            imports += 1
            guard let text = String(data: bytes, encoding: .utf8), text.hasPrefix("FAKE "),
                  let stored = UInt64(text.split(separator: " ")[1]) else { return 12 }
            if stored > marker { return 13 }
            generation = marker
            words = stored < marker ? [] : text.split(separator: " ").dropFirst(2).map(String.init)
            return 0
        }

        func exportStore() -> Data {
            Data((["FAKE", String(generation)] + words).joined(separator: " ").utf8)
        }

        func clear(generation: UInt64) {
            guard generation > self.generation else { return }
            self.generation = generation
            words = []
        }
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("obadh-personal-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private var store: PersonalStore { PersonalStore(directory: directory) }

    private func loaded(_ handle: FakeHandle = FakeHandle()) -> (PersonalSync, FakeHandle) {
        let sync = PersonalSync(store: store, handle: handle, now: { 1_000 })
        sync.load()
        return (sync, handle)
    }

    func testAFreshDirectoryLoadsEmptyAndSavesOnlyWhatWasLearned() throws {
        let (sync, handle) = loaded()
        XCTAssertEqual(sync.state, .ready)
        sync.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path), "Nothing learned, nothing written")
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), handle.exportStore())
        XCTAssertFalse(sync.dirty)
    }

    func testTheMarkerCountsUpAndTheClearDeletesTheStore() throws {
        XCTAssertEqual(store.readMarker(), 0)
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertEqual(store.requestClear(), 1)
        XCTAssertEqual(store.readMarker(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
        XCTAssertEqual(store.requestClear(), 2)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.markerURL), encoding: .utf8), "2\n")
    }

    func testASaveAfterAClearClearsInsteadOfWriting() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        XCTAssertEqual(store.requestClear(), 1)
        sync.save()
        XCTAssertEqual(handle.generation, 1)
        XCTAssertEqual(handle.words, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
    }

    func testHonouringTheMarkerClearsOnceAndOnlyWhenItMoved() {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, ["আমি"], "No clear was requested")
        store.requestClear()
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, [])
        XCTAssertEqual(handle.generation, 1)
    }

    func testAStoreFromBeforeTheMarkerLoadsAtTheMarker() throws {
        let writer = FakeHandle()
        writer.words = ["আমি"]
        store.requestClear()
        store.requestClear()
        try writer.exportStore().write(to: XCTUnwrap(store.storeURL))
        let (sync, handle) = loaded()
        XCTAssertEqual(sync.state, .ready)
        XCTAssertEqual(handle.generation, 2)
        XCTAssertEqual(handle.words, [])
    }

    func testAnUnreadableStoreIsKeptAsideAndTheKeyboardCarriesOn() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: XCTUnwrap(store.storeURL))
        let (sync, _) = loaded()
        XCTAssertEqual(sync.state, .ready)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains(PersonalStore.storeName))
        XCTAssertEqual(names.filter { $0.hasPrefix(PersonalStore.storeName + ".unreadable-") }.count, 1)
    }

    /// Before the first unlock the files cannot be read: nothing loads, nothing
    /// is saved over them, and a later appearance loads them.
    func testFilesThatCannotBeReadYetAreNeverOverwritten() throws {
        let writer = FakeHandle()
        writer.words = ["আমি"]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = try XCTUnwrap(store.storeURL)
        try writer.exportStore().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

        let handle = FakeHandle()
        let sync = PersonalSync(store: store, handle: handle, now: { 1_000 })
        sync.load()
        XCTAssertEqual(sync.state, .unloaded)
        handle.words = ["তুমি"]
        sync.noteLearned()
        sync.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), writer.exportStore(), "The unreadable store was not replaced")

        sync.retryIfUnloaded()
        XCTAssertEqual(sync.state, .ready)
        XCTAssertEqual(handle.words, ["আমি"])
    }

    /// Without Full Access the container is read-only to the keyboard: learning
    /// stays in memory, the keyboard stops trying to write, and a clear from
    /// the app still applies.
    func testAReadOnlyContainerKeepsLearningInMemoryAndStillHonoursAClear() throws {
        let (sync, handle) = loaded()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertEqual(store.readMarker(), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertTrue(sync.dirty, "Nothing could be written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))

        // The app can write; the keyboard is told and forgets.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        XCTAssertEqual(store.requestClear(), 1)
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, [])
    }

    func testAMarkerThatIsNotANumberBlocksLoadingAndSaving() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not a number".utf8).write(to: XCTUnwrap(store.markerURL))
        XCTAssertNil(store.readMarker())
        let (sync, handle) = loaded()
        XCTAssertEqual(sync.state, .unloaded)
        XCTAssertEqual(handle.imports, 0)
        XCTAssertEqual(store.save(generation: 0, export: handle.exportStore), .failed)
    }

    func testTheZeroXDataIsRemovedOnce() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let snapshot = directory.appendingPathComponent(PersonalStore.legacySnapshotName)
        try Data([1, 2, 3]).write(to: snapshot)
        let suite = "obadh-personal-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["আমি": [1, 2]], forKey: PersonalStore.legacyLearnedWordsKey)
        defaults.set(true, forKey: "keyboard.autoInsertCorrections")

        store.removeLegacyData(defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
        XCTAssertNil(defaults.object(forKey: PersonalStore.legacyLearnedWordsKey))
        XCTAssertEqual(defaults.object(forKey: "keyboard.autoInsertCorrections") as? Bool, true, "Settings stay")
        store.removeLegacyData(defaults: defaults)
    }
}
