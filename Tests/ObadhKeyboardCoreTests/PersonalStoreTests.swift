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
        XCTAssertEqual(store.requestClear(), .cleared(1))
        XCTAssertEqual(store.readMarker(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
        XCTAssertEqual(store.requestClear(), .cleared(2))
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.markerURL), encoding: .utf8), "2\n")
    }

    func testASaveAfterAClearClearsInsteadOfWriting() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        XCTAssertEqual(store.requestClear(), .cleared(1))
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
        XCTAssertEqual(store.requestClear(), .cleared(1))
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, [])
    }

    /// A clear that cannot write its marker (a full disk, no access) reports
    /// failure and deletes nothing, so the keyboard's next save cannot bring
    /// back what the user believes is gone without the app saying so.
    func testAClearThatCannotWriteReportsItAndDeletesNothing() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        XCTAssertEqual(store.requestClear(), .refused)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
        XCTAssertEqual(store.readMarker(), 0)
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

    /// A marker that is there but cannot be read gives no generation known to
    /// be past what a running keyboard holds, so the clear is refused and
    /// reported, with nothing written or deleted.
    func testAClearOverAMarkerThatCannotBeReadIsRefused() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertEqual(store.requestClear(), .cleared(1))
        handle.words = ["আমি"]
        try handle.exportStore().write(to: XCTUnwrap(store.storeURL))
        let marker = try XCTUnwrap(store.markerURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: marker.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path) }
        XCTAssertNil(store.readMarker())
        XCTAssertEqual(store.requestClear(), .refused)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path)
        XCTAssertEqual(store.readMarker(), 1, "The marker is as it was")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))

        try Data("not a number".utf8).write(to: marker)
        XCTAssertEqual(store.requestClear(), .refused)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "not a number")
    }

    /// The marker moves first, so no keyboard loads or saves the words again,
    /// but a snapshot that could not be deleted is still on disk: the clear
    /// says it failed, and the next one deletes it.
    func testAClearThatCannotDeleteTheStoreReportsIt() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        let refusing = PersonalStore(directory: directory, fileManager: RefusingRemoval())
        XCTAssertEqual(refusing.requestClear(), .incomplete(1))
        XCTAssertEqual(store.readMarker(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
        XCTAssertEqual(store.requestClear(), .cleared(2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
    }

    private final class RefusingRemoval: FileManager, @unchecked Sendable {
        override func removeItem(at url: URL) throws {
            if url.lastPathComponent == PersonalStore.storeName { throw CocoaError(.fileWriteNoPermission) }
            try super.removeItem(at: url)
        }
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

    // MARK: One sync per engine

    func testEachEngineHasOneSyncThatDoesNotKeepItAlive() {
        let handle = FakeHandle()
        var made = 0
        let first = PersonalSync.shared(for: handle) { made += 1; return store }
        let again = PersonalSync.shared(for: handle) { made += 1; return store }
        XCTAssertTrue(first === again)
        XCTAssertEqual(made, 1, "The store is made once, with the sync")
        let otherHandle = FakeHandle()
        XCTAssertFalse(PersonalSync.shared(for: otherHandle) { store } === first)

        weak var released: FakeHandle?
        do {
            let passing = FakeHandle()
            released = passing
            PersonalSync.shared(for: passing) { store }.load()
        }
        XCTAssertNil(released, "An engine that goes away takes its sync's hold with it")
    }

    /// Loading again does nothing: what the engine learned since the first
    /// load is never replaced by the older snapshot on disk.
    func testASecondLoadNeverReplacesWhatWasLearnedSince() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        handle.words = ["আমি", "ভাত"]
        sync.noteLearned()
        sync.load()
        sync.retryIfUnloaded()
        XCTAssertEqual(handle.words, ["আমি", "ভাত"])
        XCTAssertEqual(handle.imports, 0, "Nothing was on disk at the first load")
        sync.save()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), handle.exportStore())
    }

    // MARK: Where the store lives

    private final class Container: FileManager, @unchecked Sendable {
        let group: URL?
        let own: URL
        init(group: URL?, own: URL) { self.group = group; self.own = own }
        override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? { group }
        override func urls(for directory: FileManager.SearchPathDirectory,
                           in domainMask: FileManager.SearchPathDomainMask) -> [URL] { [own] }
    }

    func testTheStoreIsInTheGroupOrInMemoryNeverWhereTheAppCannotClear() {
        let group = directory.appendingPathComponent("group", isDirectory: true)
        let own = directory.appendingPathComponent("own", isDirectory: true)
        let shared = PersonalStore.shared(fileManager: Container(group: group, own: own))
        XCTAssertEqual(shared.placement, .appGroup)
        XCTAssertEqual(shared.directory, group.appendingPathComponent("Library/Application Support/ObadhKeyboard", isDirectory: true))
        XCTAssertEqual(shared.strayDirectory, own.appendingPathComponent("ObadhKeyboard", isDirectory: true))

        XCTAssertFalse(PersonalStore.keepsLearningWhereTheAppCannotClear)
        let none = PersonalStore.shared(fileManager: Container(group: nil, own: own))
        XCTAssertEqual(none.placement, .memory)
        XCTAssertNil(none.directory)
        XCTAssertEqual(none.strayDirectory, own.appendingPathComponent("ObadhKeyboard", isDirectory: true))
    }

    /// What an earlier build learned in the process's own directory is out of
    /// the app's reach, so it goes with the 0.x data.
    func testLearningInTheProcesssOwnDirectoryIsRemoved() throws {
        let own = directory.appendingPathComponent("own/ObadhKeyboard", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for name in [PersonalStore.storeName, PersonalStore.legacySnapshotName, PersonalStore.markerName] {
            try Data("FAKE 0 আমি".utf8).write(to: own.appendingPathComponent(name))
        }
        let group = directory.appendingPathComponent("group", isDirectory: true)
        PersonalStore(directory: group, strayDirectory: own).removeLegacyData(defaults: nil)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: own.path), [])
    }

    func testTheProbeTellsWritableReadOnlyAndUnreachableApart() throws {
        XCTAssertEqual(store.access(), .writable)

        let readOnly = directory.appendingPathComponent("read-only", isDirectory: true)
        let inside = readOnly.appendingPathComponent("ObadhKeyboard", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inside.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inside.path) }
        XCTAssertEqual(PersonalStore(directory: inside, reachabilityProbe: readOnly).access(), .readOnly)

        let closed = directory.appendingPathComponent("closed", isDirectory: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        let unreachable = PersonalStore(
            directory: closed.appendingPathComponent("ObadhKeyboard", isDirectory: true), reachabilityProbe: closed)
        XCTAssertEqual(unreachable.access(), .unreachable)
        XCTAssertEqual(PersonalStore(directory: nil, placement: .memory).access(), .unreachable)
    }

    // MARK: A clear reaches the keyboard wherever the store is

    /// Container writable: the marker carries the clear.
    func testInAWritableGroupTheClearComesThroughTheMarker() {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        XCTAssertEqual(sync.access, .writable)
        XCTAssertTrue(sync.summary.contains("clear=marker"), sync.summary)
        sync.applyClear()
        XCTAssertEqual(handle.words, ["আমি"], "No clear was requested: the marker did not move")
        store.requestClear()
        sync.applyClear()
        XCTAssertEqual(handle.words, [])
        XCTAssertEqual(handle.generation, 1)
    }

    /// Container readable only (no Full Access): learning lives in memory over
    /// the group's snapshot, and the group's marker carries the clear.
    func testInAReadOnlyGroupLearningStaysInMemoryAndTheMarkerClearsIt() throws {
        let writer = FakeHandle()
        writer.words = ["আমি"]
        let writing = PersonalSync(store: store, handle: writer, now: { 1_000 })
        writing.load()
        writing.noteLearned()
        writing.save()
        let lock = directory.appendingPathComponent(PersonalStore.lockName)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: lock.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let saved = try Data(contentsOf: XCTUnwrap(store.storeURL))

        let (sync, handle) = loaded()
        XCTAssertEqual(sync.access, .readOnly)
        XCTAssertEqual(handle.words, ["আমি"], "The group's snapshot loads")
        handle.words = ["আমি", "ভাত"]
        sync.noteLearned()
        sync.save()
        XCTAssertTrue(sync.dirty, "Nothing could be written")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), saved)

        // The app can write the group; the keyboard reads its marker.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.path)
        XCTAssertEqual(store.requestClear(), .cleared(1))
        sync.applyClear()
        XCTAssertEqual(handle.words, [])
        XCTAssertEqual(handle.generation, 1)
    }

    /// No container: nothing on disk, and the notification itself clears.
    func testWithoutAContainerTheNotificationClearsWhatIsInMemory() {
        let memory = PersonalStore(directory: nil, placement: .memory)
        let handle = FakeHandle()
        let sync = PersonalSync(store: memory, handle: handle, now: { 1_000 })
        sync.load()
        XCTAssertEqual(sync.state, .ready)
        XCTAssertEqual(sync.access, .unreachable)
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertEqual(memory.requestClear(), .refused, "There is nothing on disk to clear")
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, ["আমি"], "No marker reaches memory")
        sync.applyClear()
        XCTAssertEqual(handle.words, [])
        XCTAssertEqual(handle.generation, 1)
        XCTAssertTrue(sync.summary.contains("container=absent store=memory"), sync.summary)
    }

    /// A container the keyboard cannot read at all looks empty: no marker,
    /// no snapshot. The notification clears what it holds all the same.
    func testWhenTheContainerCannotBeReadTheNotificationClears() throws {
        let closed = directory.appendingPathComponent("closed", isDirectory: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        let unreachable = PersonalStore(
            directory: closed.appendingPathComponent("ObadhKeyboard", isDirectory: true), reachabilityProbe: closed)
        let handle = FakeHandle()
        let sync = PersonalSync(store: unreachable, handle: handle, now: { 1_000 })
        sync.load()
        XCTAssertEqual(sync.access, .unreachable)
        handle.words = ["আমি"]
        sync.honourClearMarker()
        XCTAssertEqual(handle.words, ["আমি"])
        sync.applyClear()
        XCTAssertEqual(handle.words, [])
        XCTAssertTrue(sync.summary.contains("clear=notification-memory"), sync.summary)
    }

    /// The private directory (off by default): the keyboard clears its own
    /// files on the notification, since the app cannot reach them.
    func testAPrivateStoreIsClearedByTheKeyboardOnTheNotification() throws {
        let own = PersonalStore(directory: directory, placement: .privateDirectory)
        let handle = FakeHandle()
        let sync = PersonalSync(store: own, handle: handle, now: { 1_000 })
        sync.load()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(own.storeURL).path))
        sync.applyClear()
        XCTAssertEqual(handle.words, [])
        XCTAssertEqual(handle.generation, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(own.storeURL).path))
        XCTAssertTrue(sync.summary.contains("clear=notification-private"), sync.summary)
    }

    // MARK: Nothing learned outlives a clear, and nothing wipes it by accident

    /// The names an interrupted atomic write, an unreadable snapshot and the
    /// 0.x release leave beside the store, each holding learned words.
    private func writeLeftovers() throws -> [String] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = [
            PersonalStore.legacySnapshotName,
            PersonalStore.legacySnapshotName + ".sb-1a2b3c4d-Qw3rTy",
            PersonalStore.storeName + ".sb-5e6f7a8b-AsDfGh",
            PersonalStore.storeName + ".unreadable-1765000000",
            ".dat.nosync1a2b.XyZ123",
        ]
        for name in names {
            try Data("FAKE 0 আমি".utf8).write(to: directory.appendingPathComponent(name))
        }
        let saving = directory.appendingPathComponent("(A Document Being Saved By ObadhKeyboard)", isDirectory: true)
        try FileManager.default.createDirectory(at: saving, withIntermediateDirectories: true)
        try Data("FAKE 0 আমি".utf8).write(to: saving.appendingPathComponent(PersonalStore.storeName))
        return names + [saving.lastPathComponent]
    }

    private func entries() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    func testAClearRemovesEveryCopyOfWhatWasLearned() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        _ = try writeLeftovers()
        XCTAssertEqual(store.requestClear(), .cleared(1))
        XCTAssertEqual(try entries(), [PersonalStore.markerName, PersonalStore.lockName])
        XCTAssertEqual(store.readMarker(), 1)
    }

    func testTheZeroXRemovalTakesItsLeftoversAndKeepsTheStore() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        let leftovers = try writeLeftovers()
        let aside = PersonalStore.storeName + ".unreadable-1765000000"
        store.removeLegacyData(defaults: nil)
        let remaining = try entries()
        XCTAssertEqual(remaining, [PersonalStore.storeName, PersonalStore.lockName, aside],
                       "The store stays, and an aside copy goes only with a clear")
        XCTAssertEqual(Set(leftovers).subtracting(remaining), Set(leftovers).subtracting([aside]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), handle.exportStore())
    }

    /// A failed export is empty. Writing it would wipe the store, so the file
    /// stays as it was and the next save tries again.
    func testAnEmptyExportNeverReplacesTheStore() throws {
        let (sync, handle) = loaded()
        handle.words = ["আমি"]
        sync.noteLearned()
        sync.save()
        let saved = try Data(contentsOf: XCTUnwrap(store.storeURL))

        XCTAssertEqual(store.save(generation: handle.generation, export: { Data() }), .exportFailed)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), saved)

        let failing = FailingExport(handle)
        let failingSync = PersonalSync(store: store, handle: failing, now: { 1_000 })
        failingSync.load()
        failingSync.noteLearned()
        failingSync.save()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), saved)
        XCTAssertTrue(failingSync.dirty, "Still to be saved")
        failing.fails = false
        handle.words = ["আমি", "তুমি"]
        failingSync.save()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.storeURL)), handle.exportStore())
    }

    private final class FailingExport: PersonalStoreHandle {
        let base: FakeHandle
        var fails = true
        init(_ base: FakeHandle) { self.base = base }
        func importStore(_ bytes: Data, marker: UInt64, now: UInt64) -> UInt32 {
            base.importStore(bytes, marker: marker, now: now)
        }
        func exportStore() -> Data { fails ? Data() : base.exportStore() }
        var generation: UInt64 { base.generation }
        func clear(generation: UInt64) { base.clear(generation: generation) }
    }
}
