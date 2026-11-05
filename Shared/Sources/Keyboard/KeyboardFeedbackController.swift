import AudioToolbox
import CoreHaptics
import UIKit

/// Key-press haptics with Apple's own keyboard patterns. The values come from the
/// system haptic library the native keyboard plays (iOS 27,
/// /Library/Audio/Tunings/Generic/Haptics/Patterns/Keyboard*.ahap, read on device):
/// each is one transient at time 0, with a different intensity and sharpness per
/// key class. Core Haptics is the public way to play the same transient; without
/// it we fall back to a `.rigid` impact. The emoji key stays silent (checked by
/// the owner against native). Accepting a suggestion plays the letter pattern
/// (iOS 26 overrides the candidate type to KeyboardInputText), and in a secure
/// field every key does, as native does. Haptics require Full
/// Access and the user's system haptic setting; the controller degrades to
/// silence when either is missing.
@MainActor
final class KeyboardFeedbackController {
    /// Fallback impact generator (used when Core Haptics is unavailable).
    private let rigidFeedback: UIImpactFeedbackGenerator

    private let supportsHaptics: Bool
    private let makeHapticEngine: () throws -> CHHapticEngine
    private var engine: CHHapticEngine?
    private var engineGeneration = 0

    private let preferences: KeyboardPreferences
    private let requestSystemClick: (KeyboardClickSound) -> Void
    private var typingSoundsEnabled = true

    /// Shared by the input view's audio opt-in and every feedback entry point.
    /// The UIKit input click retains its visibility/system-preference gate.
    /// Modifier/delete IDs and muting were checked by the owner in Sound Probe 151.
    var inputClicksEnabled: Bool { fullAccessGranted && typingSoundsEnabled }

    init(
        preferences: KeyboardPreferences = KeyboardPreferences(),
        fallbackFeedback: UIImpactFeedbackGenerator = UIImpactFeedbackGenerator(style: .rigid),
        supportsHaptics: Bool = CHHapticEngine.capabilitiesForHardware().supportsHaptics,
        makeHapticEngine: @escaping () throws -> CHHapticEngine = { try CHHapticEngine() },
        requestSystemClick: @escaping (KeyboardClickSound) -> Void = { sound in
            switch sound {
            case .input: UIDevice.current.playInputClick()
            // Undocumented IDs, matched by the owner in Sound Probe 151.
            // Retest their mapping and sound-settings behavior with iOS updates.
            case .delete: AudioServicesPlaySystemSound(1155)
            case .modifier: AudioServicesPlaySystemSound(1156)
            }
        }
    ) {
        self.rigidFeedback = fallbackFeedback
        self.supportsHaptics = supportsHaptics
        self.makeHapticEngine = makeHapticEngine
        self.preferences = preferences
        self.requestSystemClick = requestSystemClick
    }
    private var hapticFeedbackEnabled = true

    /// Core Haptics needs Full Access: a sandboxed extension without it cannot reach
    /// the haptic server. The controller must be TOLD, because without this it kept
    /// retrying and each attempt blocked the main thread.
    private var fullAccessGranted = false

    /// Set once engine creation has failed, and never retried for the lifetime of the
    /// controller.
    ///
    /// WHY THIS EXISTS: `emit()` falls through to `startEngine()` whenever `engine` is
    /// nil, so with Full Access off — a fully supported configuration — every single
    /// keystroke constructed a `CHHapticEngine` and called the synchronous
    /// `engine.start()`, which fails slowly. Measured on an iPhone 16e: main-thread
    /// stalls up to **3.7 seconds** and 220 dropped frames in a single second, while
    /// every instrumented path (keystroke 1.1ms, textDidChange, selectionDidChange,
    /// refreshSuggestions) stayed under 8ms. The keyboard was unusable and the cause
    /// was a haptic engine that could never start.
    private var engineUnavailable = false

    /// One crisp transient: intensity + sharpness (each 0…1), plus the intensity
    /// to use for the `.rigid` impact fallback.
    struct Tick: Equatable {
        let intensity: Float
        let sharpness: Float
        let fallbackIntensity: CGFloat

        init(_ intensity: Float, _ sharpness: Float, fallback: CGFloat) {
            self.intensity = intensity
            self.sharpness = sharpness
            self.fallbackIntensity = fallback
        }
    }

