import notify
import UIKit
import os

// Controller tests subclass this to supply the public UITextDocumentProxy contract.
class KeyboardViewController: UIInputViewController {
    // UIKit's view-service operator can retain loaded children that it never
    // presents. Keep only weak discovery links; a sibling appearance is our
    // timer-free signal to release their expensive render trees.
    private static let loadedControllers = NSHashTable<KeyboardViewController>.weakObjects()
    private(set) var isContentSuspended = false
    private var isPresentationActive = false
    private let memoryProbe = MemoryProbe()
    /// Lifecycle telemetry so the running extension can be observed on the
    /// Simulator via: `xcrun simctl spawn booted log stream --predicate
    /// 'subsystem == "org.unmukto.obadh.keyboard"'`.
    private let lifecycleLog = Logger(subsystem: "org.unmukto.obadh.keyboard", category: "lifecycle")
    /// The engine this controller types with. Controller tests override
    /// `makeEngine` to run the production controller against a stub.
    class func makeEngine() -> KeyboardEngine { ObadhEngineClient.shared }
    private lazy var engine: KeyboardEngine = type(of: self).makeEngine()
    private lazy var composer = KeyboardComposer(
        engine: engine,
        compositionSuggestionLimit: suggestionSlotCount
    )
    /// How many text candidates the strip can show. Three on iPhone, up to six on
    /// iPad — see `PadAxisMetrics.suggestionSlotCount`. Read from the same metrics
    /// the bar lays itself out from, so the two cannot disagree.
    private var suggestionSlotCount: Int {
        currentMetrics.suggestionSlotCount
    }
    private let compositionController = TextCompositionController()
    /// A commit that changed the typed word (an auto-inserted correction or an
    /// exact loanword). The next backspace, before any other key, puts back what
    /// was typed, as native keyboards do.
    private struct CommitUndo {
        let literal: String
        let inserted: String
        let contextTail: String
        /// Whether restoring also teaches the engine to keep the literal (an
        /// undo event) and takes back what the replacement taught.
        let learnsKeep: Bool
        /// The replacement's learn receipt.
        let receipt: LearnReceipt?
    }
    private var commitUndo: CommitUndo?
    /// Serial queue for every session and personal-store call (ranking, next
    /// words, learning, saving), so they stay off the main thread and run one
    /// at a time, as the engine requires.
    private let engineQueue = DispatchQueue(label: "org.unmukto.obadh.engine", qos: .userInitiated)
    /// Where the personal store lives: the App Group. A test subclass overrides
    /// it with a directory of its own.
    class func makePersonalStore() -> PersonalStore { .shared() }
    /// The engine's personal store kept in step with the App Group file; nil
    /// for an engine that keeps none (controller tests). Used on `engineQueue`.
    private lazy var personalSync: PersonalSync? = (engine as? PersonalStoreHandle).map {
        PersonalSync(store: type(of: self).makePersonalStore(), handle: $0)
    }
    private var personalClearToken: Int32?
    /// The text before the open word, read when it began: what the engine
    /// ranks and learns the word after.
    private var wordContextBefore = ""
    private let feedbackController = KeyboardFeedbackController()
    private let backspaceRepeater = BackspaceRepeatController()
    private var suggestionBar = SuggestionBarView()
    /// Voice typing: remote control for the app's recognizer plus the draft writer.
    private let voice = VoiceKeyboardCoordinator()
    private let voicePreferences = VoicePreferences()
    /// Emoji for the word that was just committed, kept on screen after a space
    /// while the text slots move on to next-word suggestions. Cleared by the next
    /// letter. Committing used to blank the emoji slot outright, which put the
    /// suggestion one keystroke out of reach at exactly the moment a user reaches
    /// for it.
    private var carriedEmojis: [EmojiSuggestion] = []
    private var emojiPanelView = EmojiPanelView()
    private let emojiRecentStore = EmojiRecentStore()
    // Per-emoji skin-tone memory, shared with the emoji panel (same App Group
    // store), so a tone picked anywhere is remembered everywhere.
    private let emojiVariantPreferenceStore = EmojiVariantPreferenceStore()
    private lazy var emojiDataStore = EmojiDataStore(bundle: Bundle(for: KeyboardViewController.self))
    private var keyboardStack = UIStackView()
    // The system's own keyboard backdrop material (blur + tint). On iOS 26 this
    // adopts the Liquid Glass keyboard look automatically, and it is
    // non-transparent so touches over the inter-key gaps still reach the clear
    // KeyboardTouchSurfaceView. Preferred over a hand-rolled UIVisualEffect,
    // which reads as a distinct rectangle vs. the surrounding keyboard.
    private var themeBackdrop = KeyboardThemeBackdropView()
    private var themeAppearance = KeyboardAppearance()
    private var themePalette: KeyboardThemePalette?
    private var themePaletteScheme: ThemeColorScheme?
    private var renderedThemePalette: KeyboardThemePalette?
    private var renderedKeyOutlines = false
    private var themePhoto: CGImage?
    private var themePhotoRevision: UUID?
    private var themePhotoTask: Task<Void, Never>?
    private var themeGeneration = UUID()
    private var themeNotificationToken: Int32?
    private var keyboardBackgroundView = UIInputView(frame: .zero, inputViewStyle: .keyboard)
    private let keyboardTouchSurface = KeyboardTouchSurfaceView()
    // Swipe typing (docs/swipe-typing.md). Off unless the preference is on.
    private let swipeTrail = SwipeTrailView()
    private lazy var swipeSession = SwipeTypingSession(
        lexiconURL: Bundle(for: KeyboardViewController.self)
            .url(forResource: "bn-swipe", withExtension: "bin", subdirectory: "ObadhModels/swipe"),
        queue: engineQueue)
    /// The word the last swipe inserted, until the next edit.
    private var swipeCommit: SwipeCommit?
    /// The preference, read when the keyboard appears.
    private var swipeTypingEnabled = false
    #if DEBUG
    private var timingPreviewOrigin: TypingTiming.Origin?
    #endif
    private let keyPreviewCallout = KeyboardKeyPreviewCallout()
    private let variantPopup = KeyboardVariantPopupView()
    /// Long-press Bangla choices per Roman key, built from Obadh's own rules.
    private lazy var longPressCatalog: LongPressCatalog? = Bundle(for: KeyboardViewController.self)
        .url(forResource: "longpress-options-v1", withExtension: "json", subdirectory: "ObadhModels/longpress")
        .flatMap(LongPressCatalog.load(from:))
    /// iOS 26+ Liquid Glass group hosting `keyboardStack`, so all per-key glass
    /// views render in a single merged pass instead of ~33 separate ones. nil
    /// below iOS 26, where keys use the solid fill and the stack lives directly
    /// on `view`.
    private var keyboardGlassContainer: UIVisualEffectView?
    #if DEBUG
    // Agentic control channel — DEBUG builds only (see KeyboardDebugChannel).
    private lazy var debugChannel = KeyboardDebugChannel(handler: self)
    #endif
    private var keyButtons: [KeyboardKeyButton] = []
    private var highlightedKeyButton: KeyboardKeyButton?
    private var activeTouchKey: KeyboardKey?
    private var cursorDragRemainder: CGFloat = 0
    private var isCursorDragging = false
    private struct CursorDragContext: Equatable {
        let document: UUID?
        let before: String?
        let after: String?
        let selected: String?
    }
    private var cursorDragSettleUntil: CFTimeInterval = 0
    private var cursorDragSettleContext: CursorDragContext?
    private var keyPreviewDismissal: DispatchWorkItem?
    private var shifted = false
    /// iPad caps lock. Distinct from `shifted`: it survives a keypress, and the
    /// key draws a filled glyph. Only ever laid out on iPad (see PadFamily).
    private var capsLocked = false
    /// Bumped whenever a key preview is shown, so a stale fade-out completion
    /// cannot hide a newer preview.
    private var keyPreviewGeneration = 0
    /// When Shift was last tapped, for the native double-tap Caps Lock (a second
    /// tap within `shiftDoubleTapWindow`; UIKitCore `_shiftLockFirstTapTime`).
    private var lastShiftTapAt: CFTimeInterval?
    /// Shift engages at touch-down, as native's does (downActionShift), so the
    /// keycaps change the moment the finger lands; the lift then keeps it on.
    private var shiftEngagedAtTouchDown = false
    /// Shift is down while other keys are typed. Native keeps shift on for all
    /// of them (setShiftOffIfNeeded does nothing while the key is held).
    private var shiftHeldForTyping = false
    private static let shiftDoubleTapWindow: CFTimeInterval = 0.3

    private var isPadIdiom: Bool {
        traitCollection.userInterfaceIdiom == .pad
    }

    /// The width the layout is being built for. `view.bounds` is zero before the
    /// first layout pass, so fall back to the screen's shorter side.
    private var layoutWidth: CGFloat {
        let bounds = view.bounds.width
        guard bounds > 1 else { return min(screenSize.width, screenSize.height) }
        return bounds
    }

    private var screenSize: CGSize {
        view.window?.windowScene?.screen.bounds.size ?? UIScreen.main.bounds.size
    }

    /// The layout family, which is a property of the DEVICE and so must not move
    /// when the iPad rotates. See PadFamily.forPortraitWidth.
    private var padFamily: KeyboardLayoutProvider.PadFamily {
        KeyboardLayoutProvider.PadFamily.forScreen(screenSize)
    }

    /// Our own bounds are always wider than tall, so orientation comes from the
    /// layout width against the device's portrait width — never from our aspect.
    private var padIsLandscape: Bool {
        isPadIdiom && isLandscapeLayout
    }
    private var isLandscapeLayout: Bool {
        layoutWidth > min(screenSize.width, screenSize.height) + 1
    }
    private var keyboardMode: KeyboardMode = .letters
    /// Whether anything was typed since switching to the 123 or #+= page; native
    /// returns to letters after "something, then space" (UIKeyboardLayoutStar).
    private var typedSincePageSwitch = false
    /// When the previous key press committed; guards the iPad dismiss key.
    private var lastKeyPressTime: CFTimeInterval = 0
    private static let dismissGuardInterval: CFTimeInterval = 0.5
    private var fieldPolicy = KeyboardFieldPolicy()
    private var hostDocumentIdentifier: UUID?
    private var hostKeyboardType: UIKeyboardType?
    private var manualShiftOverride: Bool?
    private var previousKeyWasSpace = false
    /// Native's double-space shortcut is a QUICK double-tap, not "any two spaces":
    /// only a second space inside this window converts to dari; a slower one types a
    /// plain space. Monotonic clock so host clock changes can't confuse it.
    private static let dariDoubleSpaceWindow: TimeInterval = 0.35
    private var lastSpaceKeyTime: CFTimeInterval = 0
    private var suggestionGeneration = 0
    /// The in-flight suggestion query. Each keystroke supersedes the last, so the
    /// previous one is cancelled rather than left to run: dispatch skips a work item
    /// cancelled before it starts, which stops the serial queue from accumulating
    /// stale FST traversals. Without this, typing N characters enqueued N searches
    /// with N-1 already irrelevant — the results were discarded by
    /// `suggestionGeneration`, but the work still ran and still cost battery.
    private var pendingSuggestionWork: DispatchWorkItem?
    private var isUpdatingTextProxy = false
    /// Set while the suggestion bar is showing corrections for an already-committed word
    /// the cursor sits in, so a tap replaces that word rather than inserting a next word.
    private var activeCursorWord: CursorWord?
    /// Whether the deterministic literal currently shown is NOT a dictionary word. When
    /// true the first suggestion slot is quoted ("keep my spelling"), native-style,
    /// independent of the auto-insert setting. Computed off-main each settle; reset
    /// before every composition refresh so a stale quote never shows.
    private var deterministicIsOOV = false
    private var showsSpaceLanguageIntro = false
    private var showsEmojiPanel = false
    private var isEmojiSearchActive = false
    private var emojiSearchQuery = ""
    private var emojiSearchLanguage: EmojiSearchLanguage = .english
    /// The GIF and sticker picker. Created the first time it is opened, so a
    /// build without a KLIPY key, or a user who never opens it, pays nothing.
    private var mediaPanelView: MediaPanelView?
    private var showsMediaPanel = false
    private var isMediaSearchActive = false
    private var mediaSearchQuery = ""
    private var mediaSearchLanguage: EmojiSearchLanguage = .english
    private var mediaPanelBottomToSafeAreaConstraint: NSLayoutConstraint?
    private var mediaPanelBottomToKeyboardConstraint: NSLayoutConstraint?
    private var mediaTransport: URLSessionMediaTransport?
    /// Replaces the real network, pasteboard and preferences. Tests and DEBUG fixtures only.
    var mediaEnvironmentOverride: MediaEnvironment?
    /// A search field above the keys is taking the typing, for emoji or for media.
    private var isPanelSearchActive: Bool { isEmojiSearchActive || isMediaSearchActive }
    private var showsAuxiliaryPanel: Bool { showsEmojiPanel || showsMediaPanel }
    private let keyboardPreferences = KeyboardPreferences()
    private var spaceLanguageIntroDismissal: DispatchWorkItem?
    private var keyboardStackLeadingConstraint: NSLayoutConstraint?
    private var keyboardStackTrailingConstraint: NSLayoutConstraint?
    private var keyboardStackTopConstraint: NSLayoutConstraint?
    private var keyboardStackBottomConstraint: NSLayoutConstraint?
    private var keyboardStackHeightConstraint: NSLayoutConstraint?
    private var rowHeightConstraints: [NSLayoutConstraint] = []
    private var emojiPanelBottomToSafeAreaConstraint: NSLayoutConstraint?
    private var emojiPanelBottomToKeyboardConstraint: NSLayoutConstraint?
    private var keyboardHeightConstraint: NSLayoutConstraint?
    private var viewWillAppearWasCalled = false
    /// WORKAROUND (KI-001): the system band above us is the HOST's
    /// `+[UIKeyboardImpl additionalTopPaddingForRoundedKeyboard]`, i.e. 24 minus
    /// the top keyplane padding of whatever native layout the host last built. A
    /// cold host has built none, so the band is 0. Posting the keyboard-settings
    /// Darwin notification makes the host refresh its keyboard defaults, which
    /// builds a native layout (padding 17); a real height change then makes the
    /// host re-place us with the band. The notification name is undocumented, so
    /// the whole workaround compiles only under `HOST_BAND_NUDGE`, switched by
    /// `OBADH_HOST_BAND_NUDGE` in Config/Workarounds.xcconfig.
    #if HOST_BAND_NUDGE
    private static let keyboardSettingsChangedNotification = "AppleKeyboardsSettingsChangedNotification"
    #endif
    /// Added to the asked height for one beat to force the host to re-place us.
    private var hostBandNudgeExtra: CGFloat = 0
    private var lastAppliedMetricSize: CGSize = .zero
    // Legacy-presentation detection state (see recordPresentationTransient).
    private var presentationTransients: [CGFloat] = []
    private var presentationClassified = false
    // Presentation-path discrimination (iOS 27 adds its container band only on
    // some paths): counters surfaced by the probe overlay to find the signal.
    private var presentationCount = 0
    private let processStart = CACurrentMediaTime()

    #if DEBUG
    /// On-keyboard overlay dumping the presentation context iOS hands us in the current
    /// host app. Toggle from the app's debug panel; capture in Messenger vs Safari vs a
    /// legacy app to learn how the system frames the extension, then adapt to match.
    private let presentationProbeLabel = UILabel()
    /// Fiducial hairlines at the view's top edge and the strip's bottom, so any
    /// screenshot self-certifies our geometry (band = container edge → top hairline;
    /// strip = distance between the two lines) with no detector heuristics.
    private let probeTopHairline = UIView()
    private let probeStripHairline = UIView()
    private var lastProbeString = ""
    /// Forces the height we ask for, independent of the metrics we render, so the
    /// band's law can be measured by sweeping the ask and reading the resulting
    /// band off the fiducials (`ask:<pt>`; `ask:0` restores). DEBUG only.
    private var debugAskOverride: CGFloat?
    /// Complete layout-pass trace for the sizing investigation: every distinct
    /// height the system lays us out at, with the ask in force at that moment.
    /// The classifier's `presentationTransients` is a filtered view of this; the
    /// filtering is what hid the race, so the raw sequence is logged separately.
    private var lastTracedHeight: CGFloat = -1
    private var frameMonitor: CADisplayLink?
    private var frameWindowStart: CFTimeInterval = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var frameCount = 0
    private var droppedFrames = 0
    private var worstFrameMs: Double = 0
    /// Distinct laid-out heights since the last recorded presentation, `*`-marked
    /// when the pass arrived before `viewWillAppear` (those are invisible to the
    /// shipping classifier) and `|`-separated at each `viewWillAppear`. The probe
    /// shows the tail; KeyboardSizingLog stores the whole thing.
    private var layoutTrace: [String] = []
    private var sizingRecordWrite: DispatchWorkItem?
    private var sizingRecordIdentifier = 0
    private var presentationUptime: Double = 0
    #endif

