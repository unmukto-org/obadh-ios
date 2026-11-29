import Foundation

/// Hardware/recognition boundaries, injectable in lifecycle tests without a mic
/// or model download. Production uses the same controller and callback paths.
protocol VoiceAudioCapturing: AnyObject {
    var isMetering: Bool { get set }
    var hasDelivered: Bool { get }
    var lastBufferAt: CFTimeInterval { get }
    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? { get set }
    var onFailure: (@Sendable (Error) -> Void)? { get set }
    func start() throws
    func restart() throws
    func stop()
}

protocol VoiceRecognizing: AnyObject, Sendable {
    var onTranscript: (@Sendable (String, VoiceTranscript) -> Void)? { get set }
    var onStreamingReady: (@Sendable (Bool) -> Void)? { get set }
    var onFinished: (@Sendable (String) -> Void)? { get set }
    var onVoiceActivity: (@Sendable () -> Void)? { get set }
    var onFailure: (@Sendable (String, VoiceSessionFailure) -> Void)? { get set }
    var onMarkAnchored: (@Sendable (String, Int, Int) -> Void)? { get set }
    func anchorMark(id: Int)
    func load(streaming: VoiceRecognitionPipeline.StreamingConfiguration)
    func begin(dictationID: String)
    func append(_ samples: UnsafeBufferPointer<Float>)
    func finish(postRoll: Bool)
    func cancel()
    func unload()
}

extension VoiceAudioCapture: VoiceAudioCapturing {}
extension VoiceRecognitionPipeline: VoiceRecognizing {}

protocol VoiceStreamingRecognizing: AnyObject, Sendable {
    var text: String { get }
    var isEndpoint: Bool { get }
    func accept(_ samples: UnsafeBufferPointer<Float>)
    func reset()
    func finishPhrase() -> String
    /// What has been done to the stream since it was made, for diagnosis.
    var activity: VoiceStreamActivity { get }
}

/// Counts of the calls made on a recognizer's stream. Numbers only.
struct VoiceStreamActivity: Equatable, Sendable {
    /// Samples handed to the stream.
    var samples = 0
    /// Decode steps the recognizer ran on it.
    var decodes = 0
    /// Times the stream was reset.
    var resets = 0
    /// Whether the stream has been flushed as finished (`finishPhrase`) since its
    /// last reset. A stream in that state is not meant to be fed again.
    var isFinished = false
}

extension VoiceStreamingRecognizing {
    var activity: VoiceStreamActivity { .init() }
}

extension SherpaStreamingRecognizer: VoiceStreamingRecognizing {}
