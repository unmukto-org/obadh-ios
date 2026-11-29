import XCTest
@testable import Obadh

final class VoicePipelineReliabilityTests: XCTestCase {
    private var configuration: VoiceRecognitionPipeline.StreamingConfiguration {
        .init(paths: .init(encoder: URL(fileURLWithPath: "/unused"), decoder: URL(fileURLWithPath: "/unused"),
                          joiner: URL(fileURLWithPath: "/unused"), tokens: URL(fileURLWithPath: "/unused"), modelType: "fake"))
    }

    func testOverwrittenUnconsumedAudioReportsFailureInsteadOfSkipping() async {
        let loading = expectation(description: "Model loading")
        let overflow = expectation(description: "Overflow is explicit")
        let unblock = DispatchSemaphore(value: 0)
        let pipeline = VoiceRecognitionPipeline(ring: VoiceAudioRing(seconds: 1, sampleRate: 10)) { _ in
            loading.fulfill()
            _ = unblock.wait(timeout: .now() + 5)
            return StubRecognizer()
        }
        pipeline.onFailure = { id, failure in
            XCTAssertEqual(id, "overflow")
            XCTAssertEqual(failure, .audioOverflow)
            overflow.fulfill()
        }
        pipeline.onFinished = { _ in XCTFail("Missing audio must not look successful") }
        pipeline.begin(dictationID: "overflow")
        pipeline.load(streaming: configuration)
        await fulfillment(of: [loading], timeout: 2)
        pipeline.append([Float](repeating: 0, count: 20))
        unblock.signal()
        await fulfillment(of: [overflow], timeout: 2)
        pipeline.cancel()
        pipeline.unload()
    }

    func testInterruptionShortensPendingPostRollEvenWithNoMoreBuffers() async {
        let finished = expectation(description: "Finish without future audio")
        let pipeline = VoiceRecognitionPipeline { _ in StubRecognizer() }
        pipeline.onFinished = { id in XCTAssertEqual(id, "stop"); finished.fulfill() }
        pipeline.begin(dictationID: "stop")
        pipeline.load(streaming: configuration)
        pipeline.finish(postRoll: true)
        pipeline.finish(postRoll: false)
        await fulfillment(of: [finished], timeout: 2)
        pipeline.cancel()
        pipeline.unload()
    }

    func testCancellationDuringModelLoadSuppressesReadyAndTranscriptCallbacks() async {
        let loading = expectation(description: "Loading")
        let returned = expectation(description: "Factory returned")
        let unblock = DispatchSemaphore(value: 0)
        let pipeline = VoiceRecognitionPipeline { _ in
            loading.fulfill()
            _ = unblock.wait(timeout: .now() + 5)
            returned.fulfill()
            return StubRecognizer()
        }
        pipeline.onStreamingReady = { _ in XCTFail("Cancelled load must not announce ready") }
        pipeline.onFinished = { _ in XCTFail("Cancelled load must not finish a dictation") }
        pipeline.begin(dictationID: "cancel")
        pipeline.load(streaming: configuration)
        await fulfillment(of: [loading], timeout: 2)
        pipeline.cancel()
        unblock.signal()
        await fulfillment(of: [returned], timeout: 2)
        pipeline.unload()
    }

    // MARK: At most two recognizers

    func testAThirdRecognizerWaitsUntilOneOfTwoIsFreed() async {
        let made = Counter()
        func pipeline(_ ready: XCTestExpectation) -> VoiceRecognitionPipeline {
            let pipeline = VoiceRecognitionPipeline { _ in made.increment(); return StubRecognizer() }
            pipeline.onStreamingReady = { loaded in if loaded { ready.fulfill() } }
            return pipeline
        }
        let firstReady = expectation(description: "First loaded")
        let secondReady = expectation(description: "Second loaded")
        let thirdReady = expectation(description: "Third loaded")
        let first = pipeline(firstReady), second = pipeline(secondReady), third = pipeline(thirdReady)
        first.load(streaming: configuration)
        second.load(streaming: configuration)
        await fulfillment(of: [firstReady, secondReady], timeout: 2)
        XCTAssertEqual(VoiceRecognitionPipeline.loadedRecognizers.loaded, 2)

        third.load(streaming: configuration)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(made.value, 2, "A third recognizer is not made while two are loaded")
        XCTAssertEqual(VoiceRecognitionPipeline.loadedRecognizers.loaded, 2)

        first.unload()
        await fulfillment(of: [thirdReady], timeout: 2)
        XCTAssertEqual(made.value, 3)
        XCTAssertLessThanOrEqual(VoiceRecognitionPipeline.loadedRecognizers.peak,
                                 VoiceRecognitionPipeline.maximumLoadedRecognizers)
        second.unload()
        third.unload()
        await settled { VoiceRecognitionPipeline.loadedRecognizers.loaded == 0 }
    }