    // Native keyboard patterns (intensity, sharpness). Fallback intensities keep
    // the same ordering on the .rigid impact.
    /// KeyboardInputText: letters, digits and symbols.
    static let inputTextTick = Tick(0.51, 0.31, fallback: 0.55)
    /// KeyboardInputSeparator: space.
    static let separatorTick = Tick(0.43, 0.64, fallback: 0.47)
    /// KeyboardDeletion: the first delete of a press.
    static let deletionTick = Tick(0.45, 0.313, fallback: 0.5)
    /// KeyboardDeletionRepeat: each repeated character delete.
    static let deletionRepeatTick = Tick(0.35, 0.313, fallback: 0.4)
    /// KeyboardDeletionRapid: word (and larger) deletes.
    static let deletionRapidTick = Tick(0.4, 0.313, fallback: 0.45)
    /// KeyboardOther: shift, return, 123 and the other function keys.
    static let otherTick = Tick(0.49, 0.229, fallback: 0.53)
    /// UIStatesFeedbackGenerator HapticTouchPreview: entering space-bar
    /// cursor (trackpad) mode.
    static let cursorModeTick = Tick(0.925, 0.188, fallback: 0.9)

    /// UISelectionFeedbackGenerator's default pattern, which the native long-press
    /// popup plays when it opens and whenever the selected choice changes.
    static let selectionTick = Tick(0.4, 0.271, fallback: 0.45)

    /// Native gives every key the letter feedback in a secure text field, so
    /// key classes cannot be told apart by feel or sound.
    var secureEntry = false

    static func tick(for key: KeyboardKey) -> Tick {
        switch key {
        case .character, .symbol: inputTextTick
        case .space: separatorTick
        case .backspace: deletionTick
        default: otherTick
        }
    }

    // MARK: Lifecycle

    /// Release a hidden keyboard's engine. A later prepare can start a fresh one;
    /// callbacks from the previous generation cannot modify that replacement.
    func suspend() {
        engineGeneration += 1
        let previous = engine
        engine = nil
        previous?.stop(completionHandler: nil)
    }

    /// `hasFullAccess` comes from the input view controller; Core Haptics is
    /// unreachable without it.
    func prepare(hasFullAccess: Bool) {
        if hasFullAccess, !fullAccessGranted {
            // Newly granted: it is worth one more attempt.
            engineUnavailable = false
        }
        fullAccessGranted = hasFullAccess
        guard hasFullAccess else {
            // Invalidate callbacks before asynchronously stopping an old engine.
            // No shared preference reads, prewarming or start attempts while denied.
            engineGeneration += 1
            let previous = engine
            engine = nil
            previous?.stop(completionHandler: nil)
            return
        }
        reloadPreferences()
        guard hapticFeedbackEnabled else { return }
        rigidFeedback.prepare()
        startEngine()
    }

    func reloadPreferences() {
        hapticFeedbackEnabled = preferences.hapticFeedbackEnabled
        typingSoundsEnabled = preferences.typingSoundsEnabled
    }