    override func loadView() {
        // Match UIKit's previous default shell; the separate keyboard-style
        // background continues to own material rendering and sizing is unchanged.
        let input = KeyboardInputView(frame: .zero, inputViewStyle: .default)
        input.inputClicksEnabled = { [weak feedbackController] in
            feedbackController?.inputClicksEnabled ?? false
        }
        inputView = input
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        lifecycleLog.notice("OBADH-LIFECYCLE viewDidLoad — extension loaded, backdrop=\(String(describing: type(of: self.keyboardBackgroundView)), privacy: .public)")
        // As early as possible, so the host's async defaults refresh can land
        // before its first placement of us.
        requestHostNativeLayout()
        memoryProbe.controllerDidLoad(self)
        Self.loadedControllers.add(self)
        memoryProbe.record("viewDidLoad")
        recordFullAccessIfGranted()
        configureInputViewShell()
        openEngine()
        memoryProbe.record("engine opening queued")
        // Haptics are prepared in viewWillAppear, only for an actual presentation.
        themeAppearance = keyboardPreferences.appearance
        if !themeAppearance.isSystem, let preset = KeyboardThemeCatalog.preset(themeAppearance.themeID) {
            let scheme = currentThemeScheme
            themePalette = KeyboardThemePalette(preset: preset, scheme: scheme)
            themePaletteScheme = scheme
        }
        configureRootView()
        configureSuggestionBar()
        memoryProbe.record("root and suggestion bar configured")
        configureEmojiPanel()
        memoryProbe.record("emoji panel configured")
        voice.host = self
        synchronizeHostInputTraits(forceRead: true)
        reloadKeyboardRows()
        memoryProbe.record("key rows built")
        reloadTheme(force: true)
        refreshKeyboard()
        startThemeObserver()
        #if DEBUG
        startKeyTintObserver()
        configurePresentationProbe()
        startBandObservationProbe()
        #endif
        memoryProbe.record("viewDidLoad end")
        if Self.loadedControllers.allObjects.contains(where: { $0 !== self && $0.isPresentationActive }) {
            suspendContentIfInactive()
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        memoryProbe.record("memoryWarning")
        mediaPanelView?.handleMemoryPressure()
        suspendContentIfInactive()
    }

    /// Leave UIKit's root input view and sizing contract intact. Only our own
    /// content is discarded; a later appearance recreates it synchronously.
    private func suspendContentIfInactive() {
        guard isViewLoaded, !isPresentationActive, !isContentSuspended else { return }
        resetCompositionBookkeeping()
        keyboardTouchSurface.cancelTracking()
        hideKeyPreview(animated: false)
        backspaceRepeater.end()
        spaceLanguageIntroDismissal?.cancel()
        spaceLanguageIntroDismissal = nil
        voice.hostDidDisappear()
        feedbackController.suspend()
        discardMediaPanel()
        isContentSuspended = true
        themePhotoTask?.cancel(); themePhotoTask = nil
        themeGeneration = UUID(); themePhoto = nil; themePhotoRevision = nil
        themePalette = nil; themePaletteScheme = nil
        themeBackdrop.removeFromSuperview(); themeBackdrop = KeyboardThemeBackdropView()
        KeyboardThemeBackdropView.purgeSceneCache()

        highlightedKeyButton = nil
        activeTouchKey = nil
        keyButtons.removeAll()
        keyboardTouchSurface.keyRows = []
        NSLayoutConstraint.deactivate(rowHeightConstraints)
        rowHeightConstraints.removeAll()
        for row in keyboardStack.arrangedSubviews {
            keyboardStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        keyboardStack.removeFromSuperview()
        // Removing each owned subview also removes its constraints to the root.
        swipeSession.cancelPending()
        swipeCommit = nil
        swipeTrail.clear()
        for child in [keyboardBackgroundView, suggestionBar, emojiPanelView,
                      keyboardTouchSurface, swipeTrail, keyPreviewCallout] { child.removeFromSuperview() }
        keyboardGlassContainer?.removeFromSuperview()
        keyboardGlassContainer = nil
        // UIStackView keeps layout bookkeeping for removed arranged subviews.
        // Drop the stack itself as well, rather than parking that cache.
        keyboardStack = UIStackView()
        keyboardStackLeadingConstraint = nil
        keyboardStackTrailingConstraint = nil
        keyboardStackTopConstraint = nil
        keyboardStackBottomConstraint = nil
        keyboardStackHeightConstraint = nil
        emojiPanelBottomToSafeAreaConstraint = nil
        emojiPanelBottomToKeyboardConstraint = nil

        // Empty, detached controls keep late host callbacks harmless without
        // retaining the laid-out collection, glass surfaces or backing stores.
        suggestionBar = SuggestionBarView()
        emojiPanelView = EmojiPanelView()
        keyboardBackgroundView = UIInputView(frame: .zero, inputViewStyle: .keyboard)
        emojiDataStore = .empty
        lastAppliedMetricSize = .zero
        lastAppearanceState = nil
        metricsCache = nil
        memoryProbe.record("content shed")
    }

    private func restoreContentIfNeeded() {
        guard isContentSuspended else { return }
        isContentSuspended = false
        configureKeyboardBackground()
        configureSuggestionBar()
        emojiDataStore = EmojiDataStore(bundle: Bundle(for: KeyboardViewController.self))
        configureEmojiPanel()
        if isEmojiSearchActive { syncEmojiSearchQuery() }
        reloadKeyboardRows()
        refreshKeyboard()
        view.setNeedsLayout()
        reloadTheme(force: true)
        memoryProbe.record("content restored")
    }

    deinit {
        themePhotoTask?.cancel()
        if let token = themeNotificationToken { notify_cancel(token) }
        if let token = personalClearToken { notify_cancel(token) }
        #if DEBUG
        stopKeyTintObserver()
        #endif
    }

    /// Opens the model files and loads the personal store on the engine queue,
    /// so loading never holds up the first layout. Until the model is open the
    /// literal types as usual (it needs no model) and the bar waits.
    private func openEngine() {
        let engine = self.engine
        let sync = personalSync
        let bundle = Bundle(for: KeyboardViewController.self)
        engineQueue.async {
            engine.openModel(in: bundle)
            sync?.load()
            sync?.store.removeLegacyData(defaults: KeyboardPreferences.sharedDefaults)
        }
        guard personalClearToken == nil, let sync else { return }
        // The app posts this after a clear; a running keyboard drops what it
        // holds at once, so nothing cleared is ever offered or saved again.
        var token: Int32 = 0
        let status = notify_register_dispatch(PersonalStore.clearedNotification, &token, engineQueue) { _ in
            sync.honourClearMarker()
        }
        if status == NOTIFY_STATUS_OK { personalClearToken = token }
    }

    private func startThemeObserver() {
        guard themeNotificationToken == nil else { return }
        var token: Int32 = 0
        let status = notify_register_dispatch(KeyboardPreferences.appearanceChangedNotification, &token, .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadTheme() }
        }
        if status == NOTIFY_STATUS_OK { themeNotificationToken = token }
    }

    private var currentThemeScheme: ThemeColorScheme {
        switch fieldPolicy.traits.appearance {
        case .light: return .light
        case .dark: return .dark
        case .automatic:
            return view.window?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        }
    }

    private func applyThemeInterfaceStyle() {
        if !themeAppearance.isSystem {
            // A themed keyboard follows its host; artwork never dictates the
            // appearance of the native glass or the system-owned dock.
            switch fieldPolicy.traits.appearance {
            case .automatic: overrideUserInterfaceStyle = .unspecified
            case .light: overrideUserInterfaceStyle = .light
            case .dark: overrideUserInterfaceStyle = .dark
            }
        } else if themeAppearance.mode != .automatic {
            overrideUserInterfaceStyle = themeAppearance.mode == .dark ? .dark : .light
        } else {
            switch fieldPolicy.traits.appearance {
            case .automatic: overrideUserInterfaceStyle = .unspecified
            case .light: overrideUserInterfaceStyle = .light
            case .dark: overrideUserInterfaceStyle = .dark
            }
        }
    }

    private func reloadTheme(force: Bool = false) {
        let next = keyboardPreferences.appearance
        let retryPhoto = next.photoID != nil && (themePhoto == nil || themePhotoRevision != next.revision) && themePhotoTask == nil
        guard force || next != themeAppearance || retryPhoto else { return }
        let retainPhoto = next.photoID != nil && next.photoID == themeAppearance.photoID && themePhoto != nil
        themeAppearance = next
        guard !isContentSuspended else { return }
        themePhotoTask?.cancel(); themePhotoTask = nil
        let generation = UUID(); themeGeneration = generation
        if !retainPhoto { themePhoto = nil; themePhotoRevision = nil }
        let preset = next.isSystem || next.photoID != nil ? nil : KeyboardThemeCatalog.preset(next.themeID)
        let scheme = currentThemeScheme
        themePalette = preset.map { KeyboardThemePalette(preset: $0, scheme: scheme) }
            ?? (retainPhoto ? .photo(for: scheme) : nil)
        themePaletteScheme = themePalette == nil ? nil : scheme
        if let id = next.photoID {
            themePhotoTask = Task { [weak self] in
                // Both metadata lookup and bounded decode stay off the typing
                // thread. Only the selected record needs a filesystem check.
                let image = await Task.detached(priority: .userInitiated) {
                    let store = KeyboardPhotoThemeStore()
                    guard let record = store.photo(id: id), let url = store.renderURL(record) else { return nil as CGImage? }
                    return KeyboardThemeImage.decode(url)
                }.value
                guard !Task.isCancelled, let self, self.themeGeneration == generation else { return }
                self.themePhotoTask = nil
                guard let image else { return } // Retry unavailable files on the next presentation.
                self.themePhoto = image; self.themePhotoRevision = next.revision
                let scheme = self.currentThemeScheme
                self.themePalette = .photo(for: scheme)
                self.themePaletteScheme = scheme
                self.presentTheme(preset: nil)
            }
        }
        presentTheme(preset: preset)
    }

    private func presentTheme(preset: KeyboardThemePreset?) {
        let rebuild = renderedThemePalette != themePalette || renderedKeyOutlines != themeAppearance.keyOutlines
        if rebuild {
            keyboardTouchSurface.cancelTracking()
            hideKeyPreview(animated: false)
        }
        applyThemeInterfaceStyle()
        themeBackdrop.display(preset: preset, photo: themePhoto, palette: themePalette)
        // The strip stays native glass, with the artwork gradually appearing
        // beneath it. Ink follows the host-matched theme treatment.
        suggestionBar.themePalette = themePalette
        if rebuild {
            reloadKeyboardRows()
        } else if themePalette != nil {
            for button in keyButtons {
                button.updateThemeSurface(
                    transparency: themeAppearance.keyTransparency,
                    outlines: themeAppearance.keyOutlines,
                    borderStrength: themeAppearance.keyBorderStrength)
            }
        }
        refreshKeyboard()
    }

    #if DEBUG
    /// Live native-parity tuning: the containing app posts a Darwin notification when
    /// a key-tint slider changes; re-style the keys so the change shows without a
    /// rebuild. DEBUG only.
    private func startKeyTintObserver() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let controller = Unmanaged<KeyboardViewController>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    // A debug tunable changed. Drop the memoized metrics (its cache key
                    // ignores debug values) and force a relayout so shadow, key tint,
                    // and suggestion height all re-read at once.
                    controller.metricsCache = nil
                    controller.applyLayoutMetricsIfNeeded(force: true)
                    controller.refreshKeyboard()
                }
            },
            KeyboardPreferences.debugKeyTintDarwinName as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func stopKeyTintObserver() {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(KeyboardPreferences.debugKeyTintDarwinName as CFString),
            nil
        )
    }

    /// A yellow top-left overlay reporting the geometry iOS hands the extension: view
    /// bounds, safe-area insets, window vs screen width (side-inset tell), the height
    /// constraint, and the nearest rounded-corner ancestor (the system's container
    /// silhouette). Read it in different host apps to see legacy vs Liquid Glass framing.
    private func configurePresentationProbe() {
        presentationProbeLabel.numberOfLines = 0
        presentationProbeLabel.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
        presentationProbeLabel.textColor = .systemYellow
        presentationProbeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        presentationProbeLabel.isUserInteractionEnabled = false
        presentationProbeLabel.isHidden = true
        presentationProbeLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(presentationProbeLabel)
        NSLayoutConstraint.activate([
            presentationProbeLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            presentationProbeLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4)
        ])
        for line in [probeTopHairline, probeStripHairline] {
            line.backgroundColor = .systemYellow
            line.isUserInteractionEnabled = false
            line.isHidden = true
            view.addSubview(line)
        }
    }

    private func updatePresentationProbe() {
        let enabled = keyboardPreferences.debugPresentationProbeEnabled
        presentationProbeLabel.isHidden = !enabled
        probeTopHairline.isHidden = !enabled
        probeStripHairline.isHidden = !enabled
        guard enabled else { return }
        let text = presentationProbeString()
        presentationProbeLabel.text = text
        let hairline = 1 / (view.window?.screen.scale ?? 3)
        probeTopHairline.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: hairline)
        probeStripHairline.frame = CGRect(
            x: 0,
            y: suggestionBar.convert(suggestionBar.bounds, to: view).maxY,
            width: view.bounds.width,
            height: hairline
        )
        view.bringSubviewToFront(probeTopHairline)
        view.bringSubviewToFront(probeStripHairline)
        view.bringSubviewToFront(presentationProbeLabel)
        if text != lastProbeString {
            lastProbeString = text
            lifecycleLog.notice("OBADH-PROBE \(text.replacingOccurrences(of: "\n", with: " · "), privacy: .public)")
        }
    }

    private func presentationProbeString() -> String {
        let b = view.bounds
        let sa = view.safeAreaInsets
        // frame-in-window is the smoking gun for height fights: origin.y > 0 means the
        // container is taller than our view and the system bottom-anchored us in it
        // (the "extra band above the suggestions" presentation); win is the container
        // the system actually granted, hCon what we asked for.
        let win = view.window
        let frame = win.map { view.convert(view.bounds, to: $0) } ?? .zero
        let winSize = win?.bounds.size ?? .zero
        let scrW = win?.screen.bounds.width ?? UIScreen.main.bounds.width
        let ivH = inputView?.bounds.height ?? 0
        let hActive = keyboardHeightConstraint?.isActive ?? false
        let selfSizing = inputView?.allowsSelfSizing ?? false
        // wf = the extension window's frame in SCREEN coordinates: with the screen
        // height it answers exactly where the system placed us — dock height below
        // (scrH - wfY - winH) and any system band above our view inside the container.
        let winFrame = win?.frame ?? .zero
        let scrH = win?.screen.bounds.height ?? UIScreen.main.bounds.height
        let designCompat = Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool ?? false
        let m = currentMetrics
        return String(
            format: "b %.0f×%.0f  f(%.0f,%.0f)  win %.0f×%.0f  wf(%.0f,%.0f)  scr %.0f×%.0f\nsa L%.0f R%.0f T%.0f B%.0f  ivH %.0f  hCon %.0f/%@  ss %@  lg %@\nm s%.0f k%.0f r%.1f t%.0f b%.0f  rnd %@  glass %@  compat %@",
            b.width, b.height, frame.origin.x, frame.origin.y, winSize.width, winSize.height,
            winFrame.origin.x, winFrame.origin.y, scrW, scrH,
            sa.left, sa.right, sa.top, sa.bottom, ivH,
            keyboardHeightConstraint?.constant ?? 0, hActive ? "on" : "off", selfSizing ? "Y" : "N",
            KeyboardTheme.legacyPresentation ? "Y" : "N",
            m.suggestionHeight, m.minimumKeyHeight, m.rowSpacing,
            m.keyboardInsets.top, m.keyboardInsets.bottom,
            nearestRoundedAncestorDescription(), KeyboardGlassStyle.current.rawValue,
            designCompat ? "Y" : "N"
        ) + String(
            format: "\n#%d tr %@  a%.0f p%d n%d up%.1f",
            sizingRecordIdentifier,
            layoutTrace.suffix(6).joined(separator: "›"),
            preferredActiveKeyboardHeight,
            keyboardPreferences.debugPinnedPresentation,
            presentationCount,
            CACurrentMediaTime() - processStart
        )
    }

    /// Walks up from the extension's view to the window looking for the first ancestor
    /// whose layer is corner-rounded — the system's floating/curved keyboard container,
    /// if any. Reports its class, radius, and whether it clips.
    private func nearestRoundedAncestorDescription() -> String {
        var candidate: UIView? = view.superview
        var depth = 0
        while let current = candidate, depth < 10 {
            let radius = current.layer.cornerRadius
            if radius > 0.5 {
                return "\(type(of: current))·r\(Int(radius.rounded()))·clip\(current.clipsToBounds ? 1 : 0)"
            }
            candidate = current.superview
            depth += 1
        }
        return "none"
    }
    #endif

    /// Without Full Access this container is unreachable, so the write silently does
    /// nothing — which is precisely the signal. The containing app reads the stamp to
    /// learn that Full Access was granted; it has no API of its own to ask.
    private func recordFullAccessIfGranted() {
        guard hasFullAccess else { return }
        keyboardPreferences.fullAccessConfirmedAt = Date()
    }

    private func configureInputViewShell() {
        guard let inputView else { return }
        // Self-sizing + one height constraint requests our intended content size.
        // UIKit can still supply transient bounds or add host-owned margins; this
        // does not guarantee the outer container height on every presentation.
        // The minimal control with system sizing and no height constraint still
        // reproduces the outer-margin difference and chooses a different content
        // height. Keep our intended height independent of transient bounds; the
        // old 290/314 "phantom grants" were our metrics feedback loop (see below).
        inputView.allowsSelfSizing = true
        inputView.clipsToBounds = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isPresentationActive = true
        swipeTypingEnabled = keyboardPreferences.swipeTypingEnabled
        restoreContentIfNeeded()
        reloadTheme()
        memoryProbe.record("viewWillAppear")
        viewWillAppearWasCalled = true
        // Every presentation re-detects the host's container style (the host app
        // can differ each time we appear).
        presentationCount += 1
        presentationTransients.removeAll()
        presentationClassified = false
        // Diagnosis mode: hold the presentation class fixed so our asked height is
        // identical on every presentation, isolating the system's band from our own
        // changes. See KeyboardPreferences.debugPinnedPresentation.
        #if DEBUG
        // Diagnosis mode: pin the layout instead of detecting anything, so a capture
        // run can A/B the two strip heights on device.
        let pinned = keyboardPreferences.debugPinnedPresentation
        if pinned != 0 {
            presentationClassified = true
        }
        if KeyboardTheme.debugFullZoneStrip != (pinned == 2) {
            KeyboardTheme.debugFullZoneStrip = pinned == 2
            metricsCache = nil
        }
        #endif
        if KeyboardTheme.legacyPresentation {
            KeyboardTheme.legacyPresentation = false
            metricsCache = nil
        }
        #if DEBUG
        beginSizingRecord()
        #endif
        view.setNeedsUpdateConstraints()
        feedbackController.prepare(hasFullAccess: hasFullAccess)
        // Obadh may be returning to a field another keyboard has edited since we last
        // saw it. Any composition we remember is stale; start from whatever the
        // document is now.
        resetCompositionBookkeeping()
        synchronizeHostInputTraits(forceRead: true)
        // After the bounce through the app this is where a dictation resumes: the
        // panel comes back and the text spoken meanwhile lands.
        suggestionBar.setMicButton(visible: voicePreferences.micButtonEnabled && fieldPolicy.allowsVoice, state: .idle)
        voice.hostWillAppear()
        // A store unreadable before the first unlock loads now; a clear the app
        // made while the keyboard was away applies before anything is offered.
        let sync = personalSync
        engineQueue.async {
            sync?.retryIfUnloaded()
            sync?.honourClearMarker()
        }
    }

    override func updateViewConstraints() {
        super.updateViewConstraints()
        updateKeyboardHeightConstraintIfReady()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        synchronizeHostInputTraits(forceRead: true)
        voice.hostDidAppear()
        for controller in Self.loadedControllers.allObjects where controller !== self {
            controller.suspendContentIfInactive()
        }
        let residents = Self.loadedControllers.allObjects.filter { !$0.isContentSuspended }.count
        lifecycleLog.notice("OBADH-MEM resident hierarchies: \(residents, privacy: .public)")
        memoryProbe.record("viewDidAppear entry")
        lifecycleLog.notice("OBADH-LIFECYCLE viewDidAppear — keyboard visible, build=\(AppBuildInfo.summary, privacy: .public) style=\(self.traitCollection.userInterfaceStyle == .dark ? "dark" : "light", privacy: .public) size=\(NSCoder.string(for: self.view.bounds.size), privacy: .public)")
        #if DEBUG
        logBandObservationCandidates()
        startFrameMonitor()
        #endif
        nudgeHostPlacement()
        showSpaceLanguageIntro()
        // Reflect the current cursor context (e.g. next-word suggestions) now that we
        // are back, rather than showing whatever was in the bar when we left.
        refreshSuggestions()
        #if DEBUG
        debugChannel.start()
        #endif
        memoryProbe.record("viewDidAppear")
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Switching to another keyboard (or dismissing): the word in progress is already
        // ordinary text, so we only stop tracking it. Nothing is lost or stranded.
        resetCompositionBookkeeping()
        keyboardTouchSurface.cancelTracking()
        hideKeyPreview(animated: false)
        backspaceRepeater.end() // The emoji panel can own a repeat without an active key.
        // No request, animation or cached thumbnail outlives the presentation.
        if showsMediaPanel {
            closeMediaPanel()
            keyboardMode = fieldPolicy.initialMode
        }
        mediaTransport?.invalidate()
        mediaTransport = nil
        spaceLanguageIntroDismissal?.cancel()
        spaceLanguageIntroDismissal = nil
        viewWillAppearWasCalled = false
        voice.hostDidDisappear()
        let sync = personalSync
        engineQueue.async { sync?.save() }
        memoryProbe.record("viewWillDisappear")
        #if DEBUG
        stopFrameMonitor()
        // Capture short presentations too, before the deferred write would fire.
        writeSizingRecord()
        debugChannel.stop()
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !isContentSuspended else { return }
        #if DEBUG
        traceLayoutPass()
        #endif
        recordPresentationTransient()
        applyLayoutMetricsIfNeeded()
        if themePalette != nil, suggestionBar.superview != nil {
            let keyTop = keyboardGlassContainer?.frame.minY ?? keyboardStack.frame.minY
            if keyTop > suggestionBar.frame.minY {
                themeBackdrop.alignWithNativeSuggestionBand(
                    height: suggestionBar.frame.height,
                    keyFieldTop: keyTop,
                    suggestionTop: suggestionBar.frame.minY)
            }
        }
        updateKeyboardTouchRegions()
        memoryProbe.recordFirstLayout(of: view)
        #if DEBUG
        updatePresentationProbe()
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isPresentationActive = false
        suspendContentIfInactive()
    }

    #if DEBUG
    /// Frame-drop monitor. The per-keystroke profile showed only ~1.1 ms of
    /// main-thread work on an iPhone 16e, which cannot by itself feel laggy — so the
    /// cost has to be after our code returns, in layout and GPU compositing. This
    /// measures that directly: whether frames are actually being missed.
    ///
    /// Streams over USB alongside the keystroke lines:
    ///   idevicesyslog -u <udid> -m OBADH-
    private func startFrameMonitor() {
        frameMonitor?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(frameTick(_:)))
        link.add(to: .main, forMode: .common)
        frameMonitor = link
        frameWindowStart = CACurrentMediaTime()
        frameCount = 0
        droppedFrames = 0
        worstFrameMs = 0
        lastFrameTimestamp = 0
    }

    private func stopFrameMonitor() {
        frameMonitor?.invalidate()
        frameMonitor = nil
    }

    @objc private func frameTick(_ link: CADisplayLink) {
        guard viewIfLoaded?.window != nil else {
            // CADisplayLink retains its target. Host termination can detach us
            // without viewWillDisappear; release the monitor and polling then.
            stopFrameMonitor()
            debugChannel.stop()
            return
        }
        let now = link.timestamp
        TypingTiming.shared.record("frame_opportunity", frameTimestamp: now, targetTimestamp: link.targetTimestamp)
        // `targetTimestamp - timestamp` is the display's current frame budget, which
        // varies with ProMotion, so the threshold is derived rather than hardcoded.
        let expected = link.targetTimestamp - now
        if lastFrameTimestamp > 0 {
            let delta = now - lastFrameTimestamp
            worstFrameMs = max(worstFrameMs, delta * 1000)
            if delta > expected * 1.5 {
                // Count how many frame slots were missed, not just that one was.
                droppedFrames += Int((delta / max(expected, 0.0001)).rounded()) - 1
            }
        }
        lastFrameTimestamp = now
        frameCount += 1

        let elapsed = now - frameWindowStart
        guard elapsed >= 1.0 else { return }
        if droppedFrames > 0 || worstFrameMs > 25 {
            lifecycleLog.notice(
                "OBADH-FRAMES \(self.frameCount, privacy: .public) frames in \(Int(elapsed * 1000), privacy: .public)ms  dropped \(self.droppedFrames, privacy: .public)  worst \(Int(self.worstFrameMs), privacy: .public)ms  budget \(Int(expected * 1000), privacy: .public)ms"
            )
        }
        frameWindowStart = now
        frameCount = 0
        droppedFrames = 0
        worstFrameMs = 0
    }

    /// Last-resort search for a runtime observable of the system's container band.
    /// Two candidates the geometry argument does not already rule out:
    ///   1. keyboard-frame notifications — if the extension receives them at all, the
    ///      frame would be the CONTAINER's, and band = container − ourHeight − dock.
    ///   2. conversion into the screen's fixed coordinate space, which may route
    ///      through the remote-view transform even though `window.frame` reads (0,0).
    /// Both are logged so a device capture can confirm or close the question.
    private func startBandObservationProbe() {
        let names: [Notification.Name] = [
            UIResponder.keyboardWillShowNotification,
            UIResponder.keyboardDidShowNotification,
            UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardDidChangeFrameNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                self?.lifecycleLog.notice(
                    "OBADH-BANDPROBE notification \(name.rawValue, privacy: .public) frame=\(frame.map(NSCoder.string(for:)) ?? "nil", privacy: .public)"
                )
            }
        }
    }

    private func logBandObservationCandidates() {
        guard let window = view.window else { return }
        let screenSpace = window.screen.fixedCoordinateSpace
        let inScreen = view.convert(view.bounds, to: screenSpace)
        let windowInScreen = window.convert(window.bounds, to: screenSpace)
        lifecycleLog.notice(
            """
            OBADH-BANDPROBE geometry viewInScreen=\(NSCoder.string(for: inScreen), privacy: .public) \
            windowInScreen=\(NSCoder.string(for: windowInScreen), privacy: .public) \
            screen=\(NSCoder.string(for: window.screen.bounds), privacy: .public) \
            viewH=\(Int(self.view.bounds.height)) \
            safeArea=\(NSCoder.string(for: self.view.safeAreaInsets), privacy: .public) \
            windowSafeArea=\(NSCoder.string(for: window.safeAreaInsets), privacy: .public) \
            windowLevel=\(window.windowLevel.rawValue)
            """
        )
    }

    /// Opens a sizing record for this presentation. The record is written ~1.5s after
    /// the keyboard appears — late enough to include our own classification-driven
    /// resize and any system resize that follows it, which is exactly the window the
    /// shipping classifier stops watching.
    private func beginSizingRecord() {
        sizingRecordWrite?.cancel()
        sizingRecordIdentifier = KeyboardSizingLog.shared.nextIdentifier()
        presentationUptime = CACurrentMediaTime() - processStart
        layoutTrace.append("|")
        lastTracedHeight = -1 // Record the first pass even if a warm return has the same height.
        let write = DispatchWorkItem { [weak self] in self?.writeSizingRecord() }
        sizingRecordWrite = write
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: write)
    }

    private func writeSizingRecord() {
        guard sizingRecordWrite != nil else { return }
        sizingRecordWrite?.cancel()
        sizingRecordWrite = nil
        let mode: String
        switch keyboardPreferences.debugPinnedPresentation {
        case 1: mode = "pinned-banded"
        case 2: mode = "pinned-bandless"
        default: mode = "auto"
        }
        let presentationClass: String
        if KeyboardTheme.legacyPresentation {
            presentationClass = "legacy"
        } else if KeyboardTheme.debugFullZoneStrip {
            presentationClass = "full-zone-strip"
        } else {
            presentationClass = "banded"
        }
        // Heights seen after the first pass that matched the ask — a resize the
        // classifier never sees, because it stops at that pass.
        let settledIndex = layoutTrace.lastIndex { $0 == "|" } ?? 0
        let afterAppear = layoutTrace[settledIndex...].compactMap { Double($0.filter(\.isNumber)) }
        let ask = Double(preferredActiveKeyboardHeight)
        let firstSettle = afterAppear.firstIndex { abs($0 - ask) < 1 }
        let late = firstSettle.map { Array(afterAppear[($0 + 1)...]) } ?? []
        let screen = view.window?.screen.bounds.size ?? UIScreen.main.bounds.size
        KeyboardSizingLog.shared.append(
            KeyboardSizingLog.Entry(
                id: sizingRecordIdentifier,
                date: Date(),
                uptime: presentationUptime,
                presentation: presentationCount,
                pid: ProcessInfo.processInfo.processIdentifier,
                trace: layoutTrace,
                ask: ask,
                strip: Double(currentMetrics.suggestionHeight),
                settled: Double(view.bounds.height),
                mode: mode,
                presentationClass: presentationClass,
                screen: "\(Int(screen.width))x\(Int(screen.height))",
                systemVersion: UIDevice.current.systemVersion,
                dark: traitCollection.userInterfaceStyle == .dark,
                lateHeights: late,
                actualStrip: Double(suggestionBar.bounds.height)
            )
        )
        layoutTrace.removeAll()
    }

    /// One line per distinct height the system lays us out at, from process start
    /// to teardown — the unfiltered ground truth behind the classifier. Includes
    /// whether `viewWillAppear` has run, because passes before it are invisible to
    /// the classifier and that asymmetry is a race candidate.
    private func traceLayoutPass() {
        let height = view.bounds.height
        guard height != lastTracedHeight else { return }
        lastTracedHeight = height
        layoutTrace.append("\(Int(height))\(viewWillAppearWasCalled ? "" : "*")")
        if layoutTrace.count > 32 {
            layoutTrace.removeFirst(layoutTrace.count - 32)
        }
        lifecycleLog.notice("OBADH-GEOMETRY stripRequested=\(self.currentMetrics.suggestionHeight) stripActual=\(self.suggestionBar.bounds.height) stripY=\(self.suggestionBar.frame.minY) keysY=\(self.keyboardStack.convert(self.keyboardStack.bounds, to: self.view).minY)")
        lifecycleLog.notice(
            """
            OBADH-TRACE n\(self.presentationCount) t\(Int((CACurrentMediaTime() - self.processStart) * 1000)) \
            b\(Int(height)) ask\(Int(self.preferredActiveKeyboardHeight)) \
            con\(Int(self.keyboardHeightConstraint?.constant ?? -1))/\(self.keyboardHeightConstraint?.isActive == true ? "on" : "off") \
            iv\(Int(self.inputView?.bounds.height ?? -1)) win\(Int(self.view.window?.bounds.height ?? -1)) \
            wva\(self.viewWillAppearWasCalled ? 1 : 0) cls\(self.presentationClassified ? 1 : 0)
            """
        )
    }
    #endif

    #if DEBUG
    /// Times a main-thread entry point and logs anything over one frame budget. The
    /// keystroke profiler brackets handleKeyPress only, but the host calls BACK into
    /// the proxy callbacks after our insert, and that work is also main-thread. A
    /// 1.4s frame gap with a 1.1ms keystroke means the cost lives here.
    @discardableResult
    private func measureMain<T>(_ label: String, _ body: () -> T) -> T {
        let t0 = CACurrentMediaTime()
        let value = body()
        let ms = (CACurrentMediaTime() - t0) * 1000
        if ms > 8 {
            lifecycleLog.notice("OBADH-STALL \(label, privacy: .public) \(Int(ms), privacy: .public)ms")
        }
        return value
    }
    #endif

    // MARK: Legacy presentation detection

    /// iOS presents third-party keyboards in one of two containers — modern Liquid
    /// Glass or the legacy style for hosts that haven't adopted the current design —
    /// with no public API exposing which. The one observable difference is the
    /// presentation's transient sizing pass: before honoring our height, the system
    /// lays the view out at a presentation-specific intermediate. Those
    /// intermediates are class-quantized and disjoint (measured on every current
    /// width class, iOS 26.5): modern {294, 444, 452} vs legacy {260, 411, 419},
    /// separated by 33-34pt. Classification is nearest-anchor per screen height
    /// with a required margin; modern wins ties, unknown screens, and missing
    /// transients, so a wrong guess can only ever leave the shipped modern look.
    private static let presentationIntermediates: [CGFloat: (modern: CGFloat, legacy: CGFloat)] = [
        667: (294, 260),   // SE class (home button)
        852: (444, 411),   // iPhone 16 class
        874: (444, 411),   // iPhone 17 Pro class
        912: (452, 419),   // iPhone Air class
        932: (452, 419),   // Plus class
        956: (452, 419),   // Pro Max class
    ]

    private func recordPresentationTransient() {
        guard viewWillAppearWasCalled, !presentationClassified else { return }
        let height = view.bounds.height
        guard height > 0 else { return }
        let screenHeight = view.window?.screen.bounds.height ?? UIScreen.main.bounds.height
        if abs(height - preferredActiveKeyboardHeight) < 1 || presentationTransients.count > 8 {
            classifyPresentation(screenHeight: screenHeight)
            return
        }
        if height != screenHeight, presentationTransients.last != height {
            presentationTransients.append(height)
        }
    }

    private func classifyPresentation(screenHeight: CGFloat) {
        presentationClassified = true
        // Existing device captures showed modern framing in Messenger on iOS 27.
        // Keep the iOS 26 transient-height classifier off there: its anchors are
        // empirical, not an API contract. A matching 17pt host-margin regression
        // is independently reported on iOS 27 (FB24460699); extension bounds do
        // not reliably reveal it. Do not infer a missing band from a transient
        // root height or grow our strip to compensate. See KNOWN-ISSUES.md#ki-001.
        if #available(iOS 27.0, *) {
            return
        }
        guard let anchors = Self.presentationIntermediates[screenHeight],
              let intermediate = presentationTransients.last else {
            return
        }
        let legacyDistance = abs(intermediate - anchors.legacy)
        let modernDistance = abs(intermediate - anchors.modern)
        guard legacyDistance + 8 < modernDistance else { return }
        lifecycleLog.notice("OBADH-LIFECYCLE legacy presentation detected (intermediate \(intermediate, privacy: .public) on screen \(screenHeight, privacy: .public))")
        KeyboardTheme.legacyPresentation = true
        metricsCache = nil
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
        refreshKeyboard()
    }

    /// Read hints on appearance, host callbacks, and before user edits. Some hosts
    /// omit a callback when focus changes; the document ID is the final backstop.
    /// A transition abandons our ownership without writing to either field.
    @discardableResult
    private func synchronizeHostInputTraits(forceRead: Bool = false) -> Bool {
        let proxy = textDocumentProxy
        let identifier = KeyboardFieldTraits.documentIdentifier(for: proxy)
        let keyboardType = proxy.keyboardType ?? .default
        // Trait snapshots are refreshed by UIKit callbacks and appearances. On
        // the hot path only read identity/type, rather than making a dozen host
        // queries twice per letter. A silent focus/type change still invalidates.
        guard forceRead || hostDocumentIdentifier != identifier || hostKeyboardType != keyboardType else { return false }
        let next = KeyboardFieldPolicy(traits: KeyboardFieldTraits(proxy: proxy))
        let documentChanged = hostKeyboardType != nil && hostDocumentIdentifier != identifier
        hostKeyboardType = keyboardType
        let inputChanged = next.layout != fieldPolicy.layout
            || next.usesBanglaComposition != fieldPolicy.usesBanglaComposition
            || next.allowsCorrections != fieldPolicy.allowsCorrections
            || next.allowsSmileys != fieldPolicy.allowsSmileys
            || next.traits.content != fieldPolicy.traits.content
            || next.traits.kind != fieldPolicy.traits.kind
            || next.traits.isSecure != fieldPolicy.traits.isSecure
        let changed = next != fieldPolicy
        guard changed || hostDocumentIdentifier != identifier else { return false }
        #if DEBUG
        lifecycleLog.debug("OBADH-FIELD traits: \(String(describing: next.traits.kind), privacy: .public), case \(String(describing: next.traits.capitalization), privacy: .public), Return \(String(describing: next.traits.returnAction), privacy: .public)")
        #endif
        hostDocumentIdentifier = identifier
        fieldPolicy = next
        if documentChanged || inputChanged {
            keyboardTouchSurface.cancelTracking()
            backspaceRepeater.end()
            hideKeyPreview(animated: false)
            resetCompositionBookkeeping()
            syncSession()
            if documentChanged { voice.hostInputDidChange() }
            showsEmojiPanel = false
            isEmojiSearchActive = false
            emojiSearchQuery = ""
            closeMediaPanel()
            shifted = false
            capsLocked = false
            manualShiftOverride = nil
            keyboardMode = next.initialMode
        }
        applyThemeInterfaceStyle()
        suggestionBar.setMicButton(visible: voicePreferences.micButtonEnabled && next.allowsVoice, state: .idle)
        updateAutomaticCapitalization()
        if documentChanged || inputChanged {
            reloadKeyboardRows()
            keyboardStackHeightConstraint?.constant = keyRowsHeight(for: currentMetrics)
            view.setNeedsLayout()
        }
        lastAppearanceState = nil
        return documentChanged || inputChanged
    }

    private var layoutField: KeyboardFieldPolicy {
        isPanelSearchActive ? KeyboardFieldPolicy(traits: .init(kind: .ascii)) : fieldPolicy
    }

    private var returnPresentation: KeyboardReturnPresentation {
        if isPanelSearchActive { return .init(action: .search) }
        return .init(action: fieldPolicy.traits.returnAction,
                     isEnabled: !fieldPolicy.traits.automaticallyEnablesReturn
                        || composer.hasActiveInput || textDocumentProxy.hasText)
    }

    private func updateAutomaticCapitalization() {
        guard !isPanelSearchActive else { return }
        guard !shiftHeldForTyping else {
            shifted = true
            return
        }
        guard !fieldPolicy.usesBanglaComposition else {
            shifted = capsLocked || (manualShiftOverride ?? false)
            return
        }
        guard !capsLocked, manualShiftOverride == nil, fieldPolicy.needsCapitalizationContext else {
            shifted = capsLocked || (manualShiftOverride ?? fieldPolicy.shouldCapitalize(contextBefore: nil))
            return
        }
        let proxy = textDocumentProxy
        // An empty real editor may expose nil rather than an empty context.
        // Whole-document evidence distinguishes that from withheld nonempty text.
        let context = proxy.documentContextBeforeInput ?? (proxy.hasText ? nil : "")
        shifted = capsLocked || (manualShiftOverride
            ?? fieldPolicy.shouldCapitalize(contextBefore: context))
    }

    private func keyIsEnabled(_ key: KeyboardKey) -> Bool {
        if key == .spacer { return false }
        if isPanelSearchActive { return true }
        if key == .returnKey { return returnPresentation.isEnabled }
        if key == .emoji { return fieldPolicy.allowsEmoji }
        if fieldPolicy.layout.isNumeric {
            switch key {
            case .backspace, .globe, .hideKeyboard: return true
            case .symbol(let symbol):
                return (symbol.output.count == 1 && symbol.output.allSatisfy { "0123456789".contains($0) })
                    || (fieldPolicy.layout == .decimalPad && symbol.output == fieldPolicy.traits.decimalSeparator)
                    || (fieldPolicy.layout == .phonePad && symbol.output == "+")
            default: return false
            }
        }
        return true
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        guard !isUpdatingTextProxy, !isCursorDragging,
              !isSettlingCursorDragCallback() else { return }
        // The host is about to change the text out from under us (a send button
        // clearing the field, a paste, another edit). Drop composition bookkeeping;
        // whatever was marked is the host's now.
        resetCompositionBookkeeping()
        synchronizeHostInputTraits(forceRead: true)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard !isUpdatingTextProxy, !isCursorDragging,
              !isSettlingCursorDragCallback() else { return }
        #if DEBUG
        return measureMain("textDidChange") { textDidChangeBody() }
        #else
        textDidChangeBody()
        #endif
    }

    private func textDidChangeBody() {
        synchronizeHostInputTraits(forceRead: true)
        manualShiftOverride = nil
        updateAutomaticCapitalization()
        // The host changed the text: bring the session up to what is there now.
        syncSession()
        refreshKeyboard()
    }

    // Moving the insertion point — a tap, an arrow key, a selection — is a *selection*
    // change, not a *text* change, so it never reaches textWillChange/textDidChange.
    // Observing it lets us stop tracking the word being composed the moment the cursor
    // leaves it. Because the word is ordinary text (not a marked IME region), stopping
    // tracking is all that's needed: the word stays, and the cursor moves freely — there
    // is nothing to confirm and nothing to strand.
    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        // Hosts may deliver cursor callbacks after the proxy call returns. Keep
        // the drag alive until the finger lifts, then reconcile once.
        guard !isUpdatingTextProxy, !isCursorDragging,
              !isSettlingCursorDragCallback() else { return }
        keyboardTouchSurface.cancelTracking()
        backspaceRepeater.end()
        resetCompositionBookkeeping()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        guard !isUpdatingTextProxy, !isCursorDragging,
              !isSettlingCursorDragCallback() else { return }
        #if DEBUG
        return measureMain("selectionDidChange") { selectionDidChangeBody() }
        #else
        selectionDidChangeBody()
        #endif
    }

    private func selectionDidChangeBody() {
        // Backstop for hosts that deliver only one of the two callbacks; idempotent.
        resetCompositionBookkeeping()
        synchronizeHostInputTraits(forceRead: true)
        manualShiftOverride = nil
        updateAutomaticCapitalization()
        // The cursor moved: the session reads the text before it from now on.
        syncSession()
        refreshKeyboard()
    }

    /// Brings the engine session up to the text before the cursor, off the main
    /// thread, so the next ranking or next-word query after a cursor move or an
    /// edit starts warm. A field that gives no context syncs to the empty text.
    private func syncSession() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let engine = self.engine
        engineQueue.async { engine.sync(committed: before) }
    }

    private func configureRootView() {
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = true

        configureKeyboardBackground()

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: preferredActiveKeyboardHeight)
        heightConstraint.priority = UILayoutPriority.required - 1
        keyboardHeightConstraint = heightConstraint

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: KeyboardViewController, _) in
            guard !controller.isContentSuspended else { return }
            controller.view.backgroundColor = .clear
            controller.view.clipsToBounds = true
            controller.view.setNeedsUpdateConstraints()
            controller.applyLayoutMetricsIfNeeded(force: true)
            controller.refreshKeyboard()
        }
    }

    private func configureKeyboardBackground() {

        // A native-material backdrop covering the whole keyboard: it gives the
        // system keyboard's glassy look uniformly (so there's no visible
        // rectangle around the key area) and, being non-transparent, it is what
        // lets touches over the gaps between keys reach the extension at all —
        // the clear touch surface on top then resolves them.
        keyboardBackgroundView.isUserInteractionEnabled = false
        keyboardBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardBackgroundView)
        NSLayoutConstraint.activate([
            keyboardBackgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardBackgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardBackgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardBackgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        // iOS owns the band above our view. Begin on the matching native
        // material, then reveal artwork through our suggestion strip.
        let metrics = currentMetrics
        themeBackdrop.alignWithNativeSuggestionBand(
            height: metrics.suggestionHeight,
            keyFieldTop: metrics.suggestionHeight + metrics.keyboardInsets.top)
        themeBackdrop.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(themeBackdrop)
        NSLayoutConstraint.activate([
            themeBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            themeBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            themeBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            themeBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        themeBackdrop.display(preset: nil, photo: nil, palette: nil)
    }

    private func configureSuggestionBar() {
        suggestionBar.delegate = self
        view.addSubview(suggestionBar)

        let metrics = currentMetrics
        keyboardStack.axis = .vertical
        keyboardStack.alignment = .fill
        keyboardStack.distribution = .fill
        keyboardStack.spacing = metrics.rowSpacing
        keyboardStack.isUserInteractionEnabled = true
        keyboardStack.translatesAutoresizingMaskIntoConstraints = false

        // On iOS 26 the key rows live inside one Liquid Glass container so the
        // per-key glass effects merge in a single render pass (perf), and it sits
        // under the touch surface so hit-testing is unchanged. Below iOS 26 the
        // stack goes straight on `view` with the solid key fill. `keyLayoutAnchor`
        // is whichever view carries the key-area layout constraints.
        let keyLayoutAnchor: UIView
        if #available(iOS 26.0, *) {
            let containerEffect = UIGlassContainerEffect()
            containerEffect.spacing = 0
            let container = UIVisualEffectView(effect: containerEffect)
            container.isUserInteractionEnabled = true
            container.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(container)
            container.contentView.addSubview(keyboardStack)
            NSLayoutConstraint.activate([
                keyboardStack.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor),
                keyboardStack.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor),
                keyboardStack.topAnchor.constraint(equalTo: container.contentView.topAnchor),
                keyboardStack.bottomAnchor.constraint(equalTo: container.contentView.bottomAnchor)
            ])
            keyboardGlassContainer = container
            keyLayoutAnchor = container
        } else {
            view.addSubview(keyboardStack)
            keyLayoutAnchor = keyboardStack
        }

        keyboardTouchSurface.delegate = self
        keyboardTouchSurface.prepareForNewContacts = { [weak self] in
            guard let self else { return }
            if self.synchronizeHostInputTraits() { self.refreshKeyboard() }
        }
        view.addSubview(keyboardTouchSurface)
        // Above the surface, and deaf to touches, so the trail draws over the
        // keys without taking anything from them.
        view.addSubview(swipeTrail)
        keyPreviewCallout.alpha = 0
        keyPreviewCallout.isHidden = true
        view.addSubview(keyPreviewCallout)
        variantPopup.isHidden = true
        view.addSubview(variantPopup)

        let insets = metrics.keyboardInsets
        let leadingConstraint = keyLayoutAnchor.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let trailingConstraint = keyLayoutAnchor.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let topConstraint = keyLayoutAnchor.topAnchor.constraint(equalTo: suggestionBar.bottomAnchor, constant: insets.top)
        // UIKit can offer fullscreen/intermediate root heights even after
        // viewDidAppear. Keep the fixed key block at the bottom while it settles;
        // top anchoring moved the rows by the entire transient excess height.
        // iPhone's measured inset is relative to the safe area; iPad's is from
        // the screen edge. The requested root size and ribbon height stay fixed.
        let bottomConstraint = keyLayoutAnchor.bottomAnchor.constraint(
            equalTo: isPadIdiom ? view.bottomAnchor : view.safeAreaLayoutGuide.bottomAnchor,
            constant: -insets.bottom
        )
        bottomConstraint.priority = UILayoutPriority(999)
        let suggestionTopConstraint = suggestionBar.topAnchor.constraint(equalTo: view.topAnchor)
        if !isPadIdiom {
            suggestionTopConstraint.priority = .defaultLow
        }
        let heightConstraint = keyLayoutAnchor.heightAnchor.constraint(equalToConstant: keyRowsHeight(for: metrics))
        heightConstraint.priority = UILayoutPriority(999)
        // On iPad the bottom edge wins; the top constraint only takes up slack.
        if isPadIdiom {
            topConstraint.priority = UILayoutPriority(250)
        }
        keyboardStackLeadingConstraint = leadingConstraint
        keyboardStackTrailingConstraint = trailingConstraint
        keyboardStackTopConstraint = topConstraint
        keyboardStackBottomConstraint = bottomConstraint
        keyboardStackHeightConstraint = heightConstraint
        suggestionBar.applyMetrics(metrics)

        NSLayoutConstraint.activate([
            suggestionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            suggestionTopConstraint,

            leadingConstraint,
            trailingConstraint,
            topConstraint,
            bottomConstraint,
            heightConstraint,

            keyboardTouchSurface.leadingAnchor.constraint(equalTo: keyboardStack.leadingAnchor),
            keyboardTouchSurface.trailingAnchor.constraint(equalTo: keyboardStack.trailingAnchor),
            // Full-bleed so its near-invisible touch-routing tint is uniform (no
            // rectangle). It ignores touches above `keyAreaTop` (the suggestion
            // bar) and, below the bottom command row down to the view edge, the
            // resolver clamps low thumb taps to the last row.
            keyboardTouchSurface.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardTouchSurface.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            swipeTrail.leadingAnchor.constraint(equalTo: keyboardTouchSurface.leadingAnchor),
            swipeTrail.trailingAnchor.constraint(equalTo: keyboardTouchSurface.trailingAnchor),
            swipeTrail.topAnchor.constraint(equalTo: keyboardTouchSurface.topAnchor),
            swipeTrail.bottomAnchor.constraint(equalTo: keyboardTouchSurface.bottomAnchor)
        ])
    }

    private func configureEmojiPanel() {
        emojiPanelView.delegate = self
        emojiPanelView.configure(
            dataStore: emojiDataStore,
            recentEmojis: emojiRecentStore.load()
        )
        view.addSubview(emojiPanelView)

        let bottomToSafeArea = emojiPanelView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        let bottomToKeyboard = emojiPanelView.bottomAnchor.constraint(
            equalTo: keyboardStack.topAnchor,
            constant: -6
        )
        bottomToKeyboard.isActive = false
        emojiPanelBottomToSafeAreaConstraint = bottomToSafeArea
        emojiPanelBottomToKeyboardConstraint = bottomToKeyboard

        NSLayoutConstraint.activate([
            emojiPanelView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emojiPanelView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emojiPanelView.topAnchor.constraint(equalTo: view.topAnchor),
            bottomToSafeArea
        ])
    }

    private func reloadKeyboardRows() {
        guard !isContentSuspended else { return }
        let metrics = currentMetrics
        keyboardTouchSurface.cancelTracking()
        hideKeyPreview(animated: false)
        backspaceRepeater.end()
        keyButtons.removeAll(keepingCapacity: true)
        NSLayoutConstraint.deactivate(rowHeightConstraints)
        rowHeightConstraints.removeAll(keepingCapacity: true)
        keyboardStack.arrangedSubviews.forEach { view in
            keyboardStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let rows = KeyboardLayoutProvider.rows(
            for: keyboardMode,
            includesGlobeKey: needsInputModeSwitchKey,
            isPad: isPadIdiom,
            width: Double(layoutWidth),
            family: padFamily,
            landscape: isLandscapeLayout,
            margin: Double(metrics.keyboardInsets.left),
            gap: Double(metrics.keySpacing),
            field: layoutField
        )
        let returnStyle = returnPresentation
        for (rowIndex, row) in rows.enumerated() {
            let rowView = KeyboardRowView()
            rowView.translatesAutoresizingMaskIntoConstraints = false
            var rowButtons: [KeyboardKeyButton] = []
            rowButtons.reserveCapacity(row.keys.count)
            let heightOfRow = rowHeight(atIndex: rowIndex, metrics: metrics)

            for (keyIndex, key) in row.keys.enumerated() {
                let button = KeyboardKeyButton(
                    key: key, themePalette: themePalette,
                    keyOutlines: themeAppearance.keyOutlines,
                    keyTransparency: themeAppearance.keyTransparency,
                    keyBorderStrength: themeAppearance.keyBorderStrength)
                button.secondarySymbol = KeyboardFieldLayout.secondary(for: key, field: layoutField)
                button.onAccessibilityActivate = { [weak self] in
                    guard let self else { return }
                    self.keyboardTouchSurface.cancelTracking()
                    self.handleKeyTouchDown(key)
                    self.handleKeyRelease(key)
                    self.handleKeyPress(key)
                }
                // Only the letters page carries flick-down glyphs, and only on the
                // families where native shows them: the extended layout has a real
                // number row, so its letters are bare exactly like native's.
                // The 13-inch has a real number row, so native leaves its letters
                // BARE — measured 0 flick ink on both extended references, against
                // our 7.5pt. The comment here has always said so; the condition
                // never checked the family.
                button.showsSecondaryLabel = isPadIdiom
                    && keyboardMode == .letters
                    && padFamily != .extended
                // Lets a short row size its type to itself. Only the 13-inch
                // number row is short; everywhere else this equals minimumKeyHeight.
                button.rowHeight = heightOfRow
                button.glyphAlignment = padGlyphAlignment(
                    for: key, at: keyIndex, of: row.keys.count
                )
                button.updateAppearance(
                    shifted: shifted,
                    traitCollection: traitCollection,
                    metrics: metrics,
                    showsSpaceIntro: showsSpaceLanguageIntro && !isPanelSearchActive && fieldPolicy.usesBanglaComposition,
                    spaceCaption: spaceCaption,
                    capsLocked: capsLocked,
                    returnPresentation: returnStyle
                )
                rowButtons.append(button)
                keyButtons.append(button)
            }

            rowView.configure(row: row, buttons: rowButtons, metrics: metrics)
            keyboardStack.addArrangedSubview(rowView)
            let heightConstraint = rowView.heightAnchor.constraint(equalToConstant: heightOfRow)
            heightConstraint.priority = UILayoutPriority(999)
            heightConstraint.isActive = true
            rowHeightConstraints.append(heightConstraint)
        }
        keyboardStack.setNeedsLayout()
        keyboardTouchSurface.keyRows = []
        // Buttons were rebuilt, so force the next appearance pass to restyle them.
        renderedThemePalette = themePalette
        renderedKeyOutlines = themeAppearance.keyOutlines
        lastAppearanceState = nil
    }

    private func refreshKeyboard() {
        guard !isContentSuspended else { return }
        synchronizeHostInputTraits()
        feedbackController.secureEntry = fieldPolicy.traits.isSecure
        let scheme = currentThemeScheme
        if themePalette != nil, themePaletteScheme != scheme {
            let preset = KeyboardThemeCatalog.preset(themeAppearance.themeID)
            let updated = preset.map { KeyboardThemePalette(preset: $0, scheme: scheme) }
                ?? (themePhoto != nil ? .photo(for: scheme) : nil)
            themePaletteScheme = scheme
            if updated != themePalette {
                themePalette = updated
                themeBackdrop.display(preset: preset, photo: themePhoto, palette: updated)
                suggestionBar.themePalette = updated
                reloadKeyboardRows()
            }
        }
        updateAutomaticCapitalization()
        let metrics = currentMetrics
        updateKeyboardHeightConstraintIfReady()
        view.backgroundColor = .clear
        // The native material follows the host's actual appearance, not the
        // preset artwork's original light/dark treatment.
        let materialStyle: UIUserInterfaceStyle
        if themePalette == nil {
            materialStyle = .unspecified
        } else {
            switch fieldPolicy.traits.appearance {
            case .light: materialStyle = .light
            case .dark: materialStyle = .dark
            case .automatic:
                materialStyle = view.window?.traitCollection.userInterfaceStyle ?? .light
            }
        }
        if suggestionBar.overrideUserInterfaceStyle != materialStyle {
            suggestionBar.overrideUserInterfaceStyle = materialStyle
        }
        if keyboardBackgroundView.overrideUserInterfaceStyle != materialStyle {
            keyboardBackgroundView.overrideUserInterfaceStyle = materialStyle
        }
        suggestionBar.isHidden = showsAuxiliaryPanel
        themeBackdrop.isHidden = showsAuxiliaryPanel || themePalette == nil
        keyboardStack.isHidden = showsAuxiliaryPanel && !isPanelSearchActive
        keyboardGlassContainer?.isHidden = keyboardStack.isHidden
        keyboardTouchSurface.isHidden = keyboardStack.isHidden
        emojiPanelView.isHidden = !showsEmojiPanel
        emojiPanelView.setSearchActive(isEmojiSearchActive)
        emojiPanelBottomToSafeAreaConstraint?.isActive = !isEmojiSearchActive
        emojiPanelBottomToKeyboardConstraint?.isActive = isEmojiSearchActive
        emojiPanelView.setMediaEntryVisible(mediaEntryAvailable)
        if let mediaPanelView {
            mediaPanelView.isHidden = !showsMediaPanel
            mediaPanelView.setSearchActive(isMediaSearchActive, keepingQuery: !mediaSearchQuery.isEmpty)
            // Deactivate before activating: both at once cannot be satisfied.
            if isMediaSearchActive {
                mediaPanelBottomToSafeAreaConstraint?.isActive = false
                mediaPanelBottomToKeyboardConstraint?.isActive = true
            } else {
                mediaPanelBottomToKeyboardConstraint?.isActive = false
                mediaPanelBottomToSafeAreaConstraint?.isActive = true
            }
        }
        keyboardStackTopConstraint?.constant = keyboardTopConstant(for: metrics)
        updateKeyAppearanceIfNeeded(metrics: metrics)
        // The field, the page or the preference may have changed since the
        // keys were last laid out. The distance itself only changes with the
        // layout, so an ordinary key press costs a few comparisons here.
        if !swipeTypingAllowed {
            keyboardTouchSurface.swipeStartDistance = nil
        } else if keyboardTouchSurface.swipeStartDistance == nil {
            keyboardTouchSurface.swipeStartDistance = swipeStartDistance(for: keyboardTouchSurface.keyRows)
        }
        refreshSuggestions()
    }

    private struct KeyboardAppearanceState: Equatable {
        let shifted: Bool
        let capsLocked: Bool
        let mode: KeyboardMode
        let showsSpaceIntro: Bool
        let spaceCaption: String
        let style: UIUserInterfaceStyle
        let minimumKeyHeight: CGFloat
        let returnPresentation: KeyboardReturnPresentation
    }

    private var lastAppearanceState: KeyboardAppearanceState?

    /// Restyling all ~30 keys runs on every keypress via `refreshKeyboard`, yet a
    /// plain character press changes nothing visible. Skip the loop unless the
    /// state that actually drives key appearance changed.
    private func updateKeyAppearanceIfNeeded(metrics: KeyboardMetrics) {
        let state = KeyboardAppearanceState(
            shifted: shifted,
            capsLocked: capsLocked,
            mode: keyboardMode,
            showsSpaceIntro: showsSpaceLanguageIntro && !isPanelSearchActive && fieldPolicy.usesBanglaComposition,
            spaceCaption: spaceCaption,
            style: traitCollection.userInterfaceStyle,
            minimumKeyHeight: metrics.minimumKeyHeight,
            returnPresentation: returnPresentation
        )
        guard state != lastAppearanceState else { return }
        lastAppearanceState = state

        for button in keyButtons {
            button.updateAppearance(
                shifted: state.shifted,
                traitCollection: traitCollection,
                metrics: metrics,
                showsSpaceIntro: state.showsSpaceIntro,
                spaceCaption: state.spaceCaption,
                capsLocked: state.capsLocked,
                returnPresentation: state.returnPresentation
            )
        }
    }

    /// Enqueues a suggestion query, cancelling whichever one it supersedes. Only for
    /// work whose result the next keystroke invalidates — never for learning or
    /// persistence, which must always complete.
    private final func scheduleSuggestionQuery(_ body: @escaping @Sendable () -> Void) {
        pendingSuggestionWork?.cancel()
        let work = DispatchWorkItem(block: body)
        pendingSuggestionWork = work
        engineQueue.async(execute: work)
    }

    private func refreshSuggestions() {
        guard !isContentSuspended else { return }
        #if DEBUG
        measureMain("refreshSuggestions") { refreshSuggestionsBody() }
        #else
        refreshSuggestionsBody()
        #endif
    }

    private func refreshSuggestionsBody() {
        suggestionGeneration &+= 1
        let generation = suggestionGeneration
        #if DEBUG
        let timingOrigin = TypingTiming.shared.captureOrigin()
        var timingAsync = false
        TypingTiming.shared.record("suggestion_generation_start", generation: generation)
        defer {
            TypingTiming.shared.record("suggestion_sync_end", generation: generation)
            if !timingAsync { TypingTiming.shared.record("suggestion_generation_end", generation: generation, detail: "synchronous") }
        }
        #endif
        let engine = self.engine
        activeCursorWord = nil

        guard (fieldPolicy.allowsSuggestions || (fieldPolicy.allowsSmileys && composer.isSmileyInput)),
              !isPanelSearchActive else {
            pendingSuggestionWork?.cancel()
            pendingSuggestionWork = nil
            suggestionBar.update(suggestions: [])
            return
        }

        if let commit = swipeCommit, !composer.hasActiveInput {
            // Right after a swipe the bar holds the gesture's other readings.
            if commit.isIntact(contextBefore: textDocumentProxy.documentContextBeforeInput) {
                pendingSuggestionWork?.cancel()
                pendingSuggestionWork = nil
                suggestionBar.update(suggestions: commit.alternatives.prefix(suggestionSlotCount).map {
                    KeyboardSuggestion(text: $0, source: .autocorrect)
                })
                return
            }
            swipeCommit = nil
        }

        if composer.hasActiveInput {
            // The literal is already known synchronously; show it at once (not
            // yet quoted: whether it is a lexicon word is unknown until the
            // ranking below), then fill in the ranked candidates off the main
            // thread so the engine never blocks typing.
            deterministicIsOOV = false
            updateCompositionSuggestionBar()
            guard fieldPolicy.allowsCorrections, !composer.isSmileyInput, !composer.isLiteralInput,
                  engine.parts.lexicon, composer.romanBuffer.contains(where: { $0.isASCII && $0.isLetter }) else {
                // A token without letters (digits, ৳) has no corrections to ask
                // for; without a model the literal is all there is.
                pendingSuggestionWork?.cancel()
                pendingSuggestionWork = nil
                return
            }
            let keys = composer.romanBuffer
            let committed = wordContextBefore
            let composerGeneration = composer.generation
            let gateLimit = composer.autocorrectFetchLimit
            let autoInsert = keyboardPreferences.autoInsertTopCorrection
            let literal = composer.preview
            #if DEBUG
            timingAsync = true
            #endif
            scheduleSuggestionQuery { [weak self] in
                // One ranking supplies the bar (the learned order) and the
                // generator's own list, which the auto-insert gate and the exact
                // loanword default read.
                let ranking = engine.rank(committed: committed, keys: keys, gateLimit: gateLimit)
                // The literal's frequency drives both the native-style "keep my
                // spelling" quote (0 = not a word) and the gate's ratio rule.
                let baselineFrequency = literal.isEmpty ? 0 : engine.frequency(of: literal)
                let literalProtected = engine.isProtected(literal)
                let top = ranking.gate.first { $0.text != literal }
                let topProtected = top.map { engine.isProtected($0.text) } ?? false
                Task { @MainActor in
                    #if DEBUG
                    var timingApplied = false
                    defer { TypingTiming.shared.finishSuggestion(origin: timingOrigin, generation: generation, applied: timingApplied) }
                    #endif
                    guard let self, self.suggestionGeneration == generation,
                          self.composer.generation == composerGeneration else { return }
                    self.deterministicIsOOV = !literal.isEmpty && baselineFrequency == 0
                    self.composer.mergeRankedCandidates(ranking.displayTexts, generation: composerGeneration)
                    self.composer.resolveAutocorrectTarget(
                        autoInsertEnabled: autoInsert,
                        baselineFrequency: baselineFrequency,
                        gate: ranking.gate,
                        literalProtected: literalProtected,
                        topProtected: topProtected
                    )
                    self.updateCompositionSuggestionBar()
                    #if DEBUG
                    timingApplied = true
                    #endif
                }
            }
            return
        }

        let contextBeforeInput = textDocumentProxy.documentContextBeforeInput ?? ""
        guard contextBeforeInput.contains(where: { !$0.isWhitespace }) else {
            suggestionBar.update(suggestions: [], emojis: carriedEmojis)
            return
        }

        // Cursor sitting inside an already-committed word (a word character immediately
        // precedes it): offer corrections for that word, not next-word suggestions.
        let contextAfterInput = textDocumentProxy.documentContextAfterInput ?? ""
        if let cursorWord = CursorWordDetector.wordAtCursor(before: contextBeforeInput, after: contextAfterInput) {
            guard fieldPolicy.allowsCursorCorrections else {
                suggestionBar.update(suggestions: [], emojis: carriedEmojis)
                return
            }
            activeCursorWord = cursorWord
            let slots = suggestionSlotCount
            #if DEBUG
            timingAsync = true
            #endif
            scheduleSuggestionQuery { [weak self] in
                let alternatives = engine
                    .alternatives(for: cursorWord.word, limit: slots + 1)
                    .filter { !$0.isEmpty && $0 != cursorWord.word }
                    .prefix(slots)
                    .map { KeyboardSuggestion(text: $0, source: .autocorrect) }
                Task { @MainActor in
                    #if DEBUG
                    var timingApplied = false
                    defer { TypingTiming.shared.finishSuggestion(origin: timingOrigin, generation: generation, applied: timingApplied) }
                    #endif
                    guard let self, self.suggestionGeneration == generation else { return }
                    self.suggestionBar.update(suggestions: alternatives, emojis: self.carriedEmojis)
                    #if DEBUG
                    timingApplied = true
                    #endif
                }
            }
            return
        }

        // Next words after the text before the cursor, wherever the cursor is:
        // the session reads that text, not where typing stopped.
        let slots = suggestionSlotCount
        #if DEBUG
        timingAsync = true
        #endif
        scheduleSuggestionQuery { [weak self] in
            var seen = Set<String>()
            let words = engine.nextWords(committed: contextBeforeInput, limit: slots)
                .map(\.text)
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .prefix(slots)
                .map { KeyboardSuggestion(text: $0, source: .autosuggest) }
            Task { @MainActor in
                #if DEBUG
                var timingApplied = false
                defer { TypingTiming.shared.finishSuggestion(origin: timingOrigin, generation: generation, applied: timingApplied) }
                #endif
                guard let self, self.suggestionGeneration == generation else { return }
                self.suggestionBar.update(suggestions: Array(words), emojis: self.carriedEmojis)
                #if DEBUG
                timingApplied = true
                #endif
            }
        }
    }

    /// Native shows the language name on the space bar for 0.75 s, fades it over
    /// 0.25 s, and removes it at once when any key is touched (UIKitCore 26.5).
    private static let spaceIntroVisibleDuration: TimeInterval = 0.75
    private static let spaceIntroFadeDuration: TimeInterval = 0.25

    private func showSpaceLanguageIntro() {
        spaceLanguageIntroDismissal?.cancel()
        showsSpaceLanguageIntro = true
        refreshKeyboard()

        let dismissal = DispatchWorkItem { [weak self] in
            self?.hideSpaceLanguageIntro(animated: true)
        }
        spaceLanguageIntroDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.spaceIntroVisibleDuration, execute: dismissal)
    }

    private func hideSpaceLanguageIntro(animated: Bool) {
        spaceLanguageIntroDismissal?.cancel()
        spaceLanguageIntroDismissal = nil
        guard showsSpaceLanguageIntro else { return }
        showsSpaceLanguageIntro = false
        for button in keyButtons where button.key == .space {
            let update = {
                button.updateAppearance(
                    shifted: self.shifted,
                    traitCollection: self.traitCollection,
                    metrics: self.currentMetrics,
                    showsSpaceIntro: false,
                    spaceCaption: self.spaceCaption,
                    capsLocked: self.capsLocked,
                    returnPresentation: self.returnPresentation
                )
            }
            if animated {
                UIView.transition(
                    with: button,
                    duration: Self.spaceIntroFadeDuration,
                    options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                    animations: update
                )
            } else {
                update()
            }
        }
    }

    private func handleKeyTouchDown(_ key: KeyboardKey) {
        guard keyIsEnabled(key) else { return }
        if isPanelSearchActive, key == .backspace {
            beginEmojiSearchBackspacePress()
            return
        }

        if key == .backspace {
            beginBackspacePress()
        } else {
            feedbackController.keyTouched(key)
        }
        if key == .shift, !isPanelSearchActive, !shifted, !capsLocked {
            shifted = true
            manualShiftOverride = true
            shiftEngagedAtTouchDown = true
            refreshKeyboard()
        }
    }

    private func handleKeyRelease(_ key: KeyboardKey) {
        if key == .backspace {
            endBackspacePress()
        }
    }

    private func handleKeyPress(_ key: KeyboardKey) {
        #if DEBUG
        TypingTiming.shared.record("commit_handler_start")
        defer { TypingTiming.shared.record("commit_handler_end") }
        KeystrokeProfile.shared.beginKeystroke()
        defer { KeystrokeProfile.shared.endKeystroke() }
        #endif
        if synchronizeHostInputTraits() {
            refreshKeyboard()
            return // A queued contact belonged to the previous field/layout.
        }
        guard keyIsEnabled(key) else { return }
        // Only two Shift taps in a row make Caps Lock.
        if key != .shift {
            lastShiftTapAt = nil
            shiftEngagedAtTouchDown = false
        }
        // Deferred so it also runs after the early returns below (an apostrophe
        // can start a smiley and return early).
        let pageToLeave = pageReturnsToLetters(after: key)
        defer { if pageToLeave { returnToLetters() } }
        switch key {
        case .character, .symbol: typedSincePageSwitch = true
        default: break
        }
        voice.finishBeforeTyping()
        if isPanelSearchActive {
            if key == .backspace {
                endBackspacePress()
                return
            }
            handleEmojiSearchKeyPress(key)
            refreshKeyboard()
            return
        }

        switch key {
        case .character, .symbol, .space, .returnKey, .tab:
            commitUndo = nil
            if let commit = swipeCommit {
                swipeCommit = nil
                if settleSwipeSpace(of: commit, before: key) {
                    refreshKeyboard()
                    return
                }
            }
        default: break
        }

        switch key {
        case let .character(value):
            // The next letter starts a new word, so the previous word's emoji stop
            // being relevant — from here the composing path supplies its own.
            carriedEmojis = []
            let output = shifted ? value.uppercased() : value
            prepareComposerInput(for: output)
            if composer.canAppendSmiley(output) {
                composer.append(output)
                shifted = capsLocked
                manualShiftOverride = nil
                refreshCompositionPreview()
                break
            }
            if composer.hasActiveInput && (composer.isSmileyInput || composer.isLiteralInput) {
                // A letter ends a smiley as typed and starts a word of its own.
                _ = commitActiveInputIfNeeded()
                prepareComposerInput(for: output)
            }
            if !fieldPolicy.usesBanglaComposition {
                performTextUpdate {
                    textDocumentProxy.insertText(output)
                    #if DEBUG
                    TypingTiming.shared.record("insert_return")
                    #endif
                }
                manualShiftOverride = nil
                shifted = capsLocked
                break
            }
            #if DEBUG
            KeystrokeProfile.shared.measureEngine { composer.append(shifted ? value.uppercased() : value) }
            #else
            composer.append(shifted ? value.uppercased() : value)
            #endif
            shifted = capsLocked
            manualShiftOverride = nil
            refreshCompositionPreview()
        case let .symbol(symbol):
            prepareComposerInput(for: symbol.output)
            if symbol.role == .literal, composer.canAppendSmiley(symbol.output) {
                // As typed: a Bangla digit stays a Bangla digit (`<৩`).
                composer.append(symbol.output)
                refreshCompositionPreview()
                previousKeyWasSpace = false
                refreshKeyboard()
                return
            }
            // A symbol that is part of Bangla's roman orthography joins the word
            // being composed rather than ending it. Today that is only the colon,
            // which is how bisarga is typed: `du` `:` `kho` is দুঃখ.
            //
            // Without this bisarga is simply unreachable. `insertLiteralSymbol`
            // commits the composition first, so the engine only ever saw `du` and
            // then a separate `:` — it never got `du:kho` as one token, and no
            // sequence of keys on this keyboard could produce ঃ.
            if symbol.role == .literal,
               Self.compositionJoiningSymbols.contains(symbol.output),
               composer.hasActiveInput, !composer.isSmileyInput, !composer.isLiteralInput {
                composer.append(symbol.output)
                refreshCompositionPreview()
                return
            }
            switch symbol.role {
            case .sentenceTerminator:
                insertSentenceTerminator(symbol.output)
            case .literal:
                insertLiteralSymbol(symbol.output)
            }
        case .space:
            handleSpaceKey()
        case .returnKey:
            #if DEBUG
            lifecycleLog.notice("OBADH-FIELD Return activated: \(String(describing: self.fieldPolicy.traits.returnAction), privacy: .public)")
            #endif
            // Use the public Return input separately from any word replacement.
            // Hosts decide newline/submission behavior; UIKit's single-line
            // divergence on iOS 26.5 is tracked by KI-005 and a real UI test.
            _ = commitActiveInputIfNeeded()
            performTextUpdate {
                textDocumentProxy.insertText("\n")
                #if DEBUG
                TypingTiming.shared.record("insert_return")
                #endif
            }
        case .backspace:
            backspaceRepeater.end()
        case .shift:
            let now = CACurrentMediaTime()
            let engagedAtTouchDown = shiftEngagedAtTouchDown
            shiftEngagedAtTouchDown = false
            if capsLocked {
                // A tap releases Caps Lock.
                capsLocked = false
                shifted = false
                manualShiftOverride = false
                lastShiftTapAt = nil
            } else if let lastShiftTapAt, now - lastShiftTapAt <= Self.shiftDoubleTapWindow {
                // Second tap within the window: Caps Lock, as native iPhone does.
                capsLocked = true
                shifted = true
                manualShiftOverride = true
                self.lastShiftTapAt = nil
            } else {
                // Shift already came on at touch-down; a tap otherwise toggles.
                shifted = engagedAtTouchDown ? true : !shifted
                manualShiftOverride = shifted
                lastShiftTapAt = now
            }
        case let .modeSwitch(value):
            switch value {
            case "123", ".?123":
                keyboardMode = .numbers
            case "#+=":
                keyboardMode = .symbols
            default:
                keyboardMode = .letters
            }
            // Caps Lock survives page switches, as native's does.
            shifted = capsLocked
            manualShiftOverride = nil
            typedSincePageSwitch = false
            reloadKeyboardRows()
        case .emoji:
            showEmojiPanel()
        case .globe:
            keyboardTouchSurface.cancelTracking()
            advanceToNextInputMode()
        case .tab:
            _ = commitActiveInputIfNeeded()
            performTextUpdate {
                textDocumentProxy.insertText("\t")
                #if DEBUG
                TypingTiming.shared.record("insert_return")
                #endif
            }
        case .capsLock:
            capsLocked.toggle()
            shifted = capsLocked
            manualShiftOverride = capsLocked ? true : nil
        case .hideKeyboard:
            // Native ignores the dismiss key within 0.5 s of the previous key lift,
            // so a fast typist cannot hide the keyboard by grazing it.
            guard CACurrentMediaTime() - lastKeyPressTime >= Self.dismissGuardInterval else { break }
            keyboardTouchSurface.cancelTracking()
            dismissKeyboard()
        case .spacer:
            break
        }
        previousKeyWasSpace = key == .space
        lastKeyPressTime = CACurrentMediaTime()
        refreshKeyboard()
    }

    private func returnToLetters() {
        guard keyboardMode != .letters else { return }
        keyboardMode = .letters
        shifted = capsLocked
        manualShiftOverride = nil
        reloadKeyboardRows()
        refreshKeyboard()
    }

    /// Native returns from the 123 and #+= pages to letters after space or
    /// return once something was typed there, and at once after an apostrophe,
    /// but never in a field that starts on the numbers page.
    private func pageReturnsToLetters(after key: KeyboardKey) -> Bool {
        guard keyboardMode != .letters, fieldPolicy.initialMode == .letters else { return false }
        switch key {
        case .space, .returnKey: return typedSincePageSwitch
        case let .symbol(symbol): return symbol.output == "'" || symbol.output == "\u{2019}"
        default: return false
        }
    }

    private func showEmojiPanel() {
        // A second finger may already have released on the letter surface.
        // Switching away invalidates those queued contacts immediately, before
        // UIKit's eventual cancellation/disappearance callbacks.
        keyboardTouchSurface.cancelTracking()
        if composer.hasActiveInput {
            _ = commitActiveInputIfNeeded()
        }
        closeMediaPanel()
        showsEmojiPanel = true
        isEmojiSearchActive = false
        emojiSearchQuery = ""
        emojiPanelView.configure(
            dataStore: emojiDataStore,
            recentEmojis: emojiRecentStore.load()
        )
    }

    private func hideEmojiPanel() {
        showsEmojiPanel = false
        isEmojiSearchActive = false
        emojiSearchQuery = ""
        emojiPanelView.setSearchQuery("")
        emojiPanelView.setSearchActive(false)
        keyboardMode = fieldPolicy.initialMode
        shifted = false
        reloadKeyboardRows()
    }

    private func enterEmojiSearch() {
        guard showsEmojiPanel else { return }
        isEmojiSearchActive = true
        emojiSearchQuery = ""
        emojiSearchLanguage = keyboardPreferences.defaultEmojiSearchLanguage
        shifted = false
        keyboardMode = .letters
        emojiPanelView.setSearchActive(true)
        syncEmojiSearchQuery()
        reloadKeyboardRows()
        // Search needs a taller keyboard than browsing does — it draws the whole
        // alphabetic keyboard below the results — and nothing here was asking for
        // it. The panel kept the browsing height, the keyboard took what it needed
        // from the bottom, and the results grid was left with 63..63: zero points.
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    private func exitEmojiSearch() {
        isEmojiSearchActive = false
        emojiSearchQuery = ""
        emojiPanelView.setSearchQuery("")
        emojiPanelView.setSearchActive(false)
        keyboardMode = .letters
        shifted = false
        reloadKeyboardRows()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    // MARK: - GIFs and stickers

    /// The entry point appears only when a KLIPY key was built in (or DEBUG
    /// fixtures are on), and never in a secure field.
    private var mediaEntryAvailable: Bool {
        guard !fieldPolicy.traits.isSecure, fieldPolicy.allowsEmoji else { return false }
        return makeMediaEnvironment().isConfigured
    }

    private func makeMediaEnvironment() -> MediaEnvironment {
        if let mediaEnvironmentOverride { return mediaEnvironmentOverride }
        let appKey = MediaPreferences.appKey(in: Bundle(for: KeyboardViewController.self))
        let preferences = MediaPreferences()
        let version = Bundle(for: KeyboardViewController.self)
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return MediaEnvironment(
            isConfigured: !appKey.isEmpty,
            hasFullAccess: { [weak self] in self?.hasFullAccess ?? false },
            isEnabled: { preferences.onlineMediaEnabled },
            enable: { preferences.onlineMediaEnabled = true },
            makeClient: { [weak self] in
                guard let self, !appKey.isEmpty else { return nil }
                let transport = self.mediaTransport ?? URLSessionMediaTransport()
                self.mediaTransport = transport
                return KlipyClient(appKey: appKey, customerID: preferences.customerID,
                                   version: version, transport: transport)
            },
            pasteboard: SystemMediaPasteboard(),
            recents: MediaRecentStore())
    }

    private func ensureMediaPanel() -> MediaPanelView {
        if let mediaPanelView { return mediaPanelView }
        let panel = MediaPanelView()
        panel.delegate = self
        view.addSubview(panel)
        let bottomToSafeArea = panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        let bottomToKeyboard = panel.bottomAnchor.constraint(equalTo: keyboardStack.topAnchor, constant: -6)
        mediaPanelBottomToSafeAreaConstraint = bottomToSafeArea
        mediaPanelBottomToKeyboardConstraint = bottomToKeyboard
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            bottomToSafeArea
        ])
        mediaPanelView = panel
        return panel
    }

    private func showMediaPanel() {
        let environment = makeMediaEnvironment()
        guard environment.isConfigured else { return }
        keyboardTouchSurface.cancelTracking()
        if composer.hasActiveInput {
            _ = commitActiveInputIfNeeded()
        }
        showsEmojiPanel = false
        isEmojiSearchActive = false
        emojiSearchQuery = ""
        emojiPanelView.setSearchQuery("")
        emojiPanelView.setSearchActive(false)
        showsMediaPanel = true
        isMediaSearchActive = false
        mediaSearchQuery = ""
        ensureMediaPanel().open(environment: environment)
        memoryProbe.record("media panel opened")
    }

    /// Hides the picker and releases everything it loaded.
    private func closeMediaPanel() {
        guard showsMediaPanel || isMediaSearchActive else { return }
        showsMediaPanel = false
        isMediaSearchActive = false
        mediaSearchQuery = ""
        mediaPanelView?.close()
        memoryProbe.record("media panel closed")
    }

    private func hideMediaPanel() {
        closeMediaPanel()
        keyboardMode = fieldPolicy.initialMode
        shifted = false
        reloadKeyboardRows()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    /// Content shedding: the view itself goes too.
    private func discardMediaPanel() {
        closeMediaPanel()
        mediaPanelView?.removeFromSuperview()
        mediaPanelView = nil
        mediaPanelBottomToSafeAreaConstraint = nil
        mediaPanelBottomToKeyboardConstraint = nil
        mediaTransport?.invalidate()
        mediaTransport = nil
    }

    private func enterMediaSearch() {
        guard showsMediaPanel, mediaPanelView?.canSearch == true else { return }
        isMediaSearchActive = true
        // A collapsed search is picked up where it was left.
        if mediaSearchQuery.isEmpty { mediaSearchLanguage = keyboardPreferences.defaultEmojiSearchLanguage }
        shifted = false
        keyboardMode = .letters
        mediaPanelView?.setSearchActive(true)
        syncMediaSearchQuery()
        reloadKeyboardRows()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    private func collapseMediaSearch() {
        isMediaSearchActive = false
        mediaPanelView?.setSearchActive(false, keepingQuery: true)
        keyboardMode = .letters
        shifted = false
        reloadKeyboardRows()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    private func exitMediaSearch() {
        isMediaSearchActive = false
        mediaSearchQuery = ""
        mediaPanelView?.setSearchActive(false)
        keyboardMode = .letters
        shifted = false
        reloadKeyboardRows()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
    }

    /// The search words are the only typed text that is ever sent anywhere.
    /// In Bangla mode the roman typing is transliterated first.
    private func syncMediaSearchQuery() {
        let query = mediaSearchLanguage == .bangla ? engine.transliterate(mediaSearchQuery) : mediaSearchQuery
        mediaPanelView?.setSearchQuery(query, language: mediaSearchLanguage)
    }

    private func handleEmojiSearchKeyPress(_ key: KeyboardKey) {
        switch key {
        case let .character(value):
            panelSearchQuery.append(shifted ? value.uppercased() : value)
            shifted = false
            syncPanelSearchQuery()
        case let .symbol(symbol):
            panelSearchQuery.append(symbol.output)
            syncPanelSearchQuery()
        case .space:
            if panelSearchQuery.last?.isWhitespace != true {
                panelSearchQuery.append(" ")
                syncPanelSearchQuery()
            }
        case .returnKey where isMediaSearchActive && !mediaSearchQuery.isEmpty:
            // Search: put the keys away and show the results in the full grid.
            collapseMediaSearch()
        case .returnKey, .emoji, .globe, .hideKeyboard:
            exitPanelSearch()
        case .tab, .capsLock, .spacer:
            break
        case .backspace:
            if panelSearchQuery.isEmpty {
                exitPanelSearch()
            } else {
                panelSearchQuery.removeLast()
                syncPanelSearchQuery()
            }
        case .shift:
            shifted.toggle()
        case let .modeSwitch(value):
            switch value {
            case "123", ".?123":
                keyboardMode = .numbers
            case "#+=":
                keyboardMode = .symbols
            default:
                keyboardMode = .letters
            }
            shifted = false
            reloadKeyboardRows()
        }
    }

    /// The text of whichever search field is taking the typing.
    private var panelSearchQuery: String {
        get { isMediaSearchActive ? mediaSearchQuery : emojiSearchQuery }
        set { if isMediaSearchActive { mediaSearchQuery = newValue } else { emojiSearchQuery = newValue } }
    }

    private func syncPanelSearchQuery() {
        isMediaSearchActive ? syncMediaSearchQuery() : syncEmojiSearchQuery()
    }

    private func exitPanelSearch() {
        isMediaSearchActive ? exitMediaSearch() : exitEmojiSearch()
    }

    private func syncEmojiSearchQuery() {
        // In Bangla mode the typed roman is transliterated into the Bangla query
        // shown in the field and searched against the Bangla index.
        let query = emojiSearchLanguage == .bangla
            ? engine.transliterate(emojiSearchQuery)
            : emojiSearchQuery
        emojiPanelView.setSearchQuery(query, language: emojiSearchLanguage)
    }

    private func beginEmojiSearchBackspacePress() {
        guard !backspaceRepeater.isActive else { return }

        guard performEmojiSearchBackspace() else { return }
        feedbackController.keyTouched(.backspace)
        #if DEBUG
        let timingOrigin = TypingTiming.shared.currentOrigin
        #endif
        backspaceRepeater.begin { [weak self] _ in
            guard let self else { return }
            #if DEBUG
            let timingPrevious = TypingTiming.shared.push(timingOrigin)
            defer { TypingTiming.shared.restore(timingPrevious) }
            TypingTiming.shared.record("delete_repeat")
            #endif
            guard performEmojiSearchBackspace() else {
                endBackspacePress()
                return
            }
            feedbackController.backspaceRepeated(unit: .character)
        }
    }

    @discardableResult
    private func performEmojiSearchBackspace() -> Bool {
        guard !panelSearchQuery.isEmpty else {
            exitPanelSearch()
            refreshKeyboard()
            return false
        }

        panelSearchQuery.removeLast()
        syncPanelSearchQuery()
        refreshKeyboard()
        return true
    }

    private func beginBackspacePress() {
        guard !backspaceRepeater.isActive else { return }

        guard performBackspace(unit: .character, requiresTextEvidence: true) else { return }
        feedbackController.keyTouched(.backspace)
        #if DEBUG
        let timingOrigin = TypingTiming.shared.currentOrigin
        #endif
        backspaceRepeater.begin { [weak self] stage in
            guard let self else { return }
            #if DEBUG
            let timingPrevious = TypingTiming.shared.push(timingOrigin)
            defer { TypingTiming.shared.restore(timingPrevious) }
            TypingTiming.shared.record("delete_repeat")
            #endif
            // Honour the escalation the policy hands us: a sustained hold graduates
            // from characters to whole words, native-style. Previously this arm threw
            // the unit away and always deleted one character, so clearing several
            // words meant holding backspace forever.
            for _ in 0..<stage.count {
                performBackspace(unit: stage.unit, requiresTextEvidence: false)
            }
            feedbackController.backspaceRepeated(unit: stage.unit)
        }
    }

    private func endBackspacePress() {
        backspaceRepeater.end()
    }

    @discardableResult
    private func performBackspace(
        unit: BackspaceDeletionUnit,
        requiresTextEvidence: Bool = true
    ) -> Bool {
        if synchronizeHostInputTraits() {
            refreshKeyboard()
            return false
        }
        if composer.hasActiveInput {
            switch unit {
            case .character:
                if composer.deleteBackward() {
                    refreshCompositionPreview()
                    return true
                }
            case .word, .sentence, .availableContext:
                composer.clear()
                performTextUpdate {
                    compositionController.clearComposition(in: documentEditor)
                }
                refreshSuggestions()
                return true
            }
        }

        if let commit = swipeCommit {
            swipeCommit = nil
            // Backspace right after a swipe takes the whole word back, as it
            // was one gesture that put it there.
            if unit == .character, !composer.hasActiveInput,
               commit.isIntact(contextBefore: textDocumentProxy.documentContextBeforeInput) {
                performTextUpdate {
                    compositionController.replaceWordBeforeCursor(commit.inserted, with: "", in: documentEditor)
                }
                unlearn(commit.receipt)
                syncSession()
                previousKeyWasSpace = false
                refreshSuggestions()
                return true
            }
        }

        if let undo = commitUndo {
            commitUndo = nil
            if unit == .character,
               let context = textDocumentProxy.documentContextBeforeInput,
               String(context.suffix(128)) == undo.contextTail,
               context.hasSuffix(undo.inserted) {
                performTextUpdate {
                    compositionController.replaceWordBeforeCursor(undo.inserted, with: undo.literal, in: documentEditor)
                }
                if undo.learnsKeep {
                    // The literal is kept from now on, and what the replacement
                    // taught is taken back.
                    let before = String(context.unicodeScalars.dropLast(undo.inserted.unicodeScalars.count))
                    learn(undo.literal, event: .undo, committedBefore: before)
                    unlearn(undo.receipt)
                }
                previousKeyWasSpace = false
                refreshSuggestions()
                return true
            }
        }

        let contextBeforeInput = textDocumentProxy.documentContextBeforeInput
        guard !requiresTextEvidence || textDocumentProxy.hasText || contextBeforeInput?.isEmpty == false else {
            refreshSuggestions()
            return false
        }

        if unit == .character || contextBeforeInput?.isEmpty != false {
            performTextUpdate {
                textDocumentProxy.deleteBackward()
                #if DEBUG
                TypingTiming.shared.record("delete_return")
                #endif
            }
            syncSession()
            refreshSuggestions()
            return true
        }

        let deleteCount = BackspaceDeletionPlanner.deleteCount(
            before: contextBeforeInput ?? "",
            unit: unit
        )
        guard deleteCount > 0 else {
            performTextUpdate {
                textDocumentProxy.deleteBackward()
                #if DEBUG
                TypingTiming.shared.record("delete_return")
                #endif
            }
            refreshSuggestions()
            return true
        }

        performTextUpdate {
            for _ in 0..<deleteCount {
                textDocumentProxy.deleteBackward()
                #if DEBUG
                TypingTiming.shared.record("delete_return")
                #endif
            }
        }
        syncSession()
        refreshSuggestions()
        return true
    }

    /// Ends the open word, inserting `trailingText` after it, and learns it:
    /// the literal as typed (event 0) or the automatic replacement kept (1).
    /// Smileys and literal-mode tokens commit as typed and learn nothing.
    @discardableResult
    private func commitActiveInputIfNeeded(trailingText: String = "") -> Bool {
        guard composer.hasActiveInput else { return false }
        pendingSuggestionWork?.cancel()
        pendingSuggestionWork = nil
        suggestionGeneration &+= 1
        // Captured BEFORE the commit clears the composer. The emoji belong to the
        // word just typed and stay on screen after it commits, so a space does not
        // snatch away the one suggestion the user was reaching for.
        carriedEmojis = resolvedEmojiSuggestions()
        let literal = composer.preview
        let keys = composer.romanBuffer
        let isSmiley = composer.isSmileyInput
        let isLiteral = composer.isLiteralInput
        let before = wordContextBefore
        guard let committed = composer.commitActiveInput(allowCorrections: fieldPolicy.allowsCorrections) else {
            return false
        }
        performTextUpdate {
            compositionController.commit(finalText: committed, trailingText: trailingText, in: documentEditor)
        }
        var receipt: LearnReceipt?
        if !isSmiley, !isLiteral, keys.contains(where: { $0.isASCII && $0.isLetter }) {
            receipt = learn(committed, event: committed == literal ? .typed : .automaticKept, committedBefore: before)
        }
        if committed != literal, !isLiteral, let context = textDocumentProxy.documentContextBeforeInput,
           context.hasSuffix(committed + trailingText) {
            commitUndo = CommitUndo(literal: literal, inserted: committed + trailingText,
                                    contextTail: String(context.suffix(128)), learnsKeep: !isSmiley,
                                    receipt: receipt)
        }
        return true
    }

    /// দাঁড়ি `।`, `?`, `!`: finalize any active composition and insert the glyph.
    private func insertSentenceTerminator(_ output: String) {
        if !commitActiveInputIfNeeded(trailingText: output) {
            performTextUpdate {
                textDocumentProxy.insertText(output)
                #if DEBUG
                TypingTiming.shared.record("insert_return")
                #endif
            }
        }
    }

    /// Any other symbol (digits, `,`, `.`, `৳`, brackets, quotes, dashes…):
    /// finalize active composition, otherwise insert with Apple-style smart
    /// punctuation (`--`→—, `...`→…, straight→curly quotes).
    /// Symbols that continue a composition instead of committing it, but only
    /// while one is already active.
    ///
    /// Scoped deliberately. A standalone colon stays a literal colon, so ordinary
    /// punctuation is unaffected; it only becomes bisarga when it lands inside a
    /// word the engine is already transliterating. The engine settles the rest:
    /// it keeps a colon between digits literal, so `9:45` is ৯:৪৫ even though
    /// the same key produces ঃ in দুঃখ.
    private static let compositionJoiningSymbols: Set<String> = [":"]

    /// Begins a word (when none is open) with what it needs from the field: the
    /// text on either side, read once per word, and whether these keys can start
    /// a smiley there (only at a visible token boundary).
    private func prepareComposerInput(for keys: String) {
        guard !composer.hasActiveInput else { return }
        let proxy = textDocumentProxy
        let literal = !fieldPolicy.usesBanglaComposition
        let context = proxy.documentContextBeforeInput
        wordContextBefore = context ?? ""
        let wordContext = fieldPolicy.allowsSuggestions && !literal
            ? (before: wordContextBefore, after: proxy.documentContextAfterInput ?? "") : nil
        // A Bangla digit is a numeral on its own; it never starts a smiley.
        guard fieldPolicy.allowsSmileys,
              !keys.unicodeScalars.contains(where: KeyboardComposer.isBanglaDigit),
              engine.smiley(keys).isPrefix else {
            composer.beginInput(literal: literal, allowsSmileys: false, wordContext: wordContext)
            return
        }
        let atBoundary = context.map { $0.isEmpty || $0.last?.isWhitespace == true }
            ?? !proxy.hasText
        let quote = SmartPunctuation.literalSubstitution(for: "'", contextBefore: context ?? "",
            smartQuotes: fieldPolicy.allowsSmartQuotes, smartDashes: false, smartEllipsis: false).insertion
        composer.beginInput(literal: literal,
                            allowsSmileys: atBoundary,
                            singleQuotePreview: quote,
                            wordContext: wordContext)
    }

    private func insertLiteralSymbol(_ output: String) {
        // A recognised smiley ends at these as typed, the mark following it.
        if composer.smileyEmoji != nil, KeyboardComposer.smileyEnders.contains(output),
           commitActiveInputIfNeeded(trailingText: output) {
            return
        }
        _ = commitActiveInputIfNeeded()
        let needsContext = fieldPolicy.allowsSmartQuotes || fieldPolicy.allowsSmartDashes
            || fieldPolicy.allowsDoubleSpacePeriod
        let contextBefore = needsContext ? (textDocumentProxy.documentContextBeforeInput ?? "") : ""
        let substitution = SmartPunctuation.literalSubstitution(
            for: output, contextBefore: contextBefore,
            smartQuotes: fieldPolicy.allowsSmartQuotes,
            smartDashes: fieldPolicy.allowsSmartDashes,
            smartEllipsis: fieldPolicy.allowsDoubleSpacePeriod
        )
        performTextUpdate {
            applySmartPunctuation(substitution)
        }
    }

    private func handleSpaceKey() {
        let now = CACurrentMediaTime()
        let withinDoubleTapWindow = previousKeyWasSpace
            && now - lastSpaceKeyTime <= Self.dariDoubleSpaceWindow
        lastSpaceKeyTime = now
        if commitActiveInputIfNeeded(trailingText: " ") {
            return
        }
        // Double-space → dari ends a sentence: only at the end of the text, and only
        // as a quick double-tap, matching the native shortcut. A slow second space,
        // or any space mid-text, types a plain space — always.
        if fieldPolicy.allowsDoubleSpacePeriod, withinDoubleTapWindow,
           (textDocumentProxy.documentContextAfterInput ?? "").isEmpty,
           let substitution = SmartPunctuation.doubleSpaceSubstitution(
            contextBefore: textDocumentProxy.documentContextBeforeInput ?? "",
            terminator: fieldPolicy.usesBanglaComposition ? "।" : ".") {
            performTextUpdate {
                applySmartPunctuation(substitution)
            }
            return
        }
        performTextUpdate {
            insertSpace()
        }
    }

    private func applySmartPunctuation(_ substitution: SmartPunctuationResult) {
        for _ in 0..<substitution.deleteBefore {
            textDocumentProxy.deleteBackward()
            #if DEBUG
            TypingTiming.shared.record("delete_return")
            #endif
        }
        textDocumentProxy.insertText(substitution.insertion)
        #if DEBUG
        TypingTiming.shared.record("insert_return")
        #endif
    }

    private func refreshCompositionPreview() {
        performTextUpdate {
            compositionController.setComposition(composer.preview, in: documentEditor)
        }
    }

    /// Exact loanwords lead with their Bangla spelling and a quoted literal second.
    /// Other compositions retain literal-first ordering and quote unknown words.
    private func updateCompositionSuggestionBar() {
        suggestionBar.update(
            suggestions: composer.activeSuggestions,
            emojis: resolvedEmojiSuggestions(),
            quotedText: composer.quotedLiteral(isOutOfVocabulary: deterministicIsOOV)
        )
    }

    /// Stop tracking the word in progress. The word is ordinary document text, so this
    /// touches nothing — it just means the next keystroke starts a fresh word. Call it
    /// whenever the composition is no longer ours to rewrite: the cursor moved, the
    /// keyboard is switching away, or the host changed the field. Because there is no
    /// marked region, there is nothing to strand and the cursor is never trapped.
    private func resetCompositionBookkeeping() {
        cursorDragSettleContext = nil
        cursorDragSettleUntil = 0
        // Invalidate before the next context callback or appearance. A query can
        // already have posted its completion to the main queue; cancelling the
        // work item alone cannot prevent that result from restoring stale choices.
        suggestionGeneration &+= 1
        pendingSuggestionWork?.cancel()
        pendingSuggestionWork = nil
        activeCursorWord = nil
        deterministicIsOOV = false
        carriedEmojis = []
        suggestionBar.update(suggestions: [])
        composer.clear()
        commitUndo = nil
        compositionController.resetHostState()
        previousKeyWasSpace = false
    }

    private func commitMarkedSuggestion(_ text: String) {
        performTextUpdate {
            compositionController.commitSuggestion(text, in: documentEditor)
        }
    }

    /// Marks synchronous proxy callbacks as our own. Hosts that deliver them
    /// later are covered by the short cursor-drag context reconciliation window.
    private func performTextUpdate(_ update: () -> Void) {
        isUpdatingTextProxy = true
        defer { isUpdatingTextProxy = false }
        update()
        if cursorDragSettleContext != nil {
            cursorDragSettleContext = CACurrentMediaTime() < cursorDragSettleUntil
                ? currentCursorDragContext() : nil
        }
    }

    private func currentCursorDragContext() -> CursorDragContext {
        let proxy = textDocumentProxy
        return CursorDragContext(
            document: KeyboardFieldTraits.documentIdentifier(for: proxy),
            before: proxy.documentContextBeforeInput,
            after: proxy.documentContextAfterInput,
            selected: proxy.selectedText
        )
    }

    private func isSettlingCursorDragCallback() -> Bool {
        guard let snapshot = cursorDragSettleContext else { return false }
        guard CACurrentMediaTime() < cursorDragSettleUntil else {
            cursorDragSettleContext = nil
            return false
        }
        if currentCursorDragContext() == snapshot { return true }
        cursorDragSettleContext = nil
        return false
    }

    private func insertSpace() {
        compositionController.insertSpace(in: documentEditor)
    }

    /// Teaches the engine one event on the engine queue. `committedBefore` is
    /// the text before the word. Returns the box its receipt lands in (read on
    /// the same queue, so an undo queued later always finds it), or nil when
    /// the field does not learn.
    @discardableResult
    private func learn(_ word: String, event: LearnEvent, committedBefore: String) -> LearnReceipt? {
        guard fieldPolicy.allowsLearning, word.contains(where: { !$0.isWhitespace }) else { return nil }
        let receipt = LearnReceipt()
        let engine = self.engine
        let sync = personalSync
        let queue = engineQueue
        let delay = Self.personalSaveDelay
        queue.async {
            receipt.value = engine.learn(committed: committedBefore, word: word, event: event)
            guard receipt.value != 0, let sync else { return }
            sync.noteLearned()
            sync.scheduleSave(on: queue, after: delay)
        }
        return receipt
    }

    /// Takes back what one learn taught (an undone replacement, a swiped word
    /// deleted or swapped).
    private func unlearn(_ receipt: LearnReceipt?) {
        guard let receipt else { return }
        let engine = self.engine
        let sync = personalSync
        let queue = engineQueue
        let delay = Self.personalSaveDelay
        queue.async {
            guard receipt.value != 0 else { return }
            engine.unlearn(receipt.value)
            receipt.value = 0
            guard let sync else { return }
            sync.noteLearned()
            sync.scheduleSave(on: queue, after: delay)
        }
    }

    /// How long after a learn the store is written, so a burst of typing is
    /// saved once. The keyboard also saves when it goes away.
    private static let personalSaveDelay: TimeInterval = 2

    private var documentEditor: DocumentProxyEditor {
        DocumentProxyEditor(proxy: textDocumentProxy)
    }

    private struct MetricsCacheKey: Equatable {
        let size: CGSize
        let verticalSizeClass: UIUserInterfaceSizeClass
    }

    private var metricsCache: (key: MetricsCacheKey, value: KeyboardMetrics)?

    private var currentMetrics: KeyboardMetrics {
        // Metrics MUST derive from the intended height, never from view.bounds.height:
        // the suggestion strip's required height feeds the view's fitting size, which
        // is what the system sizes the container by. Basing metrics on current bounds
        // creates a feedback loop (bounds→strip→fitting→bounds) that locks the
        // container at whatever it currently is and makes height changes impossible —
        // measured as the 290/314 "phantom grants" that were our own clamps echoed.
        let size: CGSize
        let bounds = view.bounds.size
        if bounds.width > 0 {
            size = CGSize(width: bounds.width, height: preferredKeyboardHeight)
        } else {
            let screenSize = view.window?.screen.bounds.size ?? UIScreen.main.bounds.size
            size = CGSize(width: min(screenSize.width, screenSize.height), height: preferredKeyboardHeight)
        }

        // KeyboardTheme.metrics depends only on the size and vertical size class,
        // yet it is read several times per keypress; memoize within a layout pass.
        let key = MetricsCacheKey(size: size, verticalSizeClass: traitCollection.verticalSizeClass)
        if let cached = metricsCache, cached.key == key {
            return cached.value
        }
        let value = KeyboardTheme.metrics(
            for: size,
            traitCollection: traitCollection,
            screenSize: screenSize
        )
        metricsCache = (key, value)
        return value
    }

    private var preferredKeyboardHeight: CGFloat {
        KeyboardTheme.preferredKeyboardHeight(
            for: view.window?.screen.bounds.size ?? UIScreen.main.bounds.size,
            traitCollection: traitCollection
        )
    }

    private var preferredActiveKeyboardHeight: CGFloat {
        #if DEBUG
        if let debugAskOverride {
            return debugAskOverride
        }
        #endif
        let screenSize = view.window?.screen.bounds.size ?? UIScreen.main.bounds.size
        if showsMediaPanel {
            // Same sizes as the emoji panel, so moving between the two never
            // changes the keyboard's height. Search needs a taller row of results.
            if isMediaSearchActive {
                return KeyboardTheme.preferredKeyboardHeight(
                    for: screenSize,
                    traitCollection: traitCollection
                ) + MediaPanelView.searchChromeHeight - currentMetrics.suggestionHeight
            }
            return KeyboardTheme.preferredEmojiKeyboardHeight(for: screenSize, traitCollection: traitCollection)
        }
        if showsEmojiPanel {
            // Search mode draws the alphabetic keyboard inside the panel, so the
            // results only exist in whatever height is left over. Ask for the
            // keyboard PLUS the search field and one row of results, rather than
            // letting the results be the remainder — on iPad the remainder was
            // 10pt and the panel showed no results at all.
            if isEmojiSearchActive {
                // Search swaps the suggestion strip for a search field plus a row of
                // results, and draws the whole alphabetic keyboard below them. Asking
                // for the browsing height left the results grid at 63..63 — literally
                // zero points — on an iPhone, and 10pt on an iPad.
                return KeyboardTheme.preferredKeyboardHeight(
                    for: screenSize,
                    traitCollection: traitCollection
                ) + EmojiPanelView.searchChromeHeight - currentMetrics.suggestionHeight
            }
            return KeyboardTheme.preferredEmojiKeyboardHeight(
                for: screenSize,
                traitCollection: traitCollection
            )
        }
        return KeyboardTheme.preferredKeyboardHeight(
            for: screenSize,
            traitCollection: traitCollection
        )
    }

    private func applyLayoutMetricsIfNeeded(force: Bool = false) {
        guard !isContentSuspended else { return }
        let size = view.bounds.size
        let preferredHeight = preferredActiveKeyboardHeight
        let metricSize = CGSize(width: size.width, height: preferredKeyboardHeight)
        let shouldReloadRows = force || metricSize != lastAppliedMetricSize
        guard shouldReloadRows || keyboardHeightConstraint?.constant != preferredHeight else {
            return
        }
        lastAppliedMetricSize = metricSize

        let metrics = currentMetrics
        let insets = metrics.keyboardInsets
        themeBackdrop.alignWithNativeSuggestionBand(
            height: metrics.suggestionHeight,
            keyFieldTop: metrics.suggestionHeight + insets.top)
        updateKeyboardHeightConstraintIfReady()
        keyboardStack.spacing = metrics.rowSpacing
        keyboardStackLeadingConstraint?.constant = 0
        keyboardStackTrailingConstraint?.constant = 0
        keyboardStackTopConstraint?.constant = keyboardTopConstant(for: metrics)
        keyboardStackBottomConstraint?.constant = -insets.bottom
        keyboardStackHeightConstraint?.constant = keyRowsHeight(for: metrics)
        view.backgroundColor = .clear
        suggestionBar.applyMetrics(metrics)
        // Rotating an iPad can move it to a layout family with a different slot
        // count, so the composer's candidate limit follows the strip.
        composer.compositionSuggestionLimit = metrics.suggestionSlotCount

        if shouldReloadRows {
            reloadKeyboardRows()
            refreshSuggestions()
            return
        }

        for case let rowView as KeyboardRowView in keyboardStack.arrangedSubviews {
            rowView.metrics = metrics
            rowView.setNeedsLayout()
        }
        for (index, constraint) in rowHeightConstraints.enumerated() {
            constraint.constant = rowHeight(atIndex: index, metrics: metrics)
        }
        // Row heights can change under the same set of buttons (rotation), and a
        // short row sizes its type to itself, so refresh that before redrawing.
        for (index, subview) in keyboardStack.arrangedSubviews.enumerated() {
            guard let rowView = subview as? KeyboardRowView else { continue }
            let heightOfRow = rowHeight(atIndex: index, metrics: metrics)
            for button in rowView.keyButtons {
                button.rowHeight = heightOfRow
            }
        }
        for button in keyButtons {
            button.updateAppearance(
                shifted: shifted,
                traitCollection: traitCollection,
                metrics: metrics,
                showsSpaceIntro: showsSpaceLanguageIntro && !isPanelSearchActive && fieldPolicy.usesBanglaComposition,
                spaceCaption: spaceCaption,
                capsLocked: capsLocked,
                returnPresentation: returnPresentation
            )
        }
        updateKeyboardTouchRegions()
    }

    /// The language the space bar names: the search's own language while a panel
    /// search is open (its বাং toggle), otherwise the field's.
    private var spaceCaption: String {
        if isEmojiSearchActive { return emojiSearchLanguage == .bangla ? "বাংলা" : "English" }
        if isMediaSearchActive { return mediaSearchLanguage == .bangla ? "বাংলা" : "English" }
        return fieldPolicy.usesBanglaComposition ? "বাংলা" : "English"
    }

    /// Relabels the space bar in place, without rebuilding the keys.
    private func refreshSpaceCaption() {
        for button in keyButtons where button.key == .space {
            button.updateAppearance(
                shifted: shifted,
                traitCollection: traitCollection,
                metrics: currentMetrics,
                showsSpaceIntro: showsSpaceLanguageIntro && !isPanelSearchActive && fieldPolicy.usesBanglaComposition,
                spaceCaption: spaceCaption,
                capsLocked: capsLocked,
                returnPresentation: returnPresentation
            )
        }
    }

    private func keyboardTopConstant(for metrics: KeyboardMetrics) -> CGFloat {
        guard isPanelSearchActive else {
            return metrics.keyboardInsets.top
        }

        let keyRowsHeight = keyRowsHeight(for: metrics)
        // The floor is what emoji SEARCH needs above the keys: the search field and
        // one row of results. It used to be `suggestionHeight + top`, which is the
        // strip search doesn't draw — so the keys were free to sit directly under
        // the field and the results grid got zero height.
        let targetTop = max(
            isMediaSearchActive ? MediaPanelView.searchChromeHeight : EmojiPanelView.searchChromeHeight,
            view.bounds.height - keyRowsHeight - metrics.keyboardInsets.bottom
        )
        return targetTop - metrics.suggestionHeight
    }

    /// Where a command key's glyph sits inside its key on iPad.
    ///
    /// Native pins them to the bottom-OUTER corner, so the modifiers hug the
    /// outside edges of the keyboard: the side is simply which half of the row the
    /// key is in, which is what makes a left shift and a right shift — the same
    /// key — point their glyphs at opposite edges. Letters and symbols are never
    /// moved; they stay centred with the flick offset applied.
    private func padGlyphAlignment(
        for key: KeyboardKey,
        at index: Int,
        of count: Int
    ) -> KeyboardKeyButton.GlyphAlignment {
        guard isPadIdiom else { return .centred }
        switch key {
        case .character, .symbol, .space:
            return .centred
        default:
            // The index, not the key: a left shift and a right shift are the same
            // key and must point their glyphs at opposite edges.
            return Double(index) >= Double(count) / 2 ? .bottomTrailing : .bottomLeading
        }
    }

    /// Row heights are uniform everywhere except the 13-inch iPad's number row,
    /// which native draws 15.5pt shorter than the letter rows below it.
    private func rowHeight(atIndex index: Int, metrics: KeyboardMetrics) -> CGFloat {
        index == 0 && metrics.padNumberRowHeight > 0
            ? metrics.padNumberRowHeight
            : metrics.minimumKeyHeight
    }

    private func keyRowsHeight(for metrics: KeyboardMetrics) -> CGFloat {
        let count = KeyboardLayoutProvider.rows(
            for: keyboardMode,
            includesGlobeKey: needsInputModeSwitchKey,
            isPad: isPadIdiom,
            width: Double(layoutWidth),
            family: padFamily,
            landscape: isLandscapeLayout,
            margin: Double(metrics.keyboardInsets.left),
            gap: Double(metrics.keySpacing),
            field: layoutField
        ).count
        guard count > 0 else { return 0 }
        let keys = (0..<count).reduce(CGFloat(0)) { $0 + rowHeight(atIndex: $1, metrics: metrics) }
        return keys + CGFloat(count - 1) * metrics.rowSpacing
    }

    private func requestHostNativeLayout() {
        #if HOST_BAND_NUDGE
        let status = notify_post(Self.keyboardSettingsChangedNotification)
        lifecycleLog.notice("OBADH-BAND notify status=\(status, privacy: .public)")
        #endif
    }

    /// One 1pt beat up and back. A no-change invalidation does not make the host
    /// re-place us (measured), so the height has to actually change.
    private func nudgeHostPlacement() {
        #if HOST_BAND_NUDGE
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.isPresentationActive else { return }
            self.hostBandNudgeExtra = 1
            self.updateKeyboardHeightConstraintIfReady()
            self.view.setNeedsLayout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.hostBandNudgeExtra = 0
                self.updateKeyboardHeightConstraintIfReady()
                self.view.setNeedsLayout()
                self.lifecycleLog.notice("OBADH-BAND nudge done height=\(self.view.bounds.height, privacy: .public)")
            }
        }
        #endif
    }

    private func updateKeyboardHeightConstraintIfReady() {
        guard viewWillAppearWasCalled, let keyboardHeightConstraint else {
            return
        }

        keyboardHeightConstraint.constant = preferredActiveKeyboardHeight + hostBandNudgeExtra
        if !keyboardHeightConstraint.isActive {
            keyboardHeightConstraint.isActive = true
        }
    }

    private func beginTouch(on key: KeyboardKey) {
        // Nothing may be typed ahead of a swiped word still being decoded.
        swipeSession.finishPending()
        // Any touch removes the space-bar language name at once, as native does.
        hideSpaceLanguageIntro(animated: false)
        activeTouchKey = key
        // A disabled key (an automatically disabled Return) ignores the touch
        // entirely: no highlight and no click, as native does.
        guard keyIsEnabled(key) else { return }
        setHighlightedKey(key)
        handleKeyTouchDown(key)
    }

    private func moveTouch(to key: KeyboardKey) {
        guard key != activeTouchKey else { return }
        if let activeTouchKey {
            handleKeyRelease(activeTouchKey)
        }
        activeTouchKey = key
        setHighlightedKey(key)
        // Native plays key feedback once per touch (didPlayKeyFeedback), so a
        // slide onto another key moves the highlight without a second tap. The
        // surface only lets typing keys capture a slide, so there is no held
        // action (such as delete repeat) to start here.
    }

    private func endTouch(on key: KeyboardKey?) {
        let finalKey = key ?? activeTouchKey
        if let finalKey, finalKey != activeTouchKey {
            moveTouch(to: finalKey)
        }
        if let activeTouchKey {
            handleKeyRelease(activeTouchKey)
        }
        clearHighlightedKey()
        activeTouchKey = nil
        if let finalKey {
            handleKeyPress(finalKey)
        }
    }

    private func cancelTouch() {
        if activeTouchKey == .shift, shiftEngagedAtTouchDown {
            // A cancelled Shift press leaves Shift as it was.
            shiftEngagedAtTouchDown = false
            shifted = false
            manualShiftOverride = nil
            refreshKeyboard()
        }
        if let activeTouchKey {
            handleKeyRelease(activeTouchKey)
        }
        clearHighlightedKey()
        activeTouchKey = nil
    }

    private func setHighlightedKey(_ key: KeyboardKey) {
        #if DEBUG
        TypingTiming.shared.record("highlight_request")
        #endif
        guard highlightedKeyButton?.key != key else { return }
        highlightedKeyButton?.isHighlighted = false
        let keyButton = keyButtons.first { $0.key == key }
        keyButton?.isHighlighted = true
        #if DEBUG
        if keyButton != nil { TypingTiming.shared.record("highlight_model") }
        #endif
        highlightedKeyButton = keyButton
        if let keyButton {
            showKeyPreview(for: keyButton)
        } else {
            hideKeyPreview(animated: false)
        }
    }

    private func clearHighlightedKey() {
        #if DEBUG
        if highlightedKeyButton != nil { TypingTiming.shared.record("highlight_clear_model") }
        #endif
        // Native keeps a released key pressed for 59 ms (UIKeyboardLayoutStar
        // delayedDeactivationTimeForKeyView), so even a very quick tap shows. A
        // key pressed again inside that window simply stays pressed.
        if let released = highlightedKeyButton {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.releasedKeyHoldDuration) { [weak self, weak released] in
                guard let released, self?.highlightedKeyButton !== released else { return }
                released.isHighlighted = false
            }
        }
        highlightedKeyButton = nil
        scheduleKeyPreviewDismissal()
    }

    private static let releasedKeyHoldDuration: TimeInterval = 0.059

    private func showKeyPreview(for button: KeyboardKeyButton) {
        #if DEBUG
        TypingTiming.shared.record("preview_show_request")
        #endif
        keyPreviewDismissal?.cancel()
        keyPreviewDismissal = nil
        // Any fade-out still running belongs to an older key; its completion must
        // not hide this one.
        keyPreviewGeneration &+= 1

        // iPad draws no key-press callout. Native does not: the popover is an
        // iPhone affordance, where the finger covers the key it is pressing. iPad
        // keys are wide enough to read around a fingertip, and the flick animation
        // is what a key does under the finger there instead.
        guard !isPadIdiom else { return }

        let metrics = currentMetrics
        guard
            metrics.keyPreviewHeight > 0,
            let previewText = button.previewText,
            !previewText.isEmpty
        else {
            hideKeyPreview(animated: false)
            return
        }

        #if DEBUG
        timingPreviewOrigin = TypingTiming.shared.currentOrigin
        #endif
        keyPreviewCallout.update(
            text: previewText,
            metrics: metrics,
            traitCollection: traitCollection,
            themePalette: themePalette
        )

        let size = KeyboardKeyPreviewCallout.preferredSize(
            for: button.bounds,
            metrics: metrics
        )
        let frameInView = button.convert(button.bounds, to: view)
        let desiredX = frameInView.midX - size.width / 2
        let x = min(max(0, desiredX), max(0, view.bounds.width - size.width))
        // Flush above the pressed key, like native (its preview never overlaps the
        // key face; verified on iOS 27 device screenshots).
        let y = min(
            max(0, frameInView.minY - size.height),
            max(0, view.bounds.height - size.height)
        )

        keyPreviewCallout.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        #if DEBUG
        TypingTiming.shared.record("preview_model")
        #endif
        view.bringSubviewToFront(keyPreviewCallout)

        guard keyPreviewCallout.isHidden || keyPreviewCallout.alpha < 1 else {
            keyPreviewCallout.transform = .identity
            return
        }

        // Native shows the key pop-up instantly at touch-down.
        keyPreviewCallout.layer.removeAllAnimations()
        keyPreviewCallout.isHidden = false
        keyPreviewCallout.alpha = 1
        keyPreviewCallout.transform = .identity
    }

    private func scheduleKeyPreviewDismissal() {
        guard !keyPreviewCallout.isHidden else { return }
        #if DEBUG
        TypingTiming.shared.record("preview_hide_scheduled", origin: timingPreviewOrigin)
        #endif
        keyPreviewDismissal?.cancel()
        let dismissal = DispatchWorkItem { [weak self] in
            self?.hideKeyPreview(animated: false) // Native removes it instantly.
        }
        keyPreviewDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releasedKeyHoldDuration, execute: dismissal)
    }

    private func hideKeyPreview(animated: Bool) {
        #if DEBUG
        let timingHideOrigin = timingPreviewOrigin
        TypingTiming.shared.record("preview_hide_request", origin: timingHideOrigin)
        #endif
        keyPreviewDismissal?.cancel()
        keyPreviewDismissal = nil
        guard !keyPreviewCallout.isHidden else { return }

        let generation = keyPreviewGeneration
        let finish = {
            guard self.keyPreviewGeneration == generation else { return }
            self.keyPreviewCallout.alpha = 0
            self.keyPreviewCallout.transform = .identity
            self.keyPreviewCallout.isHidden = true
        }

        guard animated else {
            finish()
            return
        }

        UIView.animate(
            withDuration: 0.09,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseIn]
        ) {
            self.keyPreviewCallout.alpha = 0
            self.keyPreviewCallout.transform = CGAffineTransform(scaleX: 0.98, y: 0.98)
        } completion: { finished in
            #if DEBUG
            TypingTiming.shared.record("preview_hide_completion", origin: timingHideOrigin, detail: finished ? "finished" : "interrupted")
            #endif
            finish()
        }
    }

    private func updateKeyboardTouchRegions() {
        guard !keyboardStack.isHidden, keyboardTouchSurface.bounds.width > 0 else {
            keyboardTouchSurface.keyRows = []
            return
        }

        keyboardStack.layoutIfNeeded()
        let rows = keyboardStack.arrangedSubviews.compactMap { view -> [KeyboardTouchKeyRegion]? in
            guard let rowView = view as? KeyboardRowView else { return nil }
            let regions = rowView.keyRegions(in: keyboardTouchSurface)
            return regions.isEmpty ? nil : regions
        }
        keyboardTouchSurface.keyRows = rows
        // The full-bleed surface must not eat suggestion-bar taps.
        keyboardTouchSurface.keyAreaTop = suggestionBar.frame.maxY
        // Native accepts fast-typing touches up to 0.6 x the bar height above
        // the keys for a moment after each touch-down (UIKeyboardLayoutStar
        // hitBuffer), so a hurried top-row tap does not pick a suggestion.
        keyboardTouchSurface.fastTypingBuffer = suggestionBar.isHidden ? 0 : suggestionBar.bounds.height * 0.6
        // Flick-down is an iPad affordance only, and only where a secondary is
        // actually drawn (see `showsSecondaryLabel`). How far the finger must
        // travel is native's measured distance, which the surface owns.
        if isPadIdiom && keyboardMode == .letters {
            let field = layoutField
            keyboardTouchSurface.hasFlickSecondary = { KeyboardFieldLayout.secondary(for: $0, field: field) != nil }
        } else {
            keyboardTouchSurface.hasFlickSecondary = nil
        }
        // Native iPhone commits a held key the moment the next finger lands;
        // docked iPad keeps true rollover (UIKeyboardLayout touchesBegan).
        keyboardTouchSurface.forceCommitsOnNewContact = !isPadIdiom
        // Native drag thresholds: iPhone 18 then 12 pt, iPad 42 then 34 pt.
        keyboardTouchSurface.dragThreshold = isPadIdiom ? 42 : 18
        keyboardTouchSurface.subsequentDragThreshold = isPadIdiom ? 34 : 12
        keyboardTouchSurface.swipeStartDistance = swipeStartDistance(for: rows)
    }

    // MARK: Swipe typing

    /// Swipe typing is offered only where a guessed Bangla word is welcome: on
    /// the letters page of an iPhone, in a field that takes Bangla prose and
    /// corrections. A password, a URL, an address or a name is typed by tapping.
    /// VoiceOver explores by touch, so a moving finger there is never a swipe.
    private var swipeTypingAllowed: Bool {
        swipeTypingEnabled && !isPadIdiom && keyboardMode == .letters
            && fieldPolicy.usesBanglaComposition && fieldPolicy.allowsCorrections
            && !isEmojiSearchActive && !showsEmojiPanel
            && !UIAccessibility.isVoiceOverRunning && swipeSession.isAvailable
    }

    /// The distance at which a touch becomes a swipe, or nil when swipe typing
    /// does not apply to the keyboard as it stands.
    private func swipeStartDistance(for rows: [[KeyboardTouchKeyRegion]]) -> CGFloat? {
        guard swipeTypingAllowed, let geometry = SwipeKeyboardGeometry(rows: rows) else { return nil }
        return CGFloat(geometry.keyPitch * SwipeGestureTracker.startDistanceInKeyPitches)
    }

    /// The text a decoded swipe inserts, or the key under the finger when the
    /// path spelled nothing.
    private func commitSwipe(_ reading: SwipeReading, fallbackKey: KeyboardKey?) {
        guard !isContentSuspended else { return }
        let candidates = reading.candidates
        guard let best = candidates.first, swipeTypingAllowed else {
            // No word fits: the touch falls back to what a slide always did.
            if let fallbackKey { handleKeyPress(fallbackKey) }
            return
        }
        voice.finishBeforeTyping()
        commitUndo = nil
        carriedEmojis = []
        lastShiftTapAt = nil
        shiftEngagedAtTouchDown = false
        // A word half typed by tapping is finished as it stands; the swiped
        // word follows it as the next word.
        commitActiveInputIfNeeded()
        let contextBefore = textDocumentProxy.documentContextBeforeInput
        var commit = SwipeCommit(
            word: best.text,
            alternatives: candidates.dropFirst().map(\.text),
            contextBefore: contextBefore,
            insertsSpaces: fieldPolicy.allowsSmartSpacing)
        performTextUpdate {
            textDocumentProxy.insertText(commit.inserted)
        }
        // The decoder chose the word for the user: an automatic substitution,
        // kept unless the next backspace or a tap on another reading undoes it.
        commit.receipt = learn(best.text, event: .automaticKept, committedBefore: commit.textBefore)
        swipeCommit = commit
        shifted = capsLocked
        manualShiftOverride = nil
        previousKeyWasSpace = false
        #if DEBUG
        // Durations and counts only; never the word.
        lifecycleLog.notice("OBADH-SWIPE decode_ms=\(self.swipeSession.lastDecodeSeconds * 1000, format: .fixed(precision: 2)) candidates=\(candidates.count)")
        #endif
        refreshKeyboard()
    }

    /// The space after a swiped word is Obadh's guess that another word
    /// follows. A space key pressed next is that same space, not a second one;
    /// it only arms the double-space full stop. Closing punctuation takes the
    /// space's place. Returns true when the key needs nothing more done.
    private func settleSwipeSpace(of commit: SwipeCommit, before key: KeyboardKey) -> Bool {
        guard commit.endsWithAutomaticSpace,
              commit.isIntact(contextBefore: textDocumentProxy.documentContextBeforeInput) else { return false }
        switch key {
        case .space:
            previousKeyWasSpace = true
            lastSpaceKeyTime = CACurrentMediaTime()
            return true
        case let .symbol(symbol) where SwipeCommit.attachesToPrecedingWord(symbol.output):
            performTextUpdate {
                textDocumentProxy.deleteBackward()
            }
            return false
        default:
            return false
        }
    }

    /// Swaps the swiped word for another reading of the same gesture: the
    /// decoder's word is taken back and the chosen one learned as a tap.
    private func replaceSwipedWord(_ commit: SwipeCommit, with alternative: String) {
        var replacement = commit.replacing(with: alternative)
        performTextUpdate {
            compositionController.replaceWordBeforeCursor(commit.inserted, with: replacement.inserted, in: documentEditor)
        }
        unlearn(commit.receipt)
        replacement.receipt = learn(alternative, event: .tapped, committedBefore: commit.textBefore)
        swipeCommit = replacement
        refreshKeyboard()
    }
}

