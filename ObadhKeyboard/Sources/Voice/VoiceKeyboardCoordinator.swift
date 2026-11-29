import UIKit
import os

/// What the coordinator needs from the keyboard controller. Kept narrow so the voice
/// path cannot reach into typing state it has no business touching.
@MainActor
protocol VoiceKeyboardHost: AnyObject {
    var voiceHasFullAccess: Bool { get }
    var voiceDocument: TextDocumentEditing { get }
    var voiceInputAllowed: Bool { get }
    var voiceDocumentIdentifier: UUID? { get }
    /// Commit whatever word is being typed, so dictated text lands after it.
    func voiceWillBeginDictation()
    /// A short message in the suggestion strip, for something the user must act on;
    /// nil restores the suggestions.
    func voiceShowIndicator(_ phase: VoicePanelPhase?)
    func voiceMicStateDidChange(_ state: SuggestionMicControl.Mode)
    /// Run proxy edits with the controller's own text-change callbacks suppressed.
    /// Recheck destination immediately before editing. A refused edit must leave
    /// the app's final unacknowledged, so its Copy route remains available.
    func voicePerformTextUpdate(in documentIdentifier: UUID?, _ update: () -> Void) -> Bool
    func voiceOpenContainingApp(_ url: URL, completion: @escaping (Bool) -> Void)
}

extension VoiceKeyboardHost {
    var voiceInputAllowed: Bool { true }
    var voiceDocumentIdentifier: UUID? { nil }
}

/// Keyboard side of voice typing, one dictation at a time.
///
/// A keyboard cannot use the microphone, so the mic opens Obadh's voice screen,
/// which listens, shows the words, and releases the microphone once the text is
/// final. When the user comes back, this inserts that final text in one append and
/// acknowledges it. Nothing is written into the field while the user is speaking,
/// so there is nothing to rewrite, and nothing to jitter. See docs/voice-typing.md.
@MainActor
final class VoiceKeyboardCoordinator {
    private let log = Logger(subsystem: "org.unmukto.obadh.keyboard", category: "voice")
    weak var host: VoiceKeyboardHost?
    private static weak var presented: VoiceKeyboardCoordinator?
    private var isPresented = false
    private var isDelivering = false

    /// The dictation this keyboard is waiting for, with where its text will go.
    private var reconciler = VoiceDraftReconciler()
    private var snapshotObserver: VoiceDarwinObserver?
    private var lastCommandSeq: UInt64 = 0
    private var waitTimeout: DispatchWorkItem?
    private var problemDismissal: DispatchWorkItem?

    private let persistence: UserDefaults
    private let directoryProvider: () -> URL?
    private static let persistedKey = "voice.keyboard.pendingDictation"
    /// A slow result gets a notice, not deletion of the pending dictation.
    private let returnWait: TimeInterval

    private var directory: URL? { directoryProvider() }

    init(persistence: UserDefaults = .standard, returnWait: TimeInterval = 6,
         directory: @escaping () -> URL? = { VoiceSessionChannel.directory() }) {
        self.persistence = persistence
        self.returnWait = returnWait
        directoryProvider = directory
    }

    // MARK: Lifecycle, driven by the controller

    func hostWillAppear() {
        restorePending()
    }

