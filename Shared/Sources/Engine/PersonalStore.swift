import Foundation
import notify

/// The user's personal store on disk, shared by the app and the keyboard
/// through the App Group (engine design 5.4).
///
/// - The keyboard is the one writer. It saves the engine's `OBPERSONAL_V4`
///   snapshot with an atomic replace.
/// - The app clears by raising a durable clear marker (a generation number)
///   and deleting the snapshot, with every other copy of what was learned
///   beside it, in the same locked transaction. The engine
///   loads any snapshot of an older generation as an empty store, and a
///   running keyboard checks the marker before every save, so cleared data
///   never comes back.
/// - The marker check and the replace are serialized across the two
///   processes by an advisory lock on a file beside them.
/// - Where the keyboard stands with the App Group decides the rest
///   (`Placement`, `Access`, docs/autocorrect.md):
///   - it can write the group: the store and the marker are shared, as above;
///   - it can only read it: learning lives in memory, loaded from the
///     group's snapshot, and a clear reaches it through the group's marker;
///   - it has no container, or cannot read it: nothing of the app's reaches
///     the keyboard but the clear notification. Learning lives in memory (see
///     `keepsLearningWhereTheAppCannotClear`), and the notification itself
///     clears it.
/// - Before the first unlock the files cannot be read. That is not a corrupt
///   store: nothing is saved until a later load succeeds.
/// - The directory holds nothing but learning: the snapshot, the marker, the
///   lock, aside copies of an unreadable snapshot, and what the 0.x releases
///   wrote. An atomic write that is cut short (the process killed, a full
///   disk) can leave a temporary sibling holding learned words.
struct PersonalStore: @unchecked Sendable {
    enum Read: Equatable {
        /// No snapshot on disk.
        case absent
        case bytes(Data)
        /// The file exists but cannot be read now (a locked device, no access).
        case unavailable
    }

    static let storeName = "personal.obpersonal"
    static let markerName = "personal.clear"
    static let lockName = "personal.lock"
    /// Posted by the app after a clear, so a running keyboard applies it at once.
    static let clearedNotification = "org.unmukto.obadh.keyboard.personal-cleared"
    /// Learned data of the 0.x engine releases, dropped once (see CHANGELOG.md).
    static let legacySnapshotName = "personal-autosuggest.snapshot"
    static let legacyLearnedWordsKey = "keyboard.learnedWords"

    /// Where the store lives, decided once per process from the App Group.
    enum Placement: String, Equatable {
        /// In the App Group, beside the marker the app's clear raises.
        case appGroup
        /// In the process's own Application Support, which the app cannot
        /// reach: only a running keyboard, told by the notification, clears it.
        case privateDirectory
        /// Nowhere on disk: the process has no App Group container.
        case memory
    }

    /// What the process can do with the store's directory, probed when asked.
    enum Access: String, Equatable {
        case writable
        /// The marker and the snapshot can be read, nothing written.
        case readOnly
        /// Not even the marker can be read: a clear from the app reaches the
        /// keyboard only through the notification.
        case unreachable
    }

    /// Whether learning is kept in the keyboard's own Application Support when
    /// there is no App Group container. The app's clear cannot reach that
    /// directory: a keyboard running when Clear is tapped clears it on the
    /// notification, but one that is not running would load the words again.
    /// Off, so without a container learning lives in memory only and a clear
    /// always reaches all of it. The one switch for this product choice.
    static let keepsLearningWhereTheAppCannotClear = false

    let directory: URL?
    let placement: Placement
    /// The directory whose listing shows the store can be reached at all: the
    /// App Group container, or the directory above the store's.
    private let reachabilityProbe: URL?
    /// The process's own `Application Support/ObadhKeyboard` when it is not
    /// the store's directory: anything learned there is deleted with the 0.x
    /// data, since no clear from the app can reach it.
    let strayDirectory: URL?
    private let fileManager: FileManager

    init(directory: URL?, placement: Placement = .appGroup, reachabilityProbe: URL? = nil,
         strayDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.directory = directory
        self.placement = directory == nil ? .memory : placement
        self.reachabilityProbe = reachabilityProbe ?? directory?.deletingLastPathComponent()
        self.strayDirectory = strayDirectory == directory ? nil : strayDirectory
        self.fileManager = fileManager
    }