extension KeyboardViewController: KeyboardTouchSurfaceViewDelegate {
    func keyboardTouchSurfaceShouldBeginCursorDrag(_ view: KeyboardTouchSurfaceView) -> Bool {
        if synchronizeHostInputTraits() {
            refreshKeyboard()
            return false
        }
        guard !isPanelSearchActive, !showsAuxiliaryPanel,
              keyIsEnabled(.space) else { return false }
        let proxy = textDocumentProxy
        guard proxy.documentContextBeforeInput != nil
                || proxy.documentContextAfterInput != nil else { return false }
        return true
    }

    // MARK: Long-press choices

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, shouldBeginLongPressOn key: KeyboardKey) -> Bool {
        guard case let .character(value) = key, fieldPolicy.usesBanglaComposition, keyboardMode == .letters,
              !isPanelSearchActive, let catalog = longPressCatalog,
              let button = keyButtons.first(where: { $0.key == key }) else { return false }
        let choices = catalog.choices(forKey: value, buffer: composer.romanBuffer) { [engine] in engine.literal(forKeys: $0) }
        guard !choices.isEmpty else { return false }
        hideKeyPreview(animated: false)
        variantPopup.present(
            choices: choices,
            preselectsFirst: !isPadIdiom,
            above: button.convert(button.bounds, to: view),
            in: view.bounds,
            metrics: currentMetrics,
            traitCollection: traitCollection,
            themePalette: themePalette
        )
        view.bringSubviewToFront(variantPopup)
        feedbackController.selectionChanged()
        return true
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveLongPressTo point: CGPoint) {
        if variantPopup.track(view.convert(point, to: variantPopup)) {
            feedbackController.selectionChanged()
        }
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndLongPressAt point: CGPoint) {
        // Commit what is shown as selected. Moves already update it; tracking the
        // lift point again selected the cell over the key on iPad, where nothing
        // starts selected, and typed a choice the user never saw highlighted.
        let choice = variantPopup.selectedChoice
        variantPopup.dismiss()
        cancelTouch()
        if let choice { insertLongPressChoice(choice) }
        refreshKeyboard()
    }

    func keyboardTouchSurfaceDidCancelLongPress(_ view: KeyboardTouchSurfaceView) {
        variantPopup.dismiss()
    }

    /// Appends the choice's Roman sequence to the word being typed, so the
    /// composer and the engine stay the single source of the Bangla text.
    private func insertLongPressChoice(_ choice: LongPressChoice) {
        guard fieldPolicy.usesBanglaComposition, !choice.sequence.isEmpty else { return }
        carriedEmojis = []
        prepareComposerInput(for: String(choice.sequence.prefix(1)))
        composer.append(choice.sequence)
        shifted = capsLocked
        manualShiftOverride = nil
        previousKeyWasSpace = false
        refreshCompositionPreview()
    }

    func keyboardTouchSurfaceDidBeginCursorDrag(_ view: KeyboardTouchSurfaceView) {
        // The composing word is already ordinary document text. Stop tracking it
        // before moving the caret so a later keystroke starts at the new position.
        cancelTouch()
        resetCompositionBookkeeping()
        voice.finishBeforeTyping()
        setHighlightedKey(.space)
        feedbackController.cursorDragBegan()
        keyButtons.forEach { $0.setCursorModeDimmed(true) }
        cursorDragRemainder = 0
        cursorDragSettleContext = nil
        cursorDragSettleUntil = 0
        isCursorDragging = true
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didDragCursorBy translation: CGPoint) {
        guard translation.x.isFinite else { return }
        cursorDragRemainder = max(-400, min(400, cursorDragRemainder + translation.x))
        // Keep sub-character movement so slow drags are precise. UIKit exposes
        // character offsets to keyboard extensions, not the host's caret geometry.
        let steps = Int(cursorDragRemainder / 10)
        guard steps != 0 else { return }
        let direction = steps > 0 ? 1 : -1
        let context = direction < 0
            ? textDocumentProxy.documentContextBeforeInput
            : textDocumentProxy.documentContextAfterInput
        // The proxy offset is in UTF-16 units. A visual character may contain
        // several units (Bangla conjuncts, emoji, combining marks), so never
        // issue an offset that stops inside one. If a host withholds context,
        // stop rather than guessing an unsafe offset.
        guard let context, !context.isEmpty else {
            cursorDragRemainder = 0
            return
        }
        let requested = min(abs(steps), 40)
        let characters = direction < 0
            ? Array(context.reversed().prefix(requested))
            : Array(context.prefix(requested))
        let count = characters.count
        guard count > 0 else { return }
        let units = characters.reduce(0) { $0 + String($1).utf16.count }
        cursorDragRemainder = count < requested
            ? 0 : cursorDragRemainder - CGFloat(direction * count) * 10
        performTextUpdate {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: direction * units)
        }
    }

    func keyboardTouchSurfaceDidEndCursorDrag(_ view: KeyboardTouchSurfaceView) {
        guard isCursorDragging else { return }
        isCursorDragging = false
        cursorDragRemainder = 0
        clearHighlightedKey()
        keyButtons.forEach { $0.setCursorModeDimmed(false) }
        selectionDidChangeBody()
        cursorDragSettleContext = currentCursorDragContext()
        cursorDragSettleUntil = CACurrentMediaTime() + 0.22
    }

    func keyboardTouchSurfaceDidCancelCursorDrag(_ view: KeyboardTouchSurfaceView) {
        isCursorDragging = false
        cursorDragRemainder = 0
        cursorDragSettleContext = nil
        cursorDragSettleUntil = 0
        clearHighlightedKey()
        keyButtons.forEach { $0.setCursorModeDimmed(false) }
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBegin key: KeyboardKey) {
        beginTouch(on: key)
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveTo key: KeyboardKey) {
        moveTouch(to: key)
    }

    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didUpdateFlickProgress progress: CGFloat,
        on key: KeyboardKey
    ) {
        guard let button = keyButtons.first(where: { $0.key == key }) else { return }
        // Driven straight off the finger while dragging, so it tracks 1:1. Only the
        // release is animated, and only back to rest — a flick that fires replaces
        // the glyph anyway, and animating that would show the wrong character for
        // the length of the animation.
        if progress > 0 {
            button.flickProgress = progress
        } else if button.flickProgress != 0 {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                button.flickProgress = 0
            }
        }
    }

    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEnd key: KeyboardKey?,
        flickedDown: Bool
    ) {
        // A flick on a key that has a secondary inserts the secondary instead of
        // the primary. Keys without one fall through to the normal tap so a
        // slightly downward press never becomes a dead touch.
        if flickedDown, let key, let secondary = KeyboardFieldLayout.secondary(for: key, field: layoutField) {
            keyButtons.first { $0.key == key }?.snapFlickToRest()
            endTouch(on: .symbol(secondary))
            return
        }
        endTouch(on: key)
    }

    func keyboardTouchSurfaceDidCancel(_ view: KeyboardTouchSurfaceView) {
        cancelTouch()
    }

    // MARK: Swipe typing

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginSwipe points: [SwipePoint]) {
        // The touch stops being a key press: no highlight, no preview, and
        // nothing typed for the key it started on.
        clearHighlightedKey()
        hideKeyPreview(animated: false)
        activeTouchKey = nil
        swipeTrail.strokeColor = themePalette?.accent.uiColor ?? .systemBlue
        swipeTrail.begin(with: points)
    }

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didContinueSwipe points: [SwipePoint]) {
        swipeTrail.append(points)
    }

    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndSwipe points: [SwipePoint],
        fallbackKey: KeyboardKey?
    ) {
        swipeTrail.end()
        if synchronizeHostInputTraits() {
            refreshKeyboard()
            return // The swipe belonged to the previous field.
        }
        guard swipeTypingAllowed, let geometry = SwipeKeyboardGeometry(rows: view.keyRows) else {
            if let fallbackKey { handleKeyPress(fallbackKey) }
            return
        }
        swipeSession.decode(
            points, geometry: geometry, limit: suggestionSlotCount + 1,
            completion: { [weak self] reading in
                self?.commitSwipe(reading, fallbackKey: fallbackKey)
            })
    }

    func keyboardTouchSurfaceDidCancelSwipe(_ view: KeyboardTouchSurfaceView) {
        swipeTrail.end()
    }

    // MARK: Held Shift

    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginHolding modifier: KeyboardKey) {
        guard modifier == .shift, !isPanelSearchActive else { return }
        // The key landing now takes over the single active-key slot.
        if activeTouchKey == .shift { activeTouchKey = nil }
        shiftHeldForTyping = true
        if !shifted {
            shifted = true
            refreshKeyboard()
        }
    }

    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndHolding modifier: KeyboardKey,
        typedWhileHeld: Bool,
        cancelled: Bool
    ) {
        guard modifier == .shift else { return }
        let wasHeld = shiftHeldForTyping
        shiftHeldForTyping = false
        if typedWhileHeld {
            // Native upActionShift: text was typed under the held Shift, so it
            // turns off on release. Caps Lock is not Shift's to release here.
            guard wasHeld else { return }
            shiftEngagedAtTouchDown = false
            lastShiftTapAt = nil
            manualShiftOverride = capsLocked ? true : nil
            shifted = capsLocked
            refreshKeyboard()
        } else if cancelled {
            if shiftEngagedAtTouchDown {
                shiftEngagedAtTouchDown = false
                shifted = false
                manualShiftOverride = nil
            }
            refreshKeyboard()
        } else {
            // Nothing was typed under it: an ordinary Shift tap that the next
            // finger merely overlapped.
            handleKeyPress(.shift)
        }
    }
}

