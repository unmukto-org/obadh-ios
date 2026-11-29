import AVFoundation
import Combine
import UIKit
import os

/// The app side of voice typing, one dictation at a time.
///
///     keyboard mic ─▶ Obadh voice screen, already listening
///                      │  speak (text appears on this screen)
///                      ▼  Done, a long pause, or leaving the screen
///                    finishing ─▶ final text; microphone released at once
///                      │
///     keyboard ◀───────┘  on ◀ Back: the keyboard inserts the final text and
///                         acknowledges; the text is then forgotten here
///
/// The microphone runs only while the voice screen is in front. There is no warm
/// session, no background recording, and no indicator between dictations. While
/// dictating nothing crosses to the keyboard: the text is shown on this screen and
/// handed over once, when it is final.
///
/// One dictation has the microphone. At most one more, the one before it, may
/// still be writing its last words (see `handOver`).
@MainActor
final class VoiceSessionController: ObservableObject {
    static let shared = VoiceSessionController()

    @Published private(set) var phase: VoiceSessionPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            log.notice("OBADH-VOICE phase \(oldValue.rawValue, privacy: .public) -> \(self.phase.rawValue, privacy: .public)")
        }
    }
    /// Audio buffers are arriving right now (watchdog-measured, not assumed).
    @Published private(set) var isAudioFlowing = false
    /// What the screen shows and the keyboard inserts: the recognized words with
    /// the user's punctuation merged in.
    @Published private(set) var transcript = VoiceTranscript.empty
    /// Punctuation tapped in during this dictation, oldest first.
    @Published private(set) var marks: [VoicePunctuation.Placed] = []
    /// The recognizer's words alone, for the dictation that has the microphone.
    private var recognized = VoiceTranscript.empty
    /// The finished text of the dictations before this one that the keyboard was
    /// still waiting for when its mic was tapped again. It goes in first, under
    /// this dictation's id (see `handOver`).
    private var earlierText = ""
    /// The dictation before this one, when the mic was tapped again while it was
    /// still finishing: closed to audio, writing its last words.
    private var closing: ClosingDictation?
    /// What asked the dictation to stop, for the log.
    private var stopReason = ""

    private final class ClosingDictation {
        let id: String
        /// The generation its pipeline's callbacks were wired under.
        let attempt: UInt64
        let pipeline: any VoiceRecognizing
        var recognized: VoiceTranscript
        var marks: [VoicePunctuation.Placed]
        var deadline: Task<Void, Never>?

        init(id: String, attempt: UInt64, pipeline: any VoiceRecognizing,
             recognized: VoiceTranscript, marks: [VoicePunctuation.Placed]) {
            self.id = id
            self.attempt = attempt
            self.pipeline = pipeline
            self.recognized = recognized
            self.marks = marks
        }

        var text: String { VoicePunctuation.merge(recognized, marks: marks).text }
    }

    /// The longest a dictation that has handed over to the next one (see
    /// `handOver`) may take to write its last words. Past this it ends with what
    /// it has shown. The same figure as obadh-macos.
    static let handOverDeadline: TimeInterval = 0.4
    private var nextMarkID = 0
    @Published private(set) var failure: VoiceSessionFailure?
    @Published private(set) var dictationID: String?

    /// The finished text is waiting for the keyboard to insert it.
    var hasFinalText: Bool { transcript.isFinal && dictationID != nil && failure == nil }
    /// Copy is for recovery only. Right after a normal dictation the keyboard is
    /// about to insert the text itself, and a Copy there invites pasting it a
    /// second time. It is offered once the app is opened some other way (text the
    /// keyboard did not insert) and whenever the dictation failed.
    @Published var offersCopy = true

    let levels = VoiceLevelFeed()

    private let log = Logger(subsystem: "org.unmukto.obadh", category: "voice")
    private let modelConfiguration: () -> VoiceRecognitionPipeline.StreamingConfiguration?
    private let permission: () async -> Bool
    private let configureSession: () throws -> Void
    private let deactivateSession: () -> Void
    private let makePipeline: () -> any VoiceRecognizing
    private let finishTimeout: TimeInterval
    private let handOverDeadline: TimeInterval
    private let directory: URL?
    private let levelWriter: VoiceLevelWriter?
    private let capture: any VoiceAudioCapturing
    private var pipeline: (any VoiceRecognizing)?
    private var commandObserver: VoiceDarwinObserver?
    private var watchdogTimer: Timer?
    /// When the audio last held voice (a quiet or unclear word must not end a
    /// dictation, so this is voice activity, not recognized text).
    private var lastVoiceAt: CFTimeInterval = 0
    private var snapshotSeq: UInt64 = 0
    private var lastCommandSeq: UInt64 = 0
    private var notificationTokens: [NSObjectProtocol] = []
    /// Invalidates every callback and suspended permission request from an old trip.
    private var generation: UInt64 = 0
    private var finishDeadline: Task<Void, Never>?
    private var postRollTask: Task<Void, Never>?
    private var modelDeadline: Task<Void, Never>?
    private var recognizerReady = false
    private var recoveryAttempted = false
    /// Keeps the app running long enough to finish a dictation the user left mid-way.
    private var finishingTask: UIBackgroundTaskIdentifier = .invalid
    /// Buffers arrive every ~50 ms; this long without one means the engine stalled.
    private static let audioStallThreshold: CFTimeInterval = 0.8
    /// How long a freshly started engine may take to deliver its first buffer.
    private static let audioStartThreshold: CFTimeInterval = 3

    init(
        directory: URL? = VoiceSessionChannel.directory(),
        capture: (any VoiceAudioCapturing)? = nil,
        makePipeline: @escaping () -> any VoiceRecognizing = { VoiceRecognitionPipeline() },
        modelConfiguration: @escaping () -> VoiceRecognitionPipeline.StreamingConfiguration? = {
            VoiceModelLibrary.shared.activeStreamingConfiguration()
        },
        permission: @escaping () async -> Bool = { await VoiceSessionController.ensureMicrophonePermission() },
        configureSession: @escaping () throws -> Void = { try VoiceSessionController.configureAudioSession() },
        deactivateSession: @escaping () -> Void = {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        },
        finishTimeout: TimeInterval = VoiceSessionTiming.finishTimeout,
        handOverDeadline: TimeInterval = VoiceSessionController.handOverDeadline,
        observeSystem: Bool = true
    ) {
        self.directory = directory
        self.modelConfiguration = modelConfiguration
        self.permission = permission
        self.configureSession = configureSession
        self.deactivateSession = deactivateSession
        self.makePipeline = makePipeline
        self.finishTimeout = finishTimeout
        self.handOverDeadline = handOverDeadline
        levelWriter = directory.flatMap { VoiceLevelWriter(url: VoiceSessionChannel.levelsURL(in: $0)) }
        self.capture = capture ?? VoiceAudioCapture(levelWriter: levelWriter)
        levels.attach(directory.map(VoiceSessionChannel.levelsURL(in:)))
        snapshotSeq = UInt64(Date().timeIntervalSince1970 * 1000)
        if let directory,
           let saved = VoiceMessageFile.read(VoiceSessionSnapshot.self, from: VoiceSessionChannel.snapshotURL(in: directory)),
           saved.transcript.isFinal, saved.dictationID != nil {
            recognized = saved.transcript
            transcript = saved.transcript
            dictationID = saved.dictationID
            failure = saved.failure
            snapshotSeq = max(snapshotSeq, saved.seq)
        }
        if observeSystem {
            observeCommands()
            observeLifecycle()
        }
    }

    // MARK: Entry points

    /// The keyboard opened `obadh://voice?d=<id>`: start dictating at once. With
    /// `after=<id>` the keyboard was still waiting for that dictation's text when
    /// its mic was tapped again.
    func handleVoiceURL(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let id = items?.first(where: { $0.name == VoiceSessionChannel.dictationQueryItem })?.value else { return }
        let earlier = items?.first(where: { $0.name == VoiceSessionChannel.earlierDictationQueryItem })?.value
        Task { await startDictation(id, after: earlier) }
    }

    /// `earlierID` is the dictation the keyboard was still waiting for, in the
    /// same field, when its mic was tapped again. If that is the dictation here,
    /// its words are kept and go in before the new one's (see `handOver`).
    /// Otherwise the new dictation replaces whatever was here.
    func startDictation(_ id: String, after earlierID: String? = nil) async {
        guard !id.isEmpty, dictationID != id else { return }
        if let earlierID, earlierID == dictationID, failure == nil {
            handOver(to: id)
        } else {
            release()
            clearTranscript()
        }
        let attempt = generation
        dictationID = id
        stopReason = ""
        failure = nil
        phase = .starting
        guard publishNow() else { fail(.deliveryUnavailable); return }
        let allowed = await permission()
        guard generation == attempt, dictationID == id else { return }
        guard !Task.isCancelled else { cancelDictation(); return }
        guard allowed else {
            fail(.microphonePermissionDenied)
            return
        }
        guard let streaming = modelConfiguration() else {
            fail(.noStreamingModel)
            return
        }
        let pipeline = makePipeline()
        self.pipeline = pipeline
        wirePipeline(pipeline, attempt: attempt)
        // Arm before capture/model load so cold-start audio belongs to this trip.
        pipeline.begin(dictationID: id)
        do {
            try configureSession()
            try capture.start()
        } catch {
            log.error("OBADH-VOICE audio start failed: \(String(describing: error), privacy: .public)")
            fail(.audioEngineFailed)
            return
        }
        // Audio flows into the ring before the model has loaded; recognition catches
        // up from there, so nothing said during the load is lost.
        pipeline.load(streaming: streaming)
        phase = .listening
        log.notice("OBADH-VOICE dictation started as \(id, privacy: .public)")
        capture.isMetering = true
        lastVoiceAt = CACurrentMediaTime()
        recoveryAttempted = false
        startWatchdog()
        modelDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.generation == attempt,
                  !self.recognizerReady else { return }
            self.fail(.finishTimedOut)
        }
        publishNow()
    }

    /// Done: take the last moment of audio, recognize it, then release the mic.
    /// `postRoll` is off when the microphone is about to stop anyway (leaving the
    /// screen, a call): the dictation then ends at what was already heard.
    /// `reason` is what asked for it, for the log.
    func finishDictation(postRoll: Bool = true, because reason: String = "Done") {
        guard phase == .listening || phase == .finishing else { return }
        let wasFinishing = phase == .finishing
        if !wasFinishing { stopReason = reason }
        phase = .finishing
        capture.isMetering = false
        pipeline?.finish(postRoll: postRoll)
        if !postRoll {
            postRollTask?.cancel()
            capture.stop()
            isAudioFlowing = false
        }
        guard !wasFinishing else { return }
        let attempt = generation
        if postRoll {
            postRollTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self, self.generation == attempt else { return }
                self.capture.stop()
                self.isAudioFlowing = false
                self.pipeline?.finish(postRoll: false)
            }
        }
        finishDeadline = Task { [weak self] in
            guard let timeout = self?.finishTimeout else { return }
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.generation == attempt,
                  self.phase == .finishing else { return }
            self.fail(.finishTimedOut)
        }
    }

    /// Cancel: nothing is kept or inserted.
    func cancelDictation() {
        let cancelledID = dictationID
        if let cancelledID, phase != .idle {
            log.notice("OBADH-VOICE dictation cancelled, \(cancelledID, privacy: .public)")
        }
        release()
        dictationID = nil
        clearTranscript()
        failure = nil
        publishNow(dictationID: cancelledID)
    }

    // MARK: The mic tapped again while the last dictation is finishing

    /// The keyboard's mic was tapped again while it was still waiting for the
    /// dictation here: back before Done, or a recognizer still reading its last
    /// audio. Starting the new one used to end the old one on the spot, cancel
    /// its recognizer, and lose everything it had heard: nothing of a dictation
    /// reaches the field before it is final.
    ///
    /// Now the old dictation hands over. Its microphone closes here and its
    /// recognizer is told to end at the audio it has, which takes a few
    /// milliseconds, last words included. It stays alive as `closing` only to
    /// write them; the caller starts the new dictation at once, with its own
    /// pipeline. The two are told apart by the generation their callbacks were
    /// wired under. The old one's words come first in the text, and the text is
    /// not final (so nothing goes to the keyboard) until the old one has ended.
    /// The keyboard is waiting for the new id by now, and inserts both under it.
    ///
    /// Never more than two: a third ends the oldest with what it has shown. An
    /// old dictation still not done `handOverDeadline` later ends the same way.
    /// A final text the keyboard had not inserted yet is kept the same way,
    /// without a second recognizer.
    private func handOver(to newID: String) {
        // One at a time: the one before that has had its moment.
        settleClosing(because: "a third dictation started")
        guard let oldID = dictationID else { return release() }
        if let pipeline, phase == .listening || phase == .finishing {
            let old = ClosingDictation(id: oldID, attempt: generation, pipeline: pipeline,
                                       recognized: recognized, marks: marks)
            self.pipeline = nil
            capture.isMetering = false
            capture.stop()
            pipeline.finish(postRoll: false)
            closing = old
            log.notice("OBADH-VOICE dictation \(oldID, privacy: .public) hands over to \(newID, privacy: .public); it has the audio so far to write out")
            let deadline = handOverDeadline
            old.deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(deadline))
                guard !Task.isCancelled, let self, self.closing?.id == oldID else { return }
                self.settleClosing(because: "not done \(Int(deadline * 1000)) ms after handing over")
            }
        } else if phase == .idle, transcript.isFinal {
            earlierText = transcript.text
            log.notice("OBADH-VOICE dictation \(oldID, privacy: .public) was not inserted yet; its \(self.earlierText.count, privacy: .public) characters go before \(newID, privacy: .public)")
        }
        release(keepingClosing: true)
        recognized = .empty
        marks = []
        mergeMarks()
    }

    /// The closing dictation ends: its recognizer is freed and what it has shown
    /// is its text, for good.
    private func settleClosing(because reason: String) {
        guard let old = closing else { return }
        closing = nil
        old.deadline?.cancel()
        old.pipeline.cancel()
        old.pipeline.unload()
        let text = old.text
        earlierText = Self.joined(earlierText, text)
        log.notice("OBADH-VOICE dictation \(old.id, privacy: .public) ended (\(reason, privacy: .public)), \(text.count, privacy: .public) characters shown")
    }

    private static func joined(_ first: String, _ second: String) -> String {
        if first.isEmpty { return second }
        if second.isEmpty || VoicePunctuation.startsAttachedLeft(second) { return first + second }
        return first + " " + second
    }

    /// Microphone off, model unloaded, all audio forgotten. The final text (if any)
    /// stays until the keyboard has inserted it.
    private func release(keepingClosing: Bool = false) {
        if !keepingClosing { settleClosing(because: "the dictation after it ended") }
        generation &+= 1
        finishDeadline?.cancel()
        finishDeadline = nil
        postRollTask?.cancel()
        postRollTask = nil
        modelDeadline?.cancel()
        modelDeadline = nil
        pipeline?.cancel()
        pipeline?.unload()
        pipeline = nil
        recognizerReady = false
        capture.isMetering = false
        capture.stop()
        capture.onSamples = nil
        capture.onFailure = nil
        deactivateSession()
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        isAudioFlowing = false
        phase = .idle
        endFinishingTask()
    }

    // MARK: Pipeline

    private func wirePipeline(_ pipeline: any VoiceRecognizing, attempt: UInt64) {
        // A pipeline that has handed over (see `handOver`) still reports here:
        // `closing(attempt, id)` finds it.
        pipeline.onTranscript = { [weak self] id, transcript in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let closing = self.closing(attempt, id) {
                        closing.recognized = transcript
                        self.mergeMarks()
                        return
                    }
                    guard self.generation == attempt, self.dictationID == id else { return }
                    // Shown on the voice screen directly; nothing crosses to the
                    // keyboard until the text is final.
                    self.recognized = transcript
                    self.mergeMarks()
                }
            }
        }
        pipeline.onMarkAnchored = { [weak self] id, markID, afterWord in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let closing = self.closing(attempt, id) {
                        guard let index = closing.marks.firstIndex(where: { $0.id == markID }) else { return }
                        closing.marks[index].afterWord = afterWord
                        self.mergeMarks()
                        return
                    }
                    guard self.generation == attempt, self.dictationID == id,
                          let index = self.marks.firstIndex(where: { $0.id == markID }) else { return }
                    self.marks[index].afterWord = afterWord
                    self.mergeMarks()
                }
            }
        }
        pipeline.onVoiceActivity = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == attempt else { return }
                    self.lastVoiceAt = CACurrentMediaTime()
                }
            }
        }
        pipeline.onFinished = { [weak self] id in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.closing(attempt, id) != nil {
                        // Its final transcript came before this and is in.
                        self.settleClosing(because: "it wrote its last words")
                        self.mergeMarks()
                        return
                    }
                    guard self.generation == attempt, self.dictationID == id else { return }
                    self.release()
                    self.log.notice("OBADH-VOICE dictation ended (\(self.stopReason, privacy: .public)), \(self.transcript.text.count, privacy: .public) characters final, \(id, privacy: .public); microphone released")
                    self.publishNow()
                }
            }
        }
        pipeline.onStreamingReady = { [weak self] ready in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !ready, let closing = self.closing, closing.attempt == attempt {
                        self.settleClosing(because: "its model did not load")
                        self.mergeMarks()
                        return
                    }
                    guard self.generation == attempt, self.phase != .idle else { return }
                    self.recognizerReady = ready
                    self.lastVoiceAt = CACurrentMediaTime()
                    if ready { self.modelDeadline?.cancel() }
                    else { self.fail(.noStreamingModel) }
                }
            }
        }
        capture.onSamples = { [pipeline] samples in
            pipeline.append(samples)
        }
        capture.onFailure = { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == attempt else { return }
                    self.fail(.audioEngineFailed)
                }
            }
        }
        pipeline.onFailure = { [weak self] id, failure in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.closing(attempt, id) != nil {
                        // The screen is the next dictation's by now: the old one
                        // keeps what it has shown.
                        self.settleClosing(because: "recognition failed: \(failure.rawValue)")
                        self.mergeMarks()
                        return
                    }
                    guard self.generation == attempt, self.dictationID == id else { return }
                    self.fail(failure)
                }
            }
        }
    }

    private func closing(_ attempt: UInt64, _ id: String) -> ClosingDictation? {
        guard let closing, closing.attempt == attempt, closing.id == id else { return nil }
        return closing
    }

    // MARK: Punctuation

    /// Whether the punctuation row can add a mark now: while dictating, and after
    /// it, until the text goes to the keyboard.
    var acceptsPunctuation: Bool {
        switch phase {
        case .starting, .listening, .finishing: true
        default: hasFinalText && !transcript.text.isEmpty
        }
    }

    /// The mark `key` would type now, or nil when it would open a pair with nothing
    /// left to follow (the dictation is over).
    func nextMark(for key: VoicePunctuation.Key) -> String? {
        let mark = key.mark(after: marks.map(\.mark))
        if phase == .idle, VoicePunctuation.attachment(of: mark) != .left { return nil }
        return mark
    }

    func insertPunctuation(_ key: VoicePunctuation.Key) {
        guard acceptsPunctuation, let mark = nextMark(for: key) else { return }
        nextMarkID += 1
        if phase == .idle {
            // Finished: everything is committed, so it simply goes at the end.
            marks.append(VoicePunctuation.Placed(id: nextMarkID, mark: mark,
                                                 afterWord: VoiceTranscriptBuilder.words(recognized.text).count))
        } else if let pipeline {
            marks.append(VoicePunctuation.Placed(id: nextMarkID, mark: mark, afterWord: nil))
            pipeline.anchorMark(id: nextMarkID)
        } else {
            // Still asking for the microphone: nothing has been said yet.
            marks.append(VoicePunctuation.Placed(id: nextMarkID, mark: mark, afterWord: 0))
        }
        mergeMarks()
    }

    /// Takes back the most recently tapped mark.
    func removeLastPunctuation() {
        guard acceptsPunctuation, !marks.isEmpty else { return }
        marks.removeLast()
        mergeMarks()
    }

    private func mergeMarks() {
        var merged = VoicePunctuation.merge(recognized, marks: marks)
        // What the dictations before this one wrote comes first, settled.
        let earlier = Self.joined(earlierText, closing?.text ?? "")
        if !earlier.isEmpty {
            let text = Self.joined(earlier, merged.text)
            merged.stableLength += text.count - merged.text.count
            merged.text = text
        }
        transcript = merged
        // After the dictation the keyboard reads the snapshot: keep it current.
        if phase == .idle, transcript.isFinal { publishNow() }
    }

    private func clearTranscript() {
        recognized = .empty
        marks = []
        earlierText = ""
        transcript = .empty
    }

    // MARK: The keyboard's side

    private func observeCommands() {
        commandObserver = VoiceDarwinObserver(name: VoiceSessionChannel.commandDarwinName) { [weak self] in
            self?.readCommand()
        }
    }

    private func readCommand() {
        guard let directory,
              let command = VoiceMessageFile.read(VoiceCommand.self, from: VoiceSessionChannel.commandURL(in: directory)),
              command.seq > lastCommandSeq else { return }
        lastCommandSeq = command.seq
        log.notice("OBADH-VOICE command \(command.kind.rawValue, privacy: .public)")
        switch command.kind {
        case .acknowledge:
            // Inserted: the text is forgotten here.
            guard dictationID == command.dictationID, phase == .idle, transcript.isFinal else { return }
            dictationID = nil
            clearTranscript()
            publishNow()
        case .cancel:
            guard Date().timeIntervalSince(command.issuedAt) < 60 else { return }
            if dictationID == command.dictationID { cancelDictation() }
        case .start, .stop, .endSession:
            break
        }
    }

    /// Re-read on foreground entry, including notifications missed in suspension.
    func refreshAcknowledgement() { readCommand() }

    /// The snapshot is written only when something the keyboard needs changes: a
    /// dictation starts (so a returning keyboard knows to wait), or its final text is
    /// ready. Never per partial.
    @discardableResult
    private func publishNow(dictationID overrideID: String? = nil) -> Bool {
        guard let directory else { failure = .deliveryUnavailable; return false }
        snapshotSeq += 1
        let snapshot = VoiceSessionSnapshot(
            seq: snapshotSeq,
            phase: phase,
            heartbeat: Date(),
            dictationID: overrideID ?? dictationID,
            transcript: transcript.isFinal ? transcript : .empty,
            failure: failure,
            isAudioFlowing: isAudioFlowing,
            isRecognizerReady: nil
        )
        do {
            try VoiceMessageFile.write(snapshot, to: VoiceSessionChannel.snapshotURL(in: directory))
            VoiceDarwinNotifier.post(VoiceSessionChannel.snapshotDarwinName)
            return true
        } catch {
            log.error("OBADH-VOICE snapshot write failed: \(error.localizedDescription, privacy: .public)")
            failure = .deliveryUnavailable
            return false
        }
    }

    // MARK: Watchdog

    private func startWatchdog() {
        watchdogTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    private func tick() {
        guard phase == .listening else { return }
        let now = CACurrentMediaTime()
        if recognizerReady, now - lastVoiceAt > VoiceSessionTiming.silenceEndsDictation {
            finishDictation(because: "silence")
            return
        }
        let delivered = capture.hasDelivered
        let silentFor = now - capture.lastBufferAt
        if !delivered, silentFor < Self.audioStartThreshold { return }
        let flowing = delivered && silentFor < Self.audioStallThreshold
        if flowing != isAudioFlowing {
            isAudioFlowing = flowing
            log.notice("OBADH-VOICE audio \(flowing ? "flowing" : "stalled", privacy: .public)")
        }
        if flowing {
            recoveryAttempted = false
            return
        }
        guard !recoveryAttempted else {
            fail(.audioEngineFailed)
            return
        }
        recoveryAttempted = true
        do {
            try capture.restart()
            log.notice("OBADH-VOICE capture rebuilt after a stall")
        } catch {
            fail(.audioEngineFailed)
        }
    }

    // MARK: Audio session and app lifecycle

    private static func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Mix with others: dictating must not stop the user's music or podcast.
        var options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker]
        if #available(iOS 26.0, *) {
            options.insert(.allowBluetoothHFP)
        } else {
            options.insert(.allowBluetooth)
        }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
    }

    private func observeLifecycle() {
        let center = NotificationCenter.default
        // Leaving the voice screen mid-dictation (◀ Back before Done) finishes it:
        // the text is recognized in the moments iOS allows, then handed over.
        notificationTokens.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applicationWillResignActive()
            }
        })
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, typeValue == AVAudioSession.InterruptionType.began.rawValue,
                      self.phase == .listening || self.phase == .finishing else { return }
                // A call took the microphone: keep what was said.
                self.finishDictation(postRoll: false, because: "an interruption")
            }
        })
        notificationTokens.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // The permission alert itself only resigns active; it is not a
                // departure. A real departure must invalidate a suspended start.
                if self?.phase == .starting { self?.cancelDictation() }
            }
        })
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase != .idle else { return }
                self.fail(.audioEngineFailed)
            }
        })
    }

    private func beginFinishingTask() {
        guard finishingTask == .invalid else { return }
        finishingTask = UIApplication.shared.beginBackgroundTask(withName: "Finish dictation") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.phase == .finishing { self.fail(.finishTimedOut) }
                self.endFinishingTask()
            }
        }
    }

    private func endFinishingTask() {
        guard finishingTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(finishingTask)
        finishingTask = .invalid
    }

    private static func ensureMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    private func fail(_ failure: VoiceSessionFailure) {
        if let dictationID {
            log.notice("OBADH-VOICE dictation failed (\(failure.rawValue, privacy: .public)), \(self.transcript.text.count, privacy: .public) characters kept for Copy, \(dictationID, privacy: .public)")
        }
        release()
        // Keep the last recognized words for explicit copy/recovery. Never
        // silently auto-insert an incomplete result as if it were successful.
        transcript.stableLength = transcript.text.count
        transcript.isFinal = true
        self.failure = failure
        publishNow()
    }

    func applicationWillResignActive() {
        guard phase == .listening || phase == .finishing else { return }
        beginFinishingTask()
        finishDictation(postRoll: false, because: "leaving the screen")
    }
}