    func testARecognizerThatCannotGetASlotReportsNotReady() async {
        let ready = expectation(description: "Two loaded")
        ready.expectedFulfillmentCount = 2
        let refused = expectation(description: "The third is refused")
        let holders = (0..<2).map { _ in VoiceRecognitionPipeline { _ in StubRecognizer() } }
        for holder in holders {
            holder.onStreamingReady = { _ in ready.fulfill() }
            holder.load(streaming: configuration)
        }
        await fulfillment(of: [ready], timeout: 2)
        let third = VoiceRecognitionPipeline { _ in XCTFail("No third recognizer"); return StubRecognizer() }
        third.onStreamingReady = { loaded in XCTAssertFalse(loaded); refused.fulfill() }
        third.load(streaming: configuration)
        await fulfillment(of: [refused], timeout: 4)
        XCTAssertEqual(VoiceRecognitionPipeline.loadedRecognizers.loaded, 2)
        holders.forEach { $0.unload() }
        third.unload()
        await settled { VoiceRecognitionPipeline.loadedRecognizers.loaded == 0 }
    }

    private func settled(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "Recognizers were not freed", file: file, line: line)
    }

    // MARK: Speech the recognizer writes nothing for

    /// One dictation of `seconds` of a 200 Hz tone at `amplitude`, which the voice
    /// detector takes for voice when it is loud, through a pipeline whose
    /// recognizer follows `script`.
    private func unrecognized(seconds: Double, amplitude: Float,
                              script: @escaping @Sendable (Double) -> String) async -> [VoiceRecognitionPipeline.UnrecognizedSpeech] {
        let pipeline = VoiceRecognitionPipeline(makeRecognizer: { _ in ScriptedRecognizer(script) })
        let reports = Reports()
        pipeline.onUnrecognizedSpeech = { _, report in reports.add(report) }
        let tone = (0..<Int(seconds * 16_000)).map { amplitude * sin(2 * Float.pi * 200 * Float($0) / 16_000) }
        let finished = expectation(description: "Finished")
        pipeline.onFinished = { _ in finished.fulfill() }
        pipeline.begin(dictationID: "test")
        pipeline.load(streaming: configuration)
        pipeline.append(tone)
        pipeline.finish(postRoll: false)
        await fulfillment(of: [finished], timeout: 10)
        pipeline.cancel()
        pipeline.unload()
        return reports.all
    }

    /// Speech-level audio for seconds and not a character: the pipeline says so,
    /// once, with numbers that describe the audio and none of the audio.
    func testSpeechThatProducesNoTextIsReportedOnce() async throws {
        let reports = await unrecognized(seconds: 10, amplitude: 0.15) { _ in "" }
        XCTAssertEqual(reports.count, 1)
        let report = try XCTUnwrap(reports.first)
        XCTAssertEqual(report.speechSeconds, 4, accuracy: 0.2)
        XCTAssertEqual(report.characters, 0)
        XCTAssertEqual(report.peak, 0.15, accuracy: 0.01)
        XCTAssertEqual(report.rms, 0.106, accuracy: 0.01)
        // And what reached the recognizer, to tell deaf from unfed.
        XCTAssertGreaterThanOrEqual(report.samplesFed, 64_000)
        XCTAssertEqual(report.fedRMS, 0.106, accuracy: 0.01)
        XCTAssertFalse(report.isStopping)
        XCTAssertFalse(report.stream.isFinished)
        // 200 Hz crosses zero 400 times a second.
        XCTAssertEqual(report.zeroCrossingRate, 0.025, accuracy: 0.005)
    }

    func testQuietAndRecognizedSpeechAreNotReported() async {
        // A quiet room for ten seconds.
        let quiet = await unrecognized(seconds: 10, amplitude: 0.001) { _ in "" }
        XCTAssertTrue(quiet.isEmpty)
        // Speech the recognizer keeps up with: a new word every second.
        let words = await unrecognized(seconds: 10, amplitude: 0.15) { seconds in
            Array(repeating: "কথা", count: Int(seconds)).joined(separator: " ")
        }
        XCTAssertTrue(words.isEmpty)
    }

    /// The same when the text stops partway: one word, then speech and nothing.
    func testARecognizerThatStopsWritingMidDictationIsReported() async throws {
        let reports = await unrecognized(seconds: 8, amplitude: 0.15) { seconds in seconds >= 1 ? "আমি" : "" }
        XCTAssertEqual(reports.count, 1)
        let report = try XCTUnwrap(reports.first)
        XCTAssertEqual(report.characters, "আমি".count)
        XCTAssertGreaterThanOrEqual(report.sinceTextSeconds, 4)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [VoiceRecognitionPipeline.UnrecognizedSpeech] = []
    var all: [VoiceRecognitionPipeline.UnrecognizedSpeech] { lock.withLock { stored } }
    func add(_ report: VoiceRecognitionPipeline.UnrecognizedSpeech) { lock.withLock { stored.append(report) } }
}

/// A recognizer that says what the test scripts for the audio it has had.
private final class ScriptedRecognizer: VoiceStreamingRecognizing, @unchecked Sendable {
    private var samples = 0
    private let script: @Sendable (_ seconds: Double) -> String
    init(_ script: @escaping @Sendable (Double) -> String) { self.script = script }
    var text: String { script(Double(samples) / 16_000) }
    var isEndpoint: Bool { false }
    func accept(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples.count }
    func reset() {}
    func finishPhrase() -> String { text }
}

private final class StubRecognizer: VoiceStreamingRecognizing, @unchecked Sendable {
    var text: String { "পরীক্ষা" }
    var isEndpoint: Bool { false }
    func accept(_ samples: UnsafeBufferPointer<Float>) {}
    func reset() {}
    func finishPhrase() -> String { text }
}