extension KeyboardViewController: SuggestionBarViewDelegate {
    func suggestionBarDidTapMic(_ suggestionBar: SuggestionBarView) {
        guard !synchronizeHostInputTraits(), fieldPolicy.allowsVoice else { refreshKeyboard(); return }
        feedbackController.suggestionAccepted()
        voice.micTapped()
    }

    func suggestionBar(_ suggestionBar: SuggestionBarView, didSelectEmoji emoji: String) {
        guard !synchronizeHostInputTraits(), fieldPolicy.allowsEmoji else { refreshKeyboard(); return }
        feedbackController.suggestionAccepted()
        acceptEmojiSuggestion(emoji)
    }

    /// Long-press variant options — the emoji panel index loads lazily HERE (only
    /// on a long-press), never during typing.
    func suggestionBar(_ suggestionBar: SuggestionBarView, variantOptionsFor base: String) -> [EmojiItem] {
        guard let item = emojiDataStore.item(for: base) else { return [] }
        return emojiDataStore.variantOptions(for: item)
    }

    func suggestionBar(_ suggestionBar: SuggestionBarView, didPickEmojiVariant emoji: String, base: String) {
        guard !synchronizeHostInputTraits(), fieldPolicy.allowsEmoji else { refreshKeyboard(); return }
        feedbackController.suggestionAccepted()
        emojiVariantPreferenceStore.record(baseEmoji: base, selectedEmoji: emoji)
        acceptEmojiSuggestion(emoji)
    }

