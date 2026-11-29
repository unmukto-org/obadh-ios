import XCTest
import SwiftUI
@testable import Obadh

@MainActor
final class VoiceSessionReliabilityTests: XCTestCase {
    private func session(
        capture: FakeCapture = FakeCapture(), pipelines: PipelineFactory = PipelineFactory(),
        permission: @escaping () async -> Bool = { true }, timeout: TimeInterval = 4,
        handOverDeadline: TimeInterval = 5, directory: URL? = nil,
        makePipeline: (() -> any VoiceRecognizing)? = nil
    ) -> VoiceSessionController {
        let folder = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if directory == nil {
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        }
        return VoiceSessionController(
            directory: folder, capture: capture, makePipeline: makePipeline ?? { pipelines.make() },
            modelConfiguration: { fakeConfiguration }, permission: permission,
            configureSession: {}, deactivateSession: {}, finishTimeout: timeout,
            handOverDeadline: handOverDeadline, observeSystem: false)
    }

    private func drain() async {
        // Callbacks use the production main-queue hop.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testCancelWhilePermissionIsPendingCannotStartMicrophone() async {
        let gate = PermissionGate()
        let capture = FakeCapture()
        let controller = session(capture: capture, permission: { await gate.wait() })
        let start = Task { await controller.startDictation("cancelled") }
        while gate.continuation == nil { await Task.yield() }
        controller.cancelDictation()
        gate.resolve(true)
        await start.value
        XCTAssertEqual(capture.starts, 0)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.dictationID)
    }

    func testDuplicateURLDuringStartupCoalescesAndFinishedURLDoesNotEraseText() async {
        let gate = PermissionGate()
        let capture = FakeCapture()
        let pipes = PipelineFactory()
        let controller = session(capture: capture, pipelines: pipes, permission: { await gate.wait() })
        let start = Task { await controller.startDictation("same") }
        while gate.continuation == nil { await Task.yield() }
        await controller.startDictation("same")
        gate.resolve(true)
        await start.value
        XCTAssertEqual(capture.starts, 1)
        let pipe = pipes.items[0]
        pipe.emit("শেষ কথা", final: true)
        pipe.onFinished?("same")
        await drain()
        await controller.startDictation("same")
        XCTAssertEqual(capture.starts, 1)
        XCTAssertEqual(controller.transcript.text, "শেষ কথা")
        controller.cancelDictation()
    }

    func testPunctuationIsPinnedByThePipelineAndAppendedAfterTheDictation() async throws {
        let pipes = PipelineFactory()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let controller = session(pipelines: pipes, directory: directory)
        await controller.startDictation("marks")
        let pipe = pipes.items[0]
        pipe.emit("আমি ভাত খাই", final: false)
        await drain()

        controller.insertPunctuation(.daari)
        XCTAssertEqual(pipe.anchored.count, 1)
        // Pending: shown at the end until the pipeline pins it.
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই।")
        pipe.emit("আমি ভাত খাই তুমি", final: false)
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই তুমি।")
        pipe.onMarkAnchored?("marks", pipe.anchored[0], 3)
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই। তুমি")

        pipe.emit("আমি ভাত খাই তুমি কি খাবে", final: true)
        pipe.onFinished?("marks")
        await drain()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.nextMark(for: .quote), "Nothing can follow an opening quote now")
        controller.insertPunctuation(.question)
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই। তুমি কি খাবে?")
        XCTAssertEqual(pipe.anchored.count, 1, "Finished: appended directly, not through the pipeline")
        controller.removeLastPunctuation()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই। তুমি কি খাবে")
        controller.insertPunctuation(.question)

        // The keyboard reads the merged text from the snapshot.
        let snapshot = try XCTUnwrap(VoiceMessageFile.read(VoiceSessionSnapshot.self,
                                                           from: VoiceSessionChannel.snapshotURL(in: directory)))
        XCTAssertEqual(snapshot.transcript.text, "আমি ভাত খাই। তুমি কি খাবে?")
    }

    func testSupersededPermissionRequestCannotReplaceNewTrip() async {
        let gate = PermissionGate()
        var requests = 0
        let capture = FakeCapture()
        let controller = session(capture: capture, permission: {
            requests += 1
            return requests == 1 ? await gate.wait() : true
        })
        let old = Task { await controller.startDictation("old") }
        while gate.continuation == nil { await Task.yield() }
        await controller.startDictation("new")
        gate.resolve(true)
        await old.value
        XCTAssertEqual(controller.dictationID, "new")
        XCTAssertEqual(controller.phase, .listening)
        XCTAssertEqual(capture.starts, 1)
        controller.cancelDictation()
    }

    func testLateCallbacksFromCancelledPipelineCannotAffectNewAttempt() async {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        let old = pipes.items[0]
        await controller.startDictation("new")
        old.emit("পুরোনো লেখা", final: true)
        old.onFinished?("old")
        old.onStreamingReady?(false)
        old.onFailure?("old", .audioOverflow)
        await drain()
        XCTAssertEqual(controller.dictationID, "new")
        XCTAssertEqual(controller.phase, .listening)
        XCTAssertNil(controller.failure)
        XCTAssertEqual(controller.transcript, .empty)
        controller.cancelDictation()
    }

    func testFinishDeadlineStopsMicAndPreservesPartialTextForRecovery() async throws {
        let capture = FakeCapture()
        let pipes = PipelineFactory()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = session(capture: capture, pipelines: pipes, timeout: 0.02, directory: folder)
        await controller.startDictation("slow")
        pipes.items[0].emit("আমার দীর্ঘ কথা", final: false)
        await drain()
        controller.finishDictation()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(capture.running)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.failure, .finishTimedOut)
        XCTAssertEqual(controller.transcript.text, "আমার দীর্ঘ কথা")
        XCTAssertFalse(controller.hasFinalText, "Incomplete words must not be advertised as ready to insert")
        // A process restart can still recover the words from the persisted result.
        let restored = session(directory: folder)
        XCTAssertEqual(restored.transcript.text, controller.transcript.text)
        XCTAssertEqual(restored.failure, .finishTimedOut)
        controller.cancelDictation()
    }

    func testLeavingDuringPostRollClampsFinishAndStopsMicrophoneImmediately() async {
        let capture = FakeCapture()
        let pipes = PipelineFactory()
        let controller = session(capture: capture, pipelines: pipes)
        await controller.startDictation("back")
        controller.finishDictation()
        controller.applicationWillResignActive()
        XCTAssertEqual(pipes.items[0].finishes, [true, false])
        XCTAssertFalse(capture.running)
        controller.cancelDictation()
    }

    func testOverflowStopsAndPreservesWordsButDoesNotPublishSuccess() async {
        let pipes = PipelineFactory()
        let capture = FakeCapture()
        let controller = session(capture: capture, pipelines: pipes)
        await controller.startDictation("overflow")
        pipes.items[0].emit("রাখার কথা", final: false)
        pipes.items[0].onFailure?("overflow", .audioOverflow)
        await drain()
        XCTAssertEqual(controller.failure, .audioOverflow)
        XCTAssertEqual(controller.transcript.text, "রাখার কথা")
        XCTAssertFalse(capture.running)
        XCTAssertFalse(controller.hasFinalText)
        controller.cancelDictation()
    }

    func testPermissionDeniedNeverStartsCaptureAndPublishesMatchingID() async {
        let capture = FakeCapture()
        let controller = session(capture: capture, permission: { false })
        await controller.startDictation("denied")
        XCTAssertEqual(capture.starts, 0)
        XCTAssertEqual(controller.dictationID, "denied")
        XCTAssertEqual(controller.failure, .microphonePermissionDenied)
        controller.cancelDictation()
    }

    func testCancelWritesMatchingTombstoneAndForegroundReadsMissedAcknowledgement() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes, directory: folder)
        await controller.startDictation("cancel")
        controller.cancelDictation()
        let tombstone = try XCTUnwrap(VoiceMessageFile.read(VoiceSessionSnapshot.self,
            from: VoiceSessionChannel.snapshotURL(in: folder)))
        XCTAssertEqual(tombstone.dictationID, "cancel")
        XCTAssertEqual(tombstone.phase, .idle)
        XCTAssertFalse(tombstone.transcript.isFinal)

        await controller.startDictation("deliver")
        pipes.items.last!.emit("লেখা", final: true)
        pipes.items.last!.onFinished?("deliver")
        await drain()
        try VoiceMessageFile.write(VoiceCommand(seq: 1, kind: .acknowledge,
            dictationID: "deliver", issuedAt: Date().addingTimeInterval(-3_600)),
            to: VoiceSessionChannel.commandURL(in: folder))
        controller.refreshAcknowledgement()
        XCTAssertNil(controller.dictationID)
        XCTAssertEqual(controller.transcript.text, "")
    }

    func testVoiceScreenRendersLongRecoveryAtAccessibilitySize() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("render")
        pipes.items[0].emit(Array(repeating: "আমি বাংলায় কথা বলি", count: 250).joined(separator: " "), final: false)
        pipes.items[0].onFailure?("render", .audioOverflow)
        await drain()
        let screen = UIHostingController(rootView: VoiceSessionScreen(session: controller, models: .shared, onClose: {})
            .environment(\.dynamicTypeSize, .accessibility1))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        screen.view.frame = window.bounds
        screen.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        screen.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "voice-long-recovery-accessibility"
        attachment.lifetime = .keepAlways
        add(attachment)
        window.isHidden = true
        previousKey?.makeKey()
        controller.cancelDictation()
    }

    // MARK: The mic tapped again while the last dictation is still finishing

    /// The keyboard's URL for a mic tapped while it was still waiting for `old`.
    private func url(_ id: String, after old: String) -> URL {
        URL(string: "obadh://voice?d=\(id)&after=\(old)")!
    }

    private func wait(for condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "Timed out", file: file, line: line)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testMicTappedAgainWhileFinishingKeepsTheEarlierDictationsLastWords() async throws {
        let capture = FakeCapture()
        let pipes = PipelineFactory()
        let directory = try folder()
        let controller = session(capture: capture, pipelines: pipes, directory: directory)
        await controller.startDictation("old")
        let old = pipes.items[0]
        old.emit("আমি ভাত", final: false)
        await drain()
        // Back before Done: the dictation is finishing when the mic is tapped again.
        controller.applicationWillResignActive()
        XCTAssertEqual(controller.phase, .finishing)
        controller.handleVoiceURL(url("new", after: "old"))
        await wait { controller.dictationID == "new" && controller.phase == .listening }
        XCTAssertTrue(capture.running, "The new dictation has the microphone at once")
        XCTAssertEqual(old.cancels, 0, "The old recognizer still has words to write")
        XCTAssertEqual(old.finishes.last, false, "It ends at the audio it has")

        // The old recognizer reads its last audio: the words it had not shown yet.
        old.emit("আমি ভাত খাই", final: true)
        old.onFinished?("old")
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই")
        XCTAssertFalse(controller.transcript.isFinal, "The new dictation is still listening")
        XCTAssertEqual(old.unloads, 1, "Its recognizer is freed as soon as it is done")

        let new = pipes.items[1]
        new.emit("তুমি কি খাবে", final: true)
        new.onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই তুমি কি খাবে")
        XCTAssertTrue(controller.hasFinalText)
        // The keyboard is waiting for the new id and inserts both, in order.
        let snapshot = try XCTUnwrap(VoiceMessageFile.read(VoiceSessionSnapshot.self,
                                                           from: VoiceSessionChannel.snapshotURL(in: directory)))
        XCTAssertEqual(snapshot.dictationID, "new")
        XCTAssertEqual(snapshot.transcript.text, "আমি ভাত খাই তুমি কি খাবে")
        XCTAssertTrue(snapshot.transcript.isFinal)
    }

    /// The same with the real pipeline: audio the old recognizer had not read
    /// when the mic was tapped again (its model was still loading) is recognized
    /// by that recognizer, and written before the new dictation's words.
    func testWordsStillInTheOldDictationsAudioAreRecognizedAfterHandOver() async throws {
        let capture = FakeCapture()
        let gate = DispatchSemaphore(value: 0)
        let made = MadeRecognizers()
        let controller = session(capture: capture, makePipeline: {
            VoiceRecognitionPipeline { _ in
                // The first model is slow to load; its audio waits in the ring.
                let earlier = made.next()
                if earlier == 0 { _ = gate.wait(timeout: .now() + 5) }
                return HeardWordsRecognizer(earlier == 0 ? ["আমি", "ভাত", "খাই"] : ["তুমি"])
            }
        })
        let second = [Float](repeating: 0.1, count: 16_000)
        await controller.startDictation("old")
        // Three words' worth of speech, none of it recognized yet.
        for _ in 0..<3 { second.withUnsafeBufferPointer { capture.onSamples?($0) } }
        controller.applicationWillResignActive()
        XCTAssertEqual(controller.phase, .finishing)
        XCTAssertEqual(controller.transcript.text, "")

        await controller.startDictation("new", after: "old")
        XCTAssertEqual(controller.phase, .listening)
        gate.signal()
        await wait { controller.transcript.text == "আমি ভাত খাই" }

        second.withUnsafeBufferPointer { capture.onSamples?($0) }
        controller.finishDictation(postRoll: false)
        await wait { controller.hasFinalText }
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই তুমি")
        XCTAssertLessThanOrEqual(VoiceRecognitionPipeline.loadedRecognizers.peak, 2)
        controller.cancelDictation()
    }

    func testAnEarlierDictationNotDoneBySoonAfterHandOverEndsWithWhatItHasShown() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes, handOverDeadline: 0.05)
        await controller.startDictation("old")
        let old = pipes.items[0]
        old.emit("আমি ভাত", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("new", after: "old")
        XCTAssertEqual(old.cancels, 0)
        await wait { old.cancels == 1 }
        XCTAssertEqual(old.unloads, 1)
        // Too late: its time is over, and what it showed is what it wrote.
        old.emit("আমি ভাত খাই", final: true)
        old.onFinished?("old")
        let new = pipes.items[1]
        new.emit("তুমি", final: true)
        new.onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত তুমি")
        controller.cancelDictation()
    }

    func testTheNewDictationFinishingFirstStillWritesAfterTheEarlierOne() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        let old = pipes.items[0]
        old.emit("প্রথম কথা", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("new", after: "old")
        let new = pipes.items[1]
        new.emit("পরের কথা", final: true)
        new.onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "প্রথম কথা পরের কথা")
        XCTAssertTrue(controller.hasFinalText)
        XCTAssertEqual(old.cancels, 1, "The earlier dictation ended as it stood")
        // Nothing of it can arrive after the text went to the keyboard.
        old.emit("প্রথম কথা বদল", final: true)
        old.onFinished?("old")
        await drain()
        XCTAssertEqual(controller.transcript.text, "প্রথম কথা পরের কথা")
        controller.cancelDictation()
    }

    func testNeverMoreThanTwoDictationsAndEveryOnesWordsStayInOrder() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("a")
        pipes.items[0].emit("এক", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("b", after: "a")
        pipes.items[1].emit("দুই", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("c", after: "b")
        XCTAssertEqual(pipes.items[0].cancels, 1, "The oldest ended before a third began")
        XCTAssertEqual(pipes.items[1].cancels, 0)
        pipes.items[1].emit("দুই তিন", final: true)
        pipes.items[1].onFinished?("b")
        pipes.items[2].emit("চার", final: true)
        pipes.items[2].onFinished?("c")
        await drain()
        XCTAssertEqual(controller.transcript.text, "এক দুই তিন চার")
        XCTAssertEqual(pipes.items.map(\.unloads), [1, 1, 1])
        controller.cancelDictation()
    }

    func testAFinalTextTheKeyboardWasStillWaitingForGoesBeforeTheNewDictation() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        pipes.items[0].emit("আগের লেখা", final: true)
        pipes.items[0].onFinished?("old")
        await drain()
        XCTAssertTrue(controller.hasFinalText)
        // The final text became ready as the mic was tapped; the keyboard had not
        // inserted it and says so.
        await controller.startDictation("new", after: "old")
        XCTAssertEqual(controller.transcript.text, "আগের লেখা")
        XCTAssertFalse(controller.hasFinalText)
        pipes.items[1].emit("নতুন লেখা", final: true)
        pipes.items[1].onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "আগের লেখা নতুন লেখা")
        controller.cancelDictation()
    }

    func testAMarkTappedFirstInTheNewDictationAttachesToTheEarlierWords() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        pipes.items[0].emit("আমি ভাত খাই", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("new", after: "old")
        controller.insertPunctuation(.daari)
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই।")
        pipes.items[1].onMarkAnchored?("new", pipes.items[1].anchored[0], 0)
        pipes.items[1].emit("তুমি", final: true)
        pipes.items[1].onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "আমি ভাত খাই। তুমি")
        controller.cancelDictation()
    }

    func testCancelAfterHandOverDiscardsBothAndFreesBothRecognizers() async throws {
        let pipes = PipelineFactory()
        let directory = try folder()
        let controller = session(pipelines: pipes, directory: directory)
        await controller.startDictation("old")
        pipes.items[0].emit("বাদ", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("new", after: "old")
        controller.cancelDictation()
        XCTAssertEqual(pipes.items.map(\.cancels), [1, 1])
        XCTAssertEqual(pipes.items.map(\.unloads), [1, 1])
        pipes.items[0].emit("বাদ দেওয়া", final: true)
        pipes.items[0].onFinished?("old")
        await drain()
        XCTAssertEqual(controller.transcript, .empty)
        let tombstone = try XCTUnwrap(VoiceMessageFile.read(VoiceSessionSnapshot.self,
                                                            from: VoiceSessionChannel.snapshotURL(in: directory)))
        XCTAssertEqual(tombstone.dictationID, "new")
        XCTAssertFalse(tombstone.transcript.isFinal)
    }

    func testAFailureAfterHandOverKeepsEveryWordForCopyAndInsertsNothing() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        pipes.items[0].emit("আগের কথা", final: false)
        await drain()
        controller.finishDictation()
        await controller.startDictation("new", after: "old")
        pipes.items[1].emit("পরের", final: false)
        pipes.items[1].onFailure?("new", .audioOverflow)
        await drain()
        XCTAssertEqual(controller.transcript.text, "আগের কথা পরের")
        XCTAssertEqual(controller.failure, .audioOverflow)
        XCTAssertFalse(controller.hasFinalText)
        XCTAssertEqual(pipes.items.map(\.unloads), [1, 1])
        controller.cancelDictation()
    }

    func testAnotherDictationWithoutTheKeyboardsWordStillReplacesTheLast() async throws {
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes)
        await controller.startDictation("old")
        pipes.items[0].emit("অন্য জায়গার লেখা", final: false)
        await drain()
        controller.finishDictation()
        // The keyboard was not waiting for "old" in this field: nothing is carried.
        await controller.startDictation("new", after: "something-else")
        XCTAssertEqual(pipes.items[0].cancels, 1)
        pipes.items[1].emit("নতুন", final: true)
        pipes.items[1].onFinished?("new")
        await drain()
        XCTAssertEqual(controller.transcript.text, "নতুন")
        controller.cancelDictation()
    }

    func testUnavailableSharedDirectoryFailsBeforeStartingMicrophone() async {
        let capture = FakeCapture()
        let controller = VoiceSessionController(directory: nil, capture: capture,
            permission: { true }, configureSession: {}, deactivateSession: {}, observeSystem: false)
        await controller.startDictation("unavailable")
        XCTAssertEqual(capture.starts, 0)
        XCTAssertEqual(controller.failure, .deliveryUnavailable)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testFinalWriteFailureKeepsTextVisibleForCopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pipes = PipelineFactory()
        let controller = session(pipelines: pipes, directory: folder)
        await controller.startDictation("write-failure")
        try FileManager.default.removeItem(at: folder)
        pipes.items[0].emit("কপি করার কথা", final: true)
        pipes.items[0].onFinished?("write-failure")
        await drain()
        XCTAssertEqual(controller.transcript.text, "কপি করার কথা")
        XCTAssertEqual(controller.failure, .deliveryUnavailable)
        XCTAssertFalse(controller.hasFinalText)
        XCTAssertEqual(controller.phase, .idle)
    }
}