    /// The App Group's `Library/Application Support/ObadhKeyboard`. Without a
    /// container, memory only (or the process's own Application Support, see
    /// `keepsLearningWhereTheAppCannotClear`).
    static func shared(fileManager: FileManager = .default) -> PersonalStore {
        let own = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ObadhKeyboard", isDirectory: true)
        if let group = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: ObadhIdentity.appGroupID) {
            return PersonalStore(
                directory: group.appendingPathComponent("Library/Application Support/ObadhKeyboard", isDirectory: true),
                placement: .appGroup, reachabilityProbe: group, strayDirectory: own, fileManager: fileManager)
        }
        if keepsLearningWhereTheAppCannotClear, let own {
            return PersonalStore(directory: own, placement: .privateDirectory, fileManager: fileManager)
        }
        return PersonalStore(directory: nil, placement: .memory, strayDirectory: own, fileManager: fileManager)
    }

    /// Whether the app's clear marker governs this store: the app writes it in
    /// the App Group, and the keyboard can read it there.
    var appClearsThroughMarker: Bool { placement == .appGroup && access() != .unreachable }

    /// Probes the directory: writable when the lock file can be opened for
    /// writing, read-only when the container can still be listed. File I/O.
    func access() -> Access {
        guard let directory, let lockURL else { return .unreachable }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        if descriptor >= 0 {
            close(descriptor)
            return .writable
        }
        guard let reachabilityProbe, (try? fileManager.contentsOfDirectory(atPath: reachabilityProbe.path)) != nil
        else { return .unreachable }
        return .readOnly
    }

    var storeURL: URL? { directory?.appendingPathComponent(Self.storeName, isDirectory: false) }
    var markerURL: URL? { directory?.appendingPathComponent(Self.markerName, isDirectory: false) }
    private var lockURL: URL? { directory?.appendingPathComponent(Self.lockName, isDirectory: false) }

    // MARK: - Reading

    /// The clear marker: 0 when none was ever written, nil when it cannot be read now.
    func readMarker() -> UInt64? {
        guard let url = markerURL else { return 0 }
        switch read(url) {
        case .absent: return 0
        case .unavailable: return nil
        case let .bytes(data):
            // A marker that is not a number was not written by Obadh: nothing is
            // loaded or saved against it.
            return UInt64(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func readStore() -> Read {
        guard let url = storeURL else { return .absent }
        return read(url)
    }

    private func read(_ url: URL) -> Read {
        do {
            return .bytes(try Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .absent
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return .absent
        } catch {
            return fileManager.fileExists(atPath: url.path) ? .unavailable : .absent
        }
    }

    // MARK: - Writing

    /// Saves a snapshot unless the marker has moved past `generation`, in which
    /// case the caller clears to the marker and nothing is written. An empty
    /// export is a failed one (the engine's snapshot always has a header), and
    /// it never replaces the file: that would wipe everything learned.
    func save(generation: UInt64, export: () -> Data) -> SaveOutcome {
        guard let storeURL else { return .failed }
        return withLock { () -> SaveOutcome in
            guard let marker = readMarker() else { return .failed }
            if marker > generation { return .cleared(marker) }
            let data = export()
            guard !data.isEmpty else { return .exportFailed }
            do {
                try data.write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return .saved
            } catch {
                return .failed
            }
        } ?? .failed
    }

    enum SaveOutcome: Equatable {
        case saved
        /// The app cleared to this generation; nothing was written.
        case cleared(UInt64)
        /// The engine gave no snapshot; the file was left as it was.
        case exportFailed
        /// The file could not be written (no write access, a full disk).
        case failed
    }

    /// What a clear did.
    enum ClearOutcome: Equatable {
        /// The marker is at this generation and nothing learned is left beside it.
        case cleared(UInt64)
        /// The marker moved to this generation, so no keyboard loads or saves
        /// what was learned before it, but something could not be deleted: it
        /// stays on disk until a clear succeeds.
        case incomplete(UInt64)
        /// Nothing was written or deleted: a marker that exists but cannot be
        /// read (before the first unlock, or not a number) gives no generation
        /// known to be past what a running keyboard holds, or the marker could
        /// not be written.
        case refused

        /// The generation the marker moved to, nil when it did not move.
        var generation: UInt64? {
            switch self {
            case let .cleared(generation), let .incomplete(generation): generation
            case .refused: nil
            }
        }
    }

    /// The app's clear: raises the marker past every snapshot written so far
    /// and deletes everything else in the directory (the snapshot, its aside
    /// copies, the 0.x snapshot, temporary files an interrupted write left), in
    /// one locked transaction. File I/O: call it off the main thread.
    @discardableResult
    func requestClear() -> ClearOutcome {
        guard let markerURL, let directory else { return .refused }
        return withLock { () -> ClearOutcome in
            guard let current = readMarker() else { return .refused }
            let next = current &+ 1
            do {
                try Data("\(next)\n".utf8).write(
                    to: markerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                return .refused
            }
            let left = removeEntries(in: directory) { $0 != Self.markerName && $0 != Self.lockName }
            return left.isEmpty ? .cleared(next) : .incomplete(next)
        } ?? .refused
    }

    /// Keeps an unreadable snapshot as `<name>.unreadable-<timestamp>` so the
    /// next save does not overwrite it.
    func moveStoreAside(now: Date = Date()) {
        guard let storeURL else { return }
        let aside = storeURL.deletingLastPathComponent().appendingPathComponent(
            "\(Self.storeName).unreadable-\(Int(now.timeIntervalSince1970))", isDirectory: false)
        try? fileManager.removeItem(at: aside)
        try? fileManager.moveItem(at: storeURL, to: aside)
    }

    /// Deletes what the 0.x releases learned, with any temporary file an
    /// interrupted write left beside it. Their formats do not import into the
    /// engine's store, so they are dropped once, wherever they can be. Runs
    /// under the lock, so no write in progress loses its temporary file. File
    /// I/O: call it off the main thread.
    func removeLegacyData(defaults: UserDefaults?) {
        if let directory {
            _ = withLock { _ = removeEntries(in: directory, where: Self.isLegacyOrLeftover) }
        }
        // Anything learned in the process's own directory while it is not the
        // store's (an earlier release without a container) is out of the
        // app's reach: it goes whole.
        if let strayDirectory {
            _ = removeEntries(in: strayDirectory) { _ in true }
        }
        if let defaults, defaults.object(forKey: Self.legacyLearnedWordsKey) != nil {
            defaults.removeObject(forKey: Self.legacyLearnedWordsKey)
        }
    }

    /// The 0.x snapshot and its temporary siblings, and the temporary files of
    /// an atomic write that was cut short: Foundation names them after the
    /// file (`<name>.sb-…` in a sandbox), hides them (`.dat…`), or puts them in
    /// a "(A Document Being Saved By …)" folder. Never the snapshot, the
    /// marker, the lock or an aside copy.
    static func isLegacyOrLeftover(_ name: String) -> Bool {
        name.hasPrefix(legacySnapshotName) || name.hasPrefix(".") || name.contains(".sb-")
            || name.hasPrefix("(A Document Being Saved By")
    }

    /// Deletes the entries `shouldRemove` picks and returns the names of those
    /// still there afterwards. A directory that cannot be listed while it
    /// exists counts as one entry left.
    private func removeEntries(in directory: URL, where shouldRemove: (String) -> Bool) -> [String] {
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directory.path)
        } catch {
            return fileManager.fileExists(atPath: directory.path) ? [directory.lastPathComponent] : []
        }
        var left: [String] = []
        for name in names where shouldRemove(name) {
            let url = directory.appendingPathComponent(name)
            do {
                try fileManager.removeItem(at: url)
            } catch {
                if fileManager.fileExists(atPath: url.path) { left.append(name) }
            }
        }
        return left
    }

    /// Runs `body` holding the interprocess lock; nil when the lock cannot be
    /// taken (no write access).
    private func withLock<T>(_ body: () -> T) -> T? {
        guard let directory, let lockURL else { return nil }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return nil }
        defer { flock(descriptor, LOCK_UN) }
        return body()
    }
}

/// The engine's personal store as the keyboard holds it: what `PersonalSync`
/// needs of the handle.
protocol PersonalStoreHandle: AnyObject {
    /// `obadh_personal_import` status: 0 ok, 11 newer engine, 12 corrupt,
    /// 13 newer than the marker, 14 too large.
    func importStore(_ bytes: Data, marker: UInt64, now: UInt64) -> UInt32
    func exportStore() -> Data
    var generation: UInt64 { get }
    func clear(generation: UInt64)
}

/// Keeps the keyboard's store and the file in step. The engine's personal
/// store is one per process, so is its sync: every controller gets the same
/// one from `shared(for:store:)`, and a second controller's load never
/// replaces what the first learned and has not saved. Thread-safe: calls from
/// different engine queues are serialized on its own lock, taken before the
/// store's file lock and the engine's.
final class PersonalSync: @unchecked Sendable {
    enum State: Equatable {
        /// Not loaded yet, or the last load could not read the files: nothing
        /// is saved, so a store that is there but unreadable is never replaced.
        case unloaded
        case ready
    }

    let store: PersonalStore
    private let reference: HandleReference
    private let now: () -> UInt64
    private let lock = NSLock()
    private var _state = State.unloaded
    /// Learned since the last save.
    private var _dirty = false
    /// The last save could not write (no Full Access): stop trying until the next load.
    private var writable = true
    private var saveScheduled = false
    /// What the process could do with the store's directory at the last load.
    private var _access: PersonalStore.Access?
    private var clearToken: Int32?

    var state: State { lock.withLock { _state } }
    var dirty: Bool { lock.withLock { _dirty } }
    var access: PersonalStore.Access? { lock.withLock { _access } }

    /// A sync that keeps `handle` alive. Controllers use `shared(for:store:)`.
    init(store: PersonalStore, handle: PersonalStoreHandle,
         now: @escaping () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970)) }) {
        self.store = store
        self.reference = .strong(handle)
        self.now = now
    }

    private init(store: PersonalStore, weakHandle handle: PersonalStoreHandle) {
        self.store = store
        self.reference = .weak(WeakHandle(handle))
        self.now = { UInt64(max(0, Date().timeIntervalSince1970)) }
    }

    deinit {
        if let clearToken { notify_cancel(clearToken) }
    }

    // MARK: One per engine

    /// The process's sync for `handle`, made over `store()` the first time.
    /// The registry holds the sync and the sync holds the handle weakly, so
    /// the process-wide engine keeps one sync for the life of the process and
    /// an engine that goes away takes nothing with it.
    static func shared(for handle: PersonalStoreHandle, store: () -> PersonalStore) -> PersonalSync {
        registry.sync(for: handle) { PersonalSync(store: store(), weakHandle: handle) }
    }

    private static let registry = Registry()

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var syncs: [ObjectIdentifier: PersonalSync] = [:]

        func sync(for handle: PersonalStoreHandle, make: () -> PersonalSync) -> PersonalSync {
            lock.withLock {
                syncs = syncs.filter { $0.value.handle != nil }
                let key = ObjectIdentifier(handle)
                if let sync = syncs[key], sync.handle === handle { return sync }
                let sync = make()
                syncs[key] = sync
                return sync
            }
        }
    }

    private enum HandleReference {
        case strong(PersonalStoreHandle)
        case weak(WeakHandle)
    }

    private final class WeakHandle {
        weak var handle: PersonalStoreHandle?
        init(_ handle: PersonalStoreHandle) { self.handle = handle }
    }

    private var handle: PersonalStoreHandle? {
        switch reference {
        case let .strong(handle): handle
        case let .weak(box): box.handle
        }
    }

    // MARK: Loading and saving

    /// Loads the snapshot against the marker, once per process: the engine's
    /// store then holds everything learned since, so a later load would only
    /// replace it with an older copy. A clear the app requests later reaches
    /// it through the marker (`honourClearMarker`); a snapshot is never newer
    /// than the marker, so the marker is the one thing on disk that can be
    /// ahead of the engine.
    func load() {
        lock.withLock {
            guard _state == .unloaded, let handle else { return }
            _access = store.access()
            guard let marker = store.readMarker() else { return }
            switch store.readStore() {
            case .unavailable:
                return
            case .absent:
                break
            case let .bytes(data):
                let status = handle.importStore(data, marker: marker, now: now())
                switch status {
                case 0:
                    break
                case 11, 12, 13, 14:
                    store.moveStoreAside()
                default:
                    return
                }
            }
            if marker > handle.generation { handle.clear(generation: marker) }
            _state = .ready
            writable = true
            _dirty = false
        }
    }

    /// Applies a clear the app has requested since the store was loaded.
    func honourClearMarker() {
        lock.withLock { honourMarker() }
    }

    private func honourMarker() {
        guard let handle, let marker = store.readMarker(), marker > handle.generation else { return }
        handle.clear(generation: marker)
        _dirty = false
    }

    /// The app cleared: what the keyboard holds goes. Through the marker when
    /// the keyboard reads the app's marker; otherwise nothing of the app's
    /// reaches the keyboard but this call, so it clears what it holds itself
    /// (and, for a private directory, the files there).
    func applyClear() {
        lock.withLock {
            guard let handle else { return }
            let access = _access ?? store.access()
            switch (store.placement, access) {
            case (.appGroup, .writable), (.appGroup, .readOnly):
                honourMarker()
            case (.privateDirectory, _):
                let generation = store.requestClear().generation ?? (handle.generation &+ 1)
                handle.clear(generation: max(generation, handle.generation &+ 1))
                _dirty = false
            case (.appGroup, .unreachable), (.memory, _):
                handle.clear(generation: handle.generation &+ 1)
                _dirty = false
            }
        }
    }

    /// Clears on the app's notification, from now until the sync goes away.
    /// Once per sync, however many controllers ask.
    func observeClears() {
        lock.withLock {
            guard clearToken == nil else { return }
            var token: Int32 = 0
            let status = notify_register_dispatch(
                PersonalStore.clearedNotification, &token, Self.clearQueue
            ) { @Sendable [weak self] _ in
                self?.applyClear()
            }
            if status == NOTIFY_STATUS_OK { clearToken = token }
        }
    }

    private static let clearQueue = DispatchQueue(label: "org.unmukto.obadh.personal-clear", qos: .userInitiated)

    func noteLearned() {
        lock.withLock { _dirty = true }
    }

    /// Saves `delay` after the first learn since the last save, so a burst of
    /// typing is written once.
    func scheduleSave(on queue: DispatchQueue, after delay: TimeInterval) {
        let schedule = lock.withLock { () -> Bool in
            guard !saveScheduled else { return false }
            saveScheduled = true
            return true
        }
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + delay, execute: TypingSignposts.queued("personal_save") { [self] in
            lock.withLock { saveScheduled = false }
            save()
        })
    }

    /// Saves when something was learned since the last save.
    func save() {
        lock.withLock {
            guard _state == .ready, _dirty, writable, let handle else { return }
            switch store.save(generation: handle.generation, export: handle.exportStore) {
            case .saved:
                _dirty = false
            case let .cleared(marker):
                handle.clear(generation: marker)
                _dirty = false
            case .exportFailed:
                // Still dirty: the next save tries again.
                break
            case .failed:
                writable = false
            }
        }
    }

    /// The next `load` reads the files again (used when the keyboard appears,
    /// so a store unreadable before the first unlock is picked up later).
    func retryIfUnloaded() {
        if state == .unloaded { load() } else { lock.withLock { writable = true } }
    }

    /// One line for the device log: where the store is, what the process can
    /// do there, and whether it loaded.
    var summary: String {
        lock.withLock {
            let container = store.placement == .appGroup ? "present" : "absent"
            return "container=\(container) store=\(store.placement.rawValue) "
                + "access=\(_access?.rawValue ?? "unknown") state=\(_state == .ready ? "ready" : "unloaded") "
                + "clear=\(clearPath)"
        }
    }

    /// How a clear from the app reaches this process.
    private var clearPath: String {
        switch (store.placement, _access) {
        case (.appGroup, .writable?), (.appGroup, .readOnly?): "marker"
        case (.privateDirectory, _): "notification-private"
        default: "notification-memory"
        }
    }
}