    /// Resolve each base suggestion emoji to the user's remembered skin tone — a
    /// dict lookup in the shared App Group store, no `EmojiDataStore` load.
    private func resolvedEmojiSuggestions() -> [EmojiSuggestion] {
        let preferences = emojiVariantPreferenceStore.load()
        return composer.activeEmojis.map { base in
            EmojiSuggestion(base: base, display: preferences[base] ?? base)
        }
    }

    func suggestionBar(_ suggestionBar: SuggestionBarView, didSelect suggestion: KeyboardSuggestion) {
        swipeSession.finishPending()
        guard !synchronizeHostInputTraits(),
              fieldPolicy.allowsSuggestions || (fieldPolicy.allowsSmileys && composer.isSmileyInput)
        else { refreshKeyboard(); return }
        commitUndo = nil
        carriedEmojis = []
        feedbackController.suggestionAccepted()
        if let commit = swipeCommit, !composer.hasActiveInput {
            swipeCommit = nil
            if commit.alternatives.contains(suggestion.text),
               commit.isIntact(contextBefore: textDocumentProxy.documentContextBeforeInput) {
                replaceSwipedWord(commit, with: suggestion.text)
                return
            }
        }
        if composer.hasActiveInput {
            // Native-style: every shown slot is tappable. Tapping the deterministic
            // literal keeps the user's spelling (a strong "I mean this word" signal);
            // tapping a correction replaces it. Either commits the tapped text in place
            // and finalizes the word.
            let keepsLiteral = suggestion.source == .deterministic
            // A smiley's emoji or a literal-mode token teaches nothing, and
            // neither does a token without letters.
            let learns = !composer.isSmileyInput && !composer.isLiteralInput
                && composer.romanBuffer.contains { $0.isASCII && $0.isLetter }
            let before = wordContextBefore
            commitMarkedSuggestion(suggestion.text)
            // Native-style: accepting a candidate finishes the word, so the
            // separator comes with it (quoted "keep my spelling" included).
            if fieldPolicy.allowsSmartSpacing {
                performTextUpdate {
                    textDocumentProxy.insertText(" ")
                    #if DEBUG
                    TypingTiming.shared.record("insert_return")
                    #endif
                }
            }
            composer.clear()
            if learns { learn(suggestion.text, event: keepsLiteral ? .explicitKeep : .tapped, committedBefore: before) }
        } else if let cursorWord = activeCursorWord {
            // A correction for the word the cursor sits in: replace that word in place.
            let context = textDocumentProxy.documentContextBeforeInput ?? ""
            let before = String(context.unicodeScalars.dropLast(cursorWord.before.unicodeScalars.count))
            replaceCursorWord(cursorWord, with: suggestion.text)
            learn(suggestion.text, event: .tapped, committedBefore: before)
        } else {
            performTextUpdate {
                compositionController.commitNextWordSuggestion(suggestion.text,
                    insertingSpaces: fieldPolicy.allowsSmartSpacing, in: documentEditor)
            }
            // The text before the word as inserted, the space it may have added included.
            let context = textDocumentProxy.documentContextBeforeInput ?? ""
            let inserted = suggestion.text + (fieldPolicy.allowsSmartSpacing ? " " : "")
            let before = context.hasSuffix(inserted)
                ? String(context.unicodeScalars.dropLast(inserted.unicodeScalars.count)) : context
            learn(suggestion.text, event: .tapped, committedBefore: before)
        }
        refreshKeyboard()
    }