private let fakeConfiguration = VoiceRecognitionPipeline.StreamingConfiguration(paths: .init(
    encoder: URL(fileURLWithPath: "/unused"), decoder: URL(fileURLWithPath: "/unused"),
    joiner: URL(fileURLWithPath: "/unused"), tokens: URL(fileURLWithPath: "/unused"), modelType: "fake"))

@MainActor
private final class PermissionGate {
    var continuation: CheckedContinuation<Bool, Never>?
    func wait() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func resolve(_ allowed: Bool) { continuation?.resume(returning: allowed); continuation = nil }
}

@MainActor
private final class PipelineFactory {
    var items: [FakePipeline] = []
    func make() -> FakePipeline { let pipe = FakePipeline(); items.append(pipe); return pipe }
}

private final class FakeCapture: VoiceAudioCapturing {
    var isMetering = false
    var hasDelivered = true
    var lastBufferAt: CFTimeInterval { CACurrentMediaTime() }
    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    var onFailure: (@Sendable (Error) -> Void)?
    var starts = 0
    var running = false
    func start() throws { starts += 1; running = true }
    func restart() throws { running = true }
    func stop() { running = false }
}

private final class FakePipeline: VoiceRecognizing, @unchecked Sendable {
    // Driven only by the main actor in these controller tests.
    var onTranscript: (@Sendable (String, VoiceTranscript) -> Void)?
    var onStreamingReady: (@Sendable (Bool) -> Void)?
    var onFinished: (@Sendable (String) -> Void)?
    var onVoiceActivity: (@Sendable () -> Void)?
    var onFailure: (@Sendable (String, VoiceSessionFailure) -> Void)?
    var onMarkAnchored: (@Sendable (String, Int, Int) -> Void)?
    var id = ""
    var finishes: [Bool] = []
    var anchored: [Int] = []
    func anchorMark(id: Int) { anchored.append(id) }
    func load(streaming: VoiceRecognitionPipeline.StreamingConfiguration) { onStreamingReady?(true) }
    func begin(dictationID: String) { id = dictationID }
    func append(_ samples: UnsafeBufferPointer<Float>) {}
    func finish(postRoll: Bool) { finishes.append(postRoll) }
    var cancels = 0
    var unloads = 0
    func cancel() { cancels += 1 }
    func unload() { unloads += 1 }
    func emit(_ text: String, final: Bool) {
        onTranscript?(id, VoiceTranscript(text: text, stableLength: text.count, isFinal: final))
    }
}

private final class MadeRecognizers: @unchecked Sendable {
    private let lock = NSLock()
    private var made = 0
    /// How many were made before this one.
    func next() -> Int { lock.withLock { made += 1; return made - 1 } }
}

/// Recognizes one of `words` for each second of audio it has been given.
private final class HeardWordsRecognizer: VoiceStreamingRecognizing, @unchecked Sendable {
    private let words: [String]
    private var samples = 0
    init(_ words: [String]) { self.words = words }
    var text: String { words.prefix(samples / 16_000).joined(separator: " ") }
    var isEndpoint: Bool { false }
    func accept(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples.count }
    func reset() {}
    func finishPhrase() -> String {
        samples += 8_000
        return text
    }
}