    func hostDidAppear() {
        Self.presented?.hostDidDisappear()
        Self.presented = self
        isPresented = true
        if snapshotObserver == nil {
            snapshotObserver = VoiceDarwinObserver(name: VoiceSessionChannel.snapshotDarwinName) { [weak self] in
                self?.deliverIfReady()
            }
        }
        restorePending()
        log.notice("OBADH-VOICE return: pending=\(self.reconciler.isActive, privacy: .public) idMatch=\(self.reconciler.documentIdentifier == nil || self.reconciler.documentIdentifier == self.host?.voiceDocumentIdentifier, privacy: .public)")
        guard reconciler.isActive else { return }
        // Back from the voice screen: the text is usually final already; if the user
        // left mid-dictation it arrives within a moment.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isPresented, Self.presented === self else { return }
            self.restorePending()
            guard self.reconciler.isActive else { return }
            self.showProblem("ভয়েস লেখা তৈরি হচ্ছে। অবাধ অ্যাপে ফিরে দেখতে পারেন।")
        }
        waitTimeout?.cancel()
        waitTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + returnWait, execute: timeout)
        deliverIfReady()
    }

    func hostDidDisappear() {
        isPresented = false
        if Self.presented === self { Self.presented = nil }
        snapshotObserver = nil
        // Keep a pending dictation: disappearing is usually the trip to the voice
        // screen. A slow result remains pending until delivery or explicit editing.
        waitTimeout?.cancel()
        waitTimeout = nil
        problemDismissal?.cancel()
        problemDismissal = nil
    }

    // MARK: Mic

    func micTapped() {
        guard let host, host.voiceInputAllowed else { return }
        guard host.voiceHasFullAccess, directory != nil else {
            showProblem("ভয়েস টাইপিংয়ের জন্য সেটিংসে Allow Full Access চালু করুন")
            return
        }
        // Tapped again before the last dictation's text arrived. If it is final
        // by now it goes in first. If the app is still recognizing it, the app is
        // told, and puts its words before the new dictation's: starting the new
        // one must not lose them.
        deliverIfReady()
        var earlierID: String?
        if isPresented, Self.presented === self, reconciler.isActive,
           reconciler.isSameDestination(documentIdentifier: host.voiceDocumentIdentifier,
                                        contextBefore: host.voiceDocument.contextBeforeInput) {
            earlierID = reconciler.dictationID
            log.notice("OBADH-VOICE mic tapped while still waiting for the last dictation; the app keeps its words")
        }
        host.voiceWillBeginDictation()
        let dictationID = UUID().uuidString.lowercased()
        reconciler.begin(dictationID: dictationID, contextBefore: host.voiceDocument.contextBeforeInput,
                         documentIdentifier: host.voiceDocumentIdentifier)
        persistPending()
        // Disable delivery immediately, even before UIKit's disappearance callback.
        hostDidDisappear()
        log.notice("OBADH-VOICE opening the voice screen")
        host.voiceOpenContainingApp(VoiceSessionChannel.voiceURL(dictationID: dictationID, after: earlierID)) { [weak self] opened in
            guard let self, !opened, self.pending()?.dictationID == dictationID else { return }
            self.showProblem("অবাধ অ্যাপ খোলা যায়নি")
            self.clearPending()
            self.hostDidAppear()
        }
    }

    /// Once the user starts editing again, a delayed result must not suddenly
    /// append to a changed field. The app keeps the unacknowledged text for Copy.
    func finishBeforeTyping() {
        guard isPresented, Self.presented === self else { return }
        restorePending()
        guard reconciler.isActive else { return }
        log.notice("OBADH-VOICE skip: host input changed before delivery")
        clearPending()
        showProblem("ভয়েস লেখা অবাধ অ্যাপে আছে। সেখান থেকে কপি করুন।")
    }

    /// A focus change while presented is explicit abandonment of the destination.
    /// Preserve the app's copy; never insert a late result into another field.
    func hostInputDidChange() {
        finishBeforeTyping()
    }

    // MARK: Delivery

    func deliverIfReady() {
        guard isPresented, Self.presented === self, !isDelivering else { return }
        // Another controller may already have delivered or begun a newer trip.
        restorePending()
        guard reconciler.isActive, let host else { return }
        guard host.voiceInputAllowed,
              reconciler.isSameDestination(documentIdentifier: host.voiceDocumentIdentifier,
                                           contextBefore: host.voiceDocument.contextBeforeInput) else {
            log.notice("OBADH-VOICE skip: allowed=\(host.voiceInputAllowed, privacy: .public) not the field the dictation began in")
            clearPending()
            showProblem("ভয়েস লেখা অবাধ অ্যাপে আছে। সেখান থেকে কপি করুন।")
            return
        }
        guard
              let snapshot = readSnapshot(), snapshot.dictationID == reconciler.dictationID else {
            log.notice("OBADH-VOICE wait: no snapshot for this dictation yet")
            return
        }
        if let failure = snapshot.failure {
            log.notice("OBADH-VOICE skip: dictation failed")
            showProblem(Self.message(for: failure))
            clearPending()
            return
        }
        guard snapshot.transcript.isFinal else {
            log.notice("OBADH-VOICE wait: transcript not final, phase=\(String(describing: snapshot.phase), privacy: .public)")
            // Cancel publishes an idle, empty tombstone for this exact trip.
            if snapshot.phase == .idle { clearPending() }
            return
        }
        isDelivering = true
        defer { isDelivering = false }
        let id = snapshot.dictationID ?? ""
        // Consume before proxy callbacks can reenter or a successor can restore it.
        // The app retains its copy until acknowledgement (including if we crash).
        persistence.removeObject(forKey: Self.persistedKey)
        if reconciler.documentIdentifier != host.voiceDocumentIdentifier {
            log.notice("OBADH-VOICE same field under a new document identifier")
            reconciler.rebind(documentIdentifier: host.voiceDocumentIdentifier)
        }
        if let step = reconciler.step(for: snapshot) {
            let applied = host.voicePerformTextUpdate(in: reconciler.documentIdentifier) {
                if VoiceDraftWriter().apply(step, in: host.voiceDocument) == .stale {
                    // Nothing of ours is at the cursor to verify against; append the
                    // text where the cursor is.
                    let insertion = reconciler.fallbackInsertion(for: step)
                    if !insertion.isEmpty { host.voiceDocument.insertText(insertion) }
                }
            }
            guard applied else {
                log.notice("OBADH-VOICE skip: text update not applied")
                clearPending()
                showProblem("ভয়েস লেখা অবাধ অ্যাপে আছে। সেখান থেকে কপি করুন।")
                return
            }
        }
        log.notice("OBADH-VOICE inserted \(snapshot.transcript.text.count, privacy: .public) chars")
        send(.acknowledge, dictationID: id)
        clearPending()
    }

    private func clearPending() {
        waitTimeout?.cancel()
        waitTimeout = nil
        if pending()?.dictationID == reconciler.dictationID {
            persistence.removeObject(forKey: Self.persistedKey)
        }
        reconciler.end()
    }

    // MARK: Problems (the only words voice typing puts in the strip)

    private func showProblem(_ message: String) {
        host?.voiceShowIndicator(.problem(message))
        problemDismissal?.cancel()
        let dismissal = DispatchWorkItem { [weak self] in self?.host?.voiceShowIndicator(nil) }
        problemDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: dismissal)
    }

    private static func message(for failure: VoiceSessionFailure) -> String {
        switch failure {
        case .microphonePermissionDenied: "অবাধ অ্যাপে মাইক্রোফোনের অনুমতি দিন"
        case .noStreamingModel: "অবাধ অ্যাপে ভয়েস মডেল ডাউনলোড করুন"
        case .audioEngineFailed: "মাইক্রোফোন চালু করা যায়নি"
        case .interrupted: "অন্য একটি অ্যাপ মাইক্রোফোন ব্যবহার করছে"
        case .audioOverflow, .finishTimedOut: "পুরো লেখা তৈরি হয়নি। অবাধ অ্যাপে ফিরে লেখা কপি করুন।"
        case .deliveryUnavailable: "লেখা পাঠানো যায়নি। অবাধ অ্যাপে ফিরে লেখা কপি করুন।"
        }
    }

    // MARK: IPC

    private func readSnapshot() -> VoiceSessionSnapshot? {
        guard let directory else { return nil }
        return VoiceMessageFile.read(VoiceSessionSnapshot.self, from: VoiceSessionChannel.snapshotURL(in: directory))
    }

    private func send(_ kind: VoiceCommandKind, dictationID: String) {
        guard let directory else { return }
        // Wall-clock milliseconds, bumped past the last value: monotonic even across
        // keyboard process restarts, which reset any in-memory counter.
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        lastCommandSeq = max(lastCommandSeq + 1, now)
        let command = VoiceCommand(seq: lastCommandSeq, kind: kind, dictationID: dictationID, issuedAt: Date())
        do {
            try VoiceMessageFile.write(command, to: VoiceSessionChannel.commandURL(in: directory))
            VoiceDarwinNotifier.post(VoiceSessionChannel.commandDarwinName)
        } catch {
            log.error("OBADH-VOICE command write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Surviving the trip

    /// iOS often terminates the keyboard process while the user is in the app. The
    /// pending dictation (and where its text goes) is persisted, so the returning
    /// keyboard, a new process, still delivers it.
    private func persistPending() {
        if reconciler.isActive, let data = try? JSONEncoder().encode(reconciler) {
            persistence.set(data, forKey: Self.persistedKey)
        } else {
            persistence.removeObject(forKey: Self.persistedKey)
        }
    }

    private func restorePending() {
        reconciler = pending() ?? VoiceDraftReconciler()
    }

    private func pending() -> VoiceDraftReconciler? {
        guard let data = persistence.data(forKey: Self.persistedKey) else { return nil }
        return try? JSONDecoder().decode(VoiceDraftReconciler.self, from: data)
    }

    #if DEBUG
    /// `voice:problem|off` shows or clears a strip message, for reviewing on the
    /// simulator.
    func debugShowPanel(_ argument: String?) {
        switch argument {
        case "off": host?.voiceShowIndicator(nil)
        default: showProblem("অবাধ অ্যাপে ভয়েস মডেল ডাউনলোড করুন")
        }
    }
    #endif
}