    /// Replace the already-committed word the cursor is in with a chosen alternative.
    /// Move the cursor to the word's end so the whole word is behind it, then swap it.
    private func replaceCursorWord(_ cursorWord: CursorWord, with replacement: String) {
        activeCursorWord = nil
        performTextUpdate {
            if !cursorWord.after.isEmpty {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: cursorWord.after.utf16.count)
            }
            compositionController.replaceWordBeforeCursor(cursorWord.word, with: replacement, in: documentEditor)
        }
    }

    /// A word emoji taken from the bar (owner decision, 2026-12-10):
    /// - for the open word alone, it replaces the word, which was the emoji's
    ///   query, and nothing is learned;
    /// - for a phrase of two or three words, the phrase stays as it shows: the
    ///   open word commits as its literal (a correction never changes the phrase
    ///   the emoji was offered for), is learned once as typed, and the emoji
    ///   follows it after a space;
    /// - after a commit (the carried emoji), it goes in at the cursor.
    /// Also feeds the emoji panel's recents.
    private func acceptEmojiSuggestion(_ emoji: String) {
        commitUndo = nil
        if composer.hasActiveInput {
            let match = composer.emojiMatch
            if match.words >= 2 {
                let literal = composer.preview
                let learns = !composer.isLiteralInput && composer.romanBuffer.contains { $0.isASCII && $0.isLetter }
                let before = wordContextBefore
                commitMarkedSuggestion(literal)
                composer.clear()
                if learns { learn(literal, event: .typed, committedBefore: before) }
                let separator = fieldPolicy.allowsSmartSpacing ? " " : ""
                performTextUpdate {
                    textDocumentProxy.insertText(separator + emoji)
                }
            } else {
                performTextUpdate {
                    compositionController.clearComposition(in: documentEditor)
                }
                composer.clear()
                performTextUpdate {
                    textDocumentProxy.insertText(emoji)
                }
            }
        } else {
            performTextUpdate {
                textDocumentProxy.insertText(emoji)
            }
        }
        #if DEBUG
        TypingTiming.shared.record("insert_return")
        #endif
        // Taking the offer ends it. Without this the carried slot keeps offering the
        // same emoji after it has been inserted, and a second tap doubles it.
        carriedEmojis = []
        emojiRecentStore.record(emoji)
        emojiPanelView.recordRecentEmoji(emoji)
        refreshKeyboard()
    }
}