    /// Starts the engine ASYNCHRONOUSLY and at most once. Both guards matter: the
    /// synchronous `start()` blocks the main thread, and a single failure means it
    /// will keep failing, so retrying per keystroke only multiplies the stall.
    private func startEngine() {
        guard supportsHaptics, hapticFeedbackEnabled, fullAccessGranted,
              !engineUnavailable, engine == nil else { return }
        do {
            engineGeneration += 1
            let generation = engineGeneration
            let created = try makeHapticEngine()
            created.isAutoShutdownEnabled = true
            created.stoppedHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.engineGeneration == generation else { return }
                    self.engine = nil
                }
            }
            created.resetHandler = { [weak self] in
                Task { @MainActor in
                    guard let self, self.engineGeneration == generation,
                          self.fullAccessGranted, self.hapticFeedbackEnabled else { return }
                    self.engine?.start(completionHandler: { _ in })
                }
            }
            // Held before starting so the completion handler never has to send a
            // non-Sendable engine across an isolation boundary; until the start
            // succeeds a play() simply throws and emit() falls back to the impact.
            engine = created
            // Async start: the synchronous variant is what blocked the main thread.
            created.start { [weak self] error in
                Task { @MainActor in
                    guard let self, self.engineGeneration == generation,
                          self.fullAccessGranted, self.hapticFeedbackEnabled else { return }
                    guard error == nil else {
                        self.engine = nil
                        self.engineUnavailable = true
                        return
                    }
                    // Prewarm with an imperceptible zero-intensity transient so the
                    // first real key tap doesn't pay the cold-start latency.
                    try? self.play(intensity: 0, sharpness: 0)
                }
            }
        } catch {
            engine = nil
            engineUnavailable = true
        }
    }

    // MARK: Public API

    func keyTouched(_ key: KeyboardKey) {
        #if DEBUG
        TypingTiming.shared.record("feedback_request", detail: "haptic", suppressed: !(fullAccessGranted && hapticFeedbackEnabled && key != .emoji))
        #endif
        // The native pattern for this key's class; the emoji key stays silent.
        if hapticFeedbackEnabled, key != .emoji {
            emit(secureEntry ? Self.inputTextTick : Self.tick(for: key))
        }
        playInputClick(secureEntry ? .input : KeyboardClickSound(key: key))
    }

    func suggestionAccepted() {
        #if DEBUG
        TypingTiming.shared.record("feedback_request", detail: "haptic", suppressed: !(fullAccessGranted && hapticFeedbackEnabled))
        #endif
        // iOS 26 plays the KeyboardInputText pattern for a candidate.
        if hapticFeedbackEnabled {
            emit(Self.inputTextTick)
        }
        playInputClick(.input)
    }

    func cursorDragBegan() {
        #if DEBUG
        TypingTiming.shared.record("feedback_request", detail: "haptic", suppressed: !(fullAccessGranted && hapticFeedbackEnabled))
        #endif
        if hapticFeedbackEnabled {
            emit(Self.cursorModeTick)
        }
    }

    /// The long-press popup opened or its selected choice changed.
    func selectionChanged() {
        if hapticFeedbackEnabled {
            emit(Self.selectionTick)
        }
    }

    func backspaceRepeated(unit: BackspaceDeletionUnit) {
        #if DEBUG
        TypingTiming.shared.record("feedback_request", detail: "haptic", suppressed: !(fullAccessGranted && hapticFeedbackEnabled))
        #endif
        if hapticFeedbackEnabled {
            switch unit {
            case .character:
                emit(Self.deletionRepeatTick)
            case .word, .sentence, .availableContext:
                emit(Self.deletionRapidTick)
            }
        }
        playInputClick(.delete)
    }

    // MARK: Playback

    private func playInputClick(_ sound: KeyboardClickSound) {
        #if DEBUG
        TypingTiming.shared.record("feedback_request", detail: "click", suppressed: !inputClicksEnabled)
        #endif
        guard inputClicksEnabled else { return }
        // No custom audio session, duplicate click or per-key volume adjustment.
        requestSystemClick(sound)
    }

    private func emit(_ tick: Tick) {
        // Gate before Core Haptics, the UIKit fallback, or DEBUG preference reads.
        guard fullAccessGranted, hapticFeedbackEnabled else { return }
        var tick = tick
        #if DEBUG
        // Live tuning: when the app's debug sliders are engaged, every tick uses
        // the same dialed-in intensity/sharpness so the feel can be matched on
        // hardware. Read fresh each keystroke to pick up slider changes.
        let prefs = KeyboardPreferences()
        if prefs.debugHapticOverrideEnabled {
            tick = Tick(
                Float(prefs.debugHapticIntensity),
                Float(prefs.debugHapticSharpness),
                fallback: CGFloat(prefs.debugHapticIntensity)
            )
        }
        #endif
        if supportsHaptics, engine != nil {
            do {
                try play(intensity: tick.intensity, sharpness: tick.sharpness)
                return
            } catch {
                engine = nil // died between taps
            }
        }
        rigidFeedback.impactOccurred(intensity: tick.fallbackIntensity)
        rigidFeedback.prepare()
        // Deliberately NOT relighting the engine here. This is the keystroke path, and
        // startEngine() used to run on it: with Full Access off it constructed and
        // synchronously started an engine that could never work, once per keypress.
        // Relighting is now driven by prepare() at presentation instead.
    }

    private func play(intensity: Float, sharpness: Float) throws {
        guard fullAccessGranted, hapticFeedbackEnabled, let engine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: 0
        )
        let pattern = try CHHapticPattern(events: [event], parameters: [])
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: CHHapticTimeImmediate)
    }
}