extension KeyboardViewController: EmojiPanelViewDelegate {
    func emojiPanelView(_ view: EmojiPanelView, didSelect item: EmojiItem) {
        guard !synchronizeHostInputTraits(), fieldPolicy.allowsEmoji else { refreshKeyboard(); return }
        feedbackController.suggestionAccepted()
        performTextUpdate {
            textDocumentProxy.insertText(item.emoji)
            #if DEBUG
            TypingTiming.shared.record("insert_return")
            #endif
        }
        emojiRecentStore.record(item.emoji)
        view.recordRecentEmoji(item.emoji)
    }

    func emojiPanelViewDidRequestSearch(_ view: EmojiPanelView) {
        feedbackController.suggestionAccepted()
        enterEmojiSearch()
        refreshKeyboard()
    }

    func emojiPanelViewDidRequestClearSearch(_ view: EmojiPanelView) {
        feedbackController.suggestionAccepted()
        emojiSearchQuery = ""
        syncEmojiSearchQuery()
        refreshKeyboard()
    }

    func emojiPanelViewDidRequestKeyboard(_ view: EmojiPanelView) {
        feedbackController.suggestionAccepted()
        hideEmojiPanel()
        refreshKeyboard()
    }

    func emojiPanelViewDidBeginBackspace(_ view: EmojiPanelView) {
        beginBackspacePress()
    }

    func emojiPanelViewDidEndBackspace(_ view: EmojiPanelView) {
        endBackspacePress()
    }

    func emojiPanelViewDidRequestMedia(_ view: EmojiPanelView) {
        feedbackController.suggestionAccepted()
        showMediaPanel()
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
        refreshKeyboard()
    }

    func emojiPanelViewDidToggleSearchLanguage(_ view: EmojiPanelView) {
        emojiSearchLanguage = emojiSearchLanguage.toggled
        feedbackController.suggestionAccepted()
        syncEmojiSearchQuery()
        refreshSpaceCaption()
    }
}

extension KeyboardViewController: MediaPanelViewDelegate {
    func mediaPanelViewDidRequestSearch(_ view: MediaPanelView) {
        feedbackController.suggestionAccepted()
        enterMediaSearch()
        refreshKeyboard()
    }

    func mediaPanelViewDidRequestClearSearch(_ view: MediaPanelView) {
        feedbackController.suggestionAccepted()
        mediaSearchQuery = ""
        syncMediaSearchQuery()
        refreshKeyboard()
    }


    func mediaPanelViewDidDiscardSearch(_ view: MediaPanelView) {
        mediaSearchQuery = ""
    }

    func mediaPanelViewDidRequestKeyboard(_ view: MediaPanelView) {
        feedbackController.suggestionAccepted()
        hideMediaPanel()
        refreshKeyboard()
    }

    func mediaPanelViewDidToggleSearchLanguage(_ view: MediaPanelView) {
        mediaSearchLanguage = mediaSearchLanguage.toggled
        feedbackController.suggestionAccepted()
        syncMediaSearchQuery()
        refreshSpaceCaption()
    }

    func mediaPanelViewDidBeginBackspace(_ view: MediaPanelView) {
        beginBackspacePress()
    }

    func mediaPanelViewDidEndBackspace(_ view: MediaPanelView) {
        endBackspacePress()
    }

    func mediaPanelView(_ view: MediaPanelView, feedbackForSuccess success: Bool) {
        feedbackController.suggestionAccepted()
    }
}

extension KeyboardViewController: VoiceKeyboardHost {
    var voiceHasFullAccess: Bool { hasFullAccess }
    var voiceInputAllowed: Bool { KeyboardFieldPolicy(traits: .init(proxy: textDocumentProxy)).allowsVoice }
    var voiceDocumentIdentifier: UUID? { KeyboardFieldTraits.documentIdentifier(for: textDocumentProxy) }

    var voiceDocument: TextDocumentEditing { documentEditor }

    func voiceWillBeginDictation() {
        commitActiveInputIfNeeded()
        resetCompositionBookkeeping()
    }

    func voicePerformTextUpdate(in documentIdentifier: UUID?, _ update: () -> Void) -> Bool {
        let transitioned = synchronizeHostInputTraits(forceRead: true)
        guard !transitioned, fieldPolicy.allowsVoice,
              documentIdentifier == nil || documentIdentifier == hostDocumentIdentifier else {
            refreshKeyboard()
            return false
        }
        performTextUpdate(update)
        refreshKeyboard()
        return true
    }

    func voiceMicStateDidChange(_ state: SuggestionMicControl.Mode) {
        suggestionBar.setMicButton(visible: voicePreferences.micButtonEnabled && fieldPolicy.allowsVoice, state: state)
    }

    /// Voice typing lives in the suggestion strip: the candidates give way to the
    /// live waveform and the keys stay exactly as they are.
    func voiceShowIndicator(_ phase: VoicePanelPhase?) {
        suggestionBar.setVoiceIndicator(phase)
        if phase == nil {
            refreshSuggestions()
        }
    }

    /// Keyboards may open their own containing app (App Review 4.4.1, confirmed by
    /// DTS). The supported route is the `UIApplication` in the responder chain. Its
    /// `open(_:options:completionHandler:)` is marked unavailable to extensions at
    /// compile time, so it is sent through the runtime: same object, same selector.
    func voiceOpenContainingApp(_ url: URL, completion: @escaping (Bool) -> Void) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: selector) {
                typealias OpenURL = @convention(c) (
                    AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?
                ) -> Void
                let open = unsafeBitCast(current.method(for: selector), to: OpenURL.self)
                let handler: @convention(block) (Bool) -> Void = { success in
                    DispatchQueue.main.async { completion(success) }
                }
                open(current, selector, url as NSURL, NSDictionary(), handler)
                return
            }
            responder = current.next
        }
        completion(false)
    }
}

private struct DocumentProxyEditor: TextDocumentEditing {
    let proxy: any UITextDocumentProxy

    // Every accessor below is a synchronous round-trip to the HOST app's process.
    // In DEBUG each one is timed and counted (see KeystrokeProfile) because the
    // reshape path can issue many per keypress.
    var contextBeforeInput: String? {
        #if DEBUG
        return KeystrokeProfile.shared.measureProxy(.context) { proxy.documentContextBeforeInput }
        #else
        return proxy.documentContextBeforeInput
        #endif
    }

    func insertText(_ text: String) {
        #if DEBUG
        defer { TypingTiming.shared.record("insert_return") }
        KeystrokeProfile.shared.measureProxy(.insert) { proxy.insertText(text) }
        #else
        proxy.insertText(text)
        #endif
    }

    func deleteBackward() {
        #if DEBUG
        defer { TypingTiming.shared.record("delete_return") }
        KeystrokeProfile.shared.measureProxy(.delete) { proxy.deleteBackward() }
        #else
        proxy.deleteBackward()
        #endif
    }
}

#if DEBUG
extension KeyboardViewController: KeyboardDebugCommandHandler {
    var canHandleDebugCommands: Bool {
        viewWillAppearWasCalled && viewIfLoaded?.window != nil
    }

    /// DEBUG-only. Drives the keyboard from the agentic control channel so tooling
    /// can switch keyboards, pages, and key materials without simulating touches.
    /// Compile-excluded from Release (see KeyboardDebugChannel).
    func handleDebugCommand(_ command: String, argument: String?) {
        switch command {
        case "timing":
            switch argument {
            case "on": TypingTiming.shared.start()
            case "off": TypingTiming.shared.stop()
            case "dump": TypingTiming.shared.dump()
            case "benchmark":
                let value = TypingTiming.shared.benchmark()
                lifecycleLog.notice("OBADH-TIMING benchmark disabled_ns=\(value.disabledNanosecondsPerCall, privacy: .public) enabled_ns=\(value.enabledNanosecondsPerCall, privacy: .public)")
            default: lifecycleLog.notice("OBADH-TIMING use timing:on|off|dump|benchmark")
            }
        case "voice":
            voice.debugShowPanel(argument)
        case "advance":
            // The public API the globe key calls — cycle to the next keyboard.
            advanceToNextInputMode()
        case "mode":
            switch argument {
            case "numbers": keyboardMode = .numbers
            case "symbols": keyboardMode = .symbols
            default: keyboardMode = .letters
            }
            shifted = false
            reloadKeyboardRows()
            refreshKeyboard()
        case "glass":
            guard let argument, let style = KeyboardGlassStyle(rawValue: argument) else {
                lifecycleLog.notice("OBADH-DEBUG glass: unknown style \(argument ?? "", privacy: .public)")
                return
            }
            KeyboardGlassStyle.current = style
            reloadKeyboardRows()
            refreshKeyboard()
        case "probe":
            // Mouse-free sim driving of the presentation probe overlay.
            keyboardPreferences.debugPresentationProbeEnabled = argument != "off"
            updatePresentationProbe()
        case "backdrop":
            // Structural test: does the system's container paint keyboard material
            // BEHIND our view? If it does, our own backdrop is redundant and is what
            // creates the band/strip seam; if it does not, we must keep painting it.
            keyboardBackgroundView.isHidden = argument == "off"
            lifecycleLog.notice("OBADH-DEBUG backdrop hidden=\(self.keyboardBackgroundView.isHidden)")
        case "ask":
            // Sizing investigation: force the asked height without touching what we
            // render, so sweeping it isolates how the system's container band
            // responds to the ask. `ask:0` restores the computed height.
            let value = CGFloat(argument.flatMap(Double.init) ?? 0)
            debugAskOverride = value > 0 ? value : nil
            lifecycleLog.notice("OBADH-DEBUG ask override=\(self.debugAskOverride.map { String(Int($0)) } ?? "none", privacy: .public)")
            updateKeyboardHeightConstraintIfReady()
            applyLayoutMetricsIfNeeded(force: true)
            view.setNeedsLayout()
        case "strip":
            // Force the strip height so band and strip can be varied independently
            // while measuring.
            switch argument {
            case "bandless", "fullzone": KeyboardTheme.debugFullZoneStrip = true
            case "banded": KeyboardTheme.debugFullZoneStrip = false
            default: break
            }
            metricsCache = nil
            updateKeyboardHeightConstraintIfReady()
            applyLayoutMetricsIfNeeded(force: true)
            refreshKeyboard()
        case "tap":
            // Inject keys through the exact production path so input behavior
            // (spaces, dari timing, composition) is scriptable on the simulator.
            // Comma-separated keys fire back-to-back within one poll — the quick
            // double-tap case: tap:space,space.
            guard let argument else { return }
            for name in argument.split(separator: ",") {
                if name == "space" {
                    handleKeyPress(.space)
                } else if name == "return" {
                    handleKeyPress(.returnKey)
                } else if name.count == 1 {
                    handleKeyPress(.character(String(name)))
                }
            }
        case "sym":
            // Press a SYMBOL key, which `tap` cannot: `tap` sends `.character`, so
            // it goes straight to the composer and bypasses the symbol routing
            // entirely — including the colon-joins-a-composition rule that makes
            // bisarga reachable. `sym::` is the colon key on the numbers page.
            if let argument, !argument.isEmpty {
                handleKeyPress(.symbol(.literal(argument)))
            }
        case "flick":
            // Drive the iPad flick through its real delegate path, which no other
            // command reaches: `tap` sends `.character` and `sym` sends `.symbol`,
            // but a flick resolves the secondary itself and routes through
            // endTouch. `flick:m` is a downward flick on the m key.
            if let argument, argument.count == 1 {
                keyboardTouchSurface(
                    keyboardTouchSurface,
                    didEnd: .character(argument),
                    flickedDown: true
                )
            }
        case "cursor":
            if let argument, let offset = Int(argument) {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
            }
        case "context":
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let after = textDocumentProxy.documentContextAfterInput ?? ""
            lifecycleLog.notice("OBADH-CONTEXT before=[\(before, privacy: .public)] after=[\(after, privacy: .public)]")
        case "autoinsert":
            keyboardPreferences.autoInsertTopCorrection = argument != "off"
        case "swipe":
            // `swipe:on` / `swipe:off` set the preference, since the simulator
            // cannot carry it over from the app. `swipe:<letters>` swipes a
            // straight path through those keys on the laid-out keyboard and
            // sends it down the production path from the finger's lift on.
            switch argument {
            case "on", "off":
                keyboardPreferences.swipeTypingEnabled = argument == "on"
                swipeTypingEnabled = argument == "on"
                refreshKeyboard()
            case let letters?:
                guard let geometry = SwipeKeyboardGeometry(rows: keyboardTouchSurface.keyRows) else { return }
                var points: [SwipePoint] = []
                let keys = letters.lowercased().utf8.filter { $0 >= 97 && $0 <= 122 }.map { geometry.centers[Int($0 - 97)] }
                for (index, key) in keys.enumerated() {
                    let steps = index == 0 ? 1 : 8
                    let previous = index == 0 ? key : keys[index - 1]
                    for step in 1...steps {
                        let position = previous + (key - previous) * (Float(step) / Float(steps))
                        points.append(SwipePoint(x: position.x, y: position.y, time: Float(points.count) / 60))
                    }
                }
                guard points.count > 1 else { return }
                keyboardTouchSurface(keyboardTouchSurface, didBeginSwipe: [points[0]])
                keyboardTouchSurface(keyboardTouchSurface, didContinueSwipe: Array(points.dropFirst()))
                keyboardTouchSurface(keyboardTouchSurface, didEndSwipe: points, fallbackKey: nil)
            default: break
            }
        case "pick":
            // Tap a suggestion slot through the real delegate path.
            if let argument, let index = Int(argument),
               composer.activeSuggestions.indices.contains(index) {
                suggestionBar(self.suggestionBar, didSelect: composer.activeSuggestions[index])
            }
        case "pickemoji":
            if let first = resolvedEmojiSuggestions().first {
                suggestionBar(self.suggestionBar, didSelectEmoji: first.display)
            }
        case "preview":
            // Show the key preview + pressed state programmatically so the parity
            // suite can capture the popover (a real touch cannot be scripted).
            if let argument, argument != "off",
               let button = keyButtons.first(where: { $0.previewText?.lowercased() == argument.lowercased() }) {
                button.isHighlighted = true
                showKeyPreview(for: button)
            } else {
                for button in keyButtons { button.isHighlighted = false }
                hideKeyPreview(animated: false)
                refreshKeyboard()
            }
        case "emoji":
            switch argument {
            case "close": hideEmojiPanel()
            default: showEmojiPanel()
            }
            refreshKeyboard()
        case "media":
            handleMediaDebugCommand(argument ?? "open")
        case "emojisearch":
            // Emoji search is entered by tapping the search field, which cannot be
            // scripted, so it was the one surface the capture matrix could not
            // reach — and it is where a real clipping bug was reported. Opens the
            // panel, enters search, and types the query through the production key
            // path: `emojisearch:smile`.
            showEmojiPanel()
            enterEmojiSearch()
            for character in argument ?? "" {
                handleEmojiSearchKeyPress(.character(String(character)))
            }
            refreshKeyboard()
        case "dump":
            lifecycleLog.notice("OBADH-DEBUG state build=\(AppBuildInfo.summary, privacy: .public) mode=\(String(describing: self.keyboardMode), privacy: .public) shifted=\(self.shifted) glass=\(KeyboardGlassStyle.current.rawValue, privacy: .public) appearance=\(self.traitCollection.userInterfaceStyle == .dark ? "dark" : "light", privacy: .public) size=\(NSCoder.string(for: self.view.bounds.size), privacy: .public) emojiPanel=\(self.showsEmojiPanel ? "shown" : "hidden") \(self.emojiPanelView.debugStateSummary, privacy: .public) mediaPanel=\(self.showsMediaPanel ? "shown" : "hidden") \(self.mediaPanelView?.debugStateSummary ?? "-", privacy: .public)")
        default:
            lifecycleLog.notice("OBADH-DEBUG unknown command=\(command, privacy: .public)")
        }
    }

    /// `media:<argument>` drives the GIF and sticker picker without touches:
    /// `fixtures` (or `fixtures=consent`, `fixtures=noaccess`) switches to the
    /// built-in stand-in for KLIPY and opens the panel; `open`, `close`, `gifs`,
    /// `stickers`, `recents`, `consent`, `search=<text>`, `enter`, `collapse`,
    /// `scroll=<0-100>`, `copy=<index>`, `mem`, and `sweep=<passes>`, which
    /// scrolls the whole grid back and forth and logs the peak footprint.
    private func handleMediaDebugCommand(_ argument: String) {
        let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "fixtures":
            let transport = MediaFixtureTransport()
            let suite = "org.unmukto.obadh.media.fixture"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            let preferences = MediaPreferences(defaults: defaults)
            preferences.onlineMediaEnabled = value != "consent"
            let access = value != "noaccess"
            mediaEnvironmentOverride = MediaEnvironment(
                isConfigured: true, hasFullAccess: { access },
                isEnabled: { preferences.onlineMediaEnabled }, enable: { preferences.onlineMediaEnabled = true },
                makeClient: { KlipyClient(appKey: "FIXTURE", customerID: preferences.customerID, version: "debug", transport: transport) },
                pasteboard: SystemMediaPasteboard(), recents: MediaRecentStore(defaults: defaults))
            closeMediaPanel()
            showMediaPanel()
        case "open": showMediaPanel()
        case "close": hideMediaPanel()
        case "gifs", "stickers", "recents": mediaPanelView?.debugSelectTab(parts[0])
        case "consent": mediaPanelView?.debugAcceptConsent()
        case "search":
            if !isMediaSearchActive { enterMediaSearch() }
            mediaSearchQuery = ""
            for character in value { handleEmojiSearchKeyPress(.character(String(character))) }
        case "enter": handleEmojiSearchKeyPress(.returnKey)
        case "collapse": collapseMediaSearch()
        case "scroll": mediaPanelView?.debugScroll(toFraction: CGFloat(Double(value) ?? 0) / 100, animated: true)
        case "copy": mediaPanelView?.debugCopy(index: Int(value) ?? 0)
        case "mem": break
        case "item":
            lifecycleLog.notice("OBADH-MEDIA item \(value, privacy: .public): \(self.mediaPanelView?.debugDescribeItem(Int(value) ?? 0) ?? "-", privacy: .public)")
            return
        case "lang":
            mediaSearchLanguage = mediaSearchLanguage.toggled
            syncMediaSearchQuery()
            refreshSpaceCaption()
        case "sweep":
            runMediaMemorySweep(passes: max(1, Int(value) ?? 3))
            return
        default:
            lifecycleLog.notice("OBADH-MEDIA unknown argument=\(argument, privacy: .public)")
        }
        updateKeyboardHeightConstraintIfReady()
        applyLayoutMetricsIfNeeded(force: true)
        refreshKeyboard()
        logMediaState("after \(parts[0])")
    }

    private func logMediaState(_ moment: String) {
        let megabyte = 1_048_576.0
        let footprint = Double(MemoryProbe.physicalFootprint()) / megabyte
        let headroom = Double(os_proc_available_memory()) / megabyte
        lifecycleLog.notice("OBADH-MEDIA \(moment, privacy: .public): footprint=\(footprint, format: .fixed(precision: 1), privacy: .public)MB headroom=\(headroom, format: .fixed(precision: 1), privacy: .public)MB shown=\(self.showsMediaPanel) fullAccess=\(self.hasFullAccess) height=\(Int(self.view.bounds.height)) \(self.mediaPanelView?.debugStateSummary ?? "-", privacy: .public)")
    }

    /// A long scroll session: end to end and back, `passes` times, pausing at
    /// each step long enough for tiles to load, decode and animate.
    private func runMediaMemorySweep(passes: Int) {
        Task { @MainActor [weak self] in
            var peak = 0.0, samples = 0
            let start = Double(MemoryProbe.physicalFootprint()) / 1_048_576
            for pass in 0..<passes {
                let steps = 40
                var passPeak = 0.0
                for step in 0...steps {
                    guard let self, self.showsMediaPanel else { return }
                    let fraction = CGFloat(step) / CGFloat(steps)
                    self.mediaPanelView?.debugScroll(toFraction: pass % 2 == 0 ? fraction : 1 - fraction, animated: true)
                    // Sampled several times per step: decoding peaks are brief.
                    for _ in 0..<7 {
                        try? await Task.sleep(for: .milliseconds(50))
                        passPeak = max(passPeak, Double(MemoryProbe.physicalFootprint()) / 1_048_576)
                    }
                    peak = max(peak, passPeak)
                    samples += 1
                }
                self?.logMediaState("sweep pass \(pass + 1)/\(passes) passPeak=\(String(format: "%.1f", passPeak))MB")
            }
            guard let self else { return }
            self.lifecycleLog.notice("OBADH-MEDIA sweep done: passes=\(passes) samples=\(samples) start=\(start, format: .fixed(precision: 1), privacy: .public)MB peak=\(peak, format: .fixed(precision: 1), privacy: .public)MB")
            self.logMediaState("sweep end")
        }
    }
}
#endif
