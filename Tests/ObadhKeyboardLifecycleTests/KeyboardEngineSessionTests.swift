import notify
import UIKit
import XCTest

/// The production controller with the real engine and models: word emoji taps,
/// next words in the host contexts the brief names, and the session kept in
/// step with cursor moves and edits. The engine is a fresh client per test, so
/// what one test learns never reaches another.
@MainActor
final class KeyboardEngineSessionTests: XCTestCase {
    private func make(
        _ proxy: SessionDocumentProxy = .init(),
        clock: @escaping @Sendable () -> UInt64 = ObadhEngineClient.systemTime
    ) throws -> (SessionKeyboardController, RecordingEngine) {
        let engine = RecordingEngine(clock: clock)
        SessionKeyboardController.nextEngine = engine
        let controller = SessionKeyboardController(proxy: proxy)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 414, height: 253)
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in controller.textWillChange(nil) }
        try settle(controller)
        return (controller, engine)
    }

    private func stored<T>(_ name: String, _ subject: Any) throws -> T {
        var mirror: Mirror? = Mirror(reflecting: subject)
        while let current = mirror {
            if let value = current.children.first(where: { $0.label == name || $0.label == "$__lazy_storage_$_" + name })?.value as? T {
                return value
            }
            mirror = current.superclassMirror
        }
        throw NSError(domain: "Missing test state: \(name)", code: 1)
    }

    /// Lets the engine queue finish and the main actor apply what it posted.
    private func settle(_ controller: KeyboardViewController) throws {
        let queue: DispatchQueue = try stored("engineQueue", controller)
        for _ in 0..<3 {
            queue.sync {}
            RunLoop.main.run(until: Date().addingTimeInterval(0.003))
        }
    }

    private func type(_ keys: String, _ controller: KeyboardViewController) throws {
        controller.handleDebugCommand("tap", argument: keys.map(String.init).joined(separator: ","))
        try settle(controller)
    }

    private func bar(_ controller: KeyboardViewController) throws -> (texts: [String], emojis: [String]) {
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        let suggestions: [KeyboardSuggestion] = try stored("suggestions", bar)
        let emojis: [EmojiSuggestion] = try stored("emojis", bar)
        return (suggestions.map(\.text), emojis.map(\.display))
    }

    private func tapEmoji(_ emoji: String, _ controller: KeyboardViewController) throws {
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        controller.suggestionBar(bar, didSelectEmoji: emoji)
        try settle(controller)
    }

    // MARK: Word emoji

    func testAWordsOwnEmojiReplacesTheOpenWordAndTeachesNothing() throws {
        let proxy = SessionDocumentProxy()
        let (controller, engine) = try make(proxy)
        let before = engine.base.exportStore()
        try type("rag", controller)
        XCTAssertEqual(proxy.text, "রাগ")
        let emoji = try XCTUnwrap(try bar(controller).emojis.first, "রাগ has emoji in the engine's map")
        try tapEmoji(emoji, controller)
        XCTAssertEqual(proxy.text, emoji, "The emoji takes the word's place, with no space")
        XCTAssertTrue(engine.learned.isEmpty, "The word was the emoji's query: nothing is learned")
        XCTAssertEqual(engine.base.exportStore(), before)
        XCTAssertTrue(try bar(controller).emojis.isEmpty, "Taking the offer ends it")
    }

    func testAPhraseEmojiFollowsThePhraseAndTheWordIsLearnedOnceAsTyped() throws {
        let proxy = SessionDocumentProxy()
        proxy.text = "শুভ "
        let (controller, engine) = try make(proxy)
        try type("kamona", controller)
        XCTAssertEqual(proxy.text, "শুভ কামনা")
        XCTAssertEqual(engine.base.wordEmoji(endingWith: "শুভ কামনা").words, 2)
        let emoji = try XCTUnwrap(try bar(controller).emojis.first)
        try tapEmoji(emoji, controller)
        XCTAssertEqual(proxy.text, "শুভ কামনা " + emoji, "The phrase stays and the emoji follows it")
        XCTAssertEqual(engine.learned.map(\.word), ["কামনা"], "Learned once")
        XCTAssertEqual(engine.learned.first?.event, .typed, "As typed")
        XCTAssertEqual(engine.learned.first?.committed, "শুভ ", "After the text before it")
    }

    func testAnEmojiPickedAfterACommitGoesInAtTheCaret() throws {
        let proxy = SessionDocumentProxy()
        let (controller, engine) = try make(proxy)
        try type("rag", controller)
        let offered = try bar(controller).emojis
        controller.handleDebugCommand("tap", argument: "space")
        try settle(controller)
        XCTAssertEqual(proxy.text, "রাগ ")
        XCTAssertEqual(try bar(controller).emojis, offered, "The committed word's emoji stay offered")
        let emoji = try XCTUnwrap(offered.first)
        try tapEmoji(emoji, controller)
        XCTAssertEqual(proxy.text, "রাগ " + emoji)
        XCTAssertEqual(engine.learned.map(\.word), ["রাগ"], "Only the commit taught anything")
    }

    // MARK: Next words

    /// After a newline, a danda or a full stop the bar shows obadh-lm's next
    /// words for the text before the cursor. At the field start, and in a host
    /// that gives no context, there is no text to follow, so the bar stays
    /// empty, as on the web (`KeyboardViewController.refreshSuggestionsBody`).
    func testNextWordsFollowTheTextBeforeTheCursorInEveryHostContext() throws {
        let contexts: [(text: String, exposes: Bool)] = [
            ("", true), ("আমি ভাত খাই\n", true), ("আমি ভাত খাই। ", true), ("I ate. ", true), ("আমি ", false),
        ]
        for context in contexts {
            let proxy = SessionDocumentProxy()
            proxy.text = context.text
            proxy.exposesContext = context.exposes
            let (controller, engine) = try make(proxy)
            controller.textWillChange(nil)
            controller.textDidChange(nil)
            try settle(controller)
            let hasText = context.exposes && context.text.contains { !$0.isWhitespace }
            let expected = hasText ? engine.base.nextWords(committed: context.text, limit: 3).map(\.text) : []
            XCTAssertEqual(try bar(controller).texts, expected, "\(context)")
            if hasText, context.text.unicodeScalars.contains(where: { $0.value >= 0x0980 && $0.value <= 0x09FF }) {
                XCTAssertFalse(expected.isEmpty, "obadh-lm has next words after \(context.text.debugDescription)")
            }
        }
    }

    func testTappingANextWordInsertsItAndLearnsItAsATap() throws {
        let proxy = SessionDocumentProxy()
        proxy.text = "আমি "
        let (controller, engine) = try make(proxy)
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        try settle(controller)
        let suggestions: [KeyboardSuggestion] = try stored("suggestions", try stored("suggestionBar", controller) as SuggestionBarView)
        let first = try XCTUnwrap(suggestions.first)
        controller.suggestionBar(try stored("suggestionBar", controller), didSelect: first)
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি " + first.text + " ")
        XCTAssertEqual(engine.learned.map(\.word), [first.text])
        XCTAssertEqual(engine.learned.first?.event, .tapped)
        XCTAssertEqual(engine.learned.first?.committed, "আমি ")
    }

    // MARK: The session follows the field

    func testACursorMoveAndAHostEditSyncTheSessionToTheTextBeforeTheCursor() throws {
        let proxy = SessionDocumentProxy()
        proxy.text = "আমি ভাত খাই"
        proxy.cursor = proxy.text.utf16.count
        let (controller, engine) = try make(proxy)
        engine.synced.removeAll()

        controller.selectionWillChange(nil)
        proxy.cursor = "আমি ".utf16.count
        controller.selectionDidChange(nil)
        try settle(controller)
        XCTAssertEqual(engine.synced.last, "আমি ")

        controller.textWillChange(nil)
        proxy.text = "তুমি ভাত খাও"
        proxy.cursor = proxy.text.utf16.count
        controller.textDidChange(nil)
        try settle(controller)
        XCTAssertEqual(engine.synced.last, "তুমি ভাত খাও")

        proxy.exposesContext = false
        controller.selectionWillChange(nil)
        controller.selectionDidChange(nil)
        try settle(controller)
        XCTAssertEqual(engine.synced.last, "", "A host that gives no context syncs to the empty text")
    }

    /// At 10 keys a second the next key comes 100 ms after a cursor move; the
    /// sync queued by the move must be done well before it.
    func testASyncAfterACursorMoveFinishesBeforeTheNextKey() throws {
        let client = ObadhEngineClient()
        client.openModel(in: Bundle(for: KeyboardViewController.self))
        let paragraph = String(repeating: "আমি আজ সকালে ভাত খেয়ে অফিসে গিয়েছিলাম। ", count: 40)
        var durations: [Double] = []
        for cut in stride(from: 8, to: paragraph.count, by: max(1, paragraph.count / 60)) {
            let before = String(paragraph.prefix(cut))
            let start = CACurrentMediaTime()
            client.sync(committed: before)
            durations.append((CACurrentMediaTime() - start) * 1000)
        }
        durations.sort()
        let p99 = durations[min(durations.count - 1, Int(Double(durations.count) * 0.99))]
        print("OBADH-SYNC-MS n=\(durations.count) p50=\(durations[durations.count / 2]) p99=\(p99) max=\(durations.last ?? 0)")
        XCTAssertLessThan(p99, 100)
    }

    // MARK: Words past the engine's bound

    private func backspace(_ controller: KeyboardViewController) throws {
        let surface = KeyboardTouchSurfaceView()
        controller.keyboardTouchSurface(surface, didBegin: .backspace)
        controller.keyboardTouchSurface(surface, didEnd: .backspace, flickedDown: false)
        try settle(controller)
    }

    private func space(_ controller: KeyboardViewController) throws {
        controller.handleDebugCommand("tap", argument: "space")
        try settle(controller)
    }

    /// `obadh_transliterate_keys` answers nothing past 64 scalars. The word
    /// keeps its literal at any length, is never ranked, and space commits it.
    func testAWordPastTheEnginesBoundKeepsItsLiteralAndSpaceCommitsIt() throws {
        for length in [65, 100, 300] {
            let (controller, engine) = try make()
            let keys = String(String(repeating: "ha", count: length).prefix(length))
            try type(keys, controller)
            let composer: KeyboardComposer = try stored("composer", controller)
            let literal = engine.base.transliterate(keys)
            XCTAssertTrue(literal.hasPrefix("হাহা"), "\(length)")
            XCTAssertEqual(composer.preview, literal, "\(length)")
            XCTAssertEqual(controller.proxy.text, literal, "\(length): the field shows the word")
            XCTAssertEqual(try bar(controller).texts, [literal], "\(length): the literal alone")
            XCTAssertTrue(engine.ranked.allSatisfy(PreeditBound.contains), "\(length): no ranking past the bound")
            try space(controller)
            XCTAssertEqual(controller.proxy.text, literal + " ", "\(length)")
        }
    }

    func testBackspacingBackUnderTheBoundRanksTheWordAgain() throws {
        let (controller, engine) = try make()
        let keys = String(repeating: "ha", count: 33)
        try type(keys, controller)
        XCTAssertFalse(engine.ranked.contains(keys))
        try backspace(controller)
        try backspace(controller)
        let composer: KeyboardComposer = try stored("composer", controller)
        let under = String(keys.prefix(64))
        XCTAssertEqual(composer.romanBuffer, under)
        XCTAssertEqual(composer.preview, engine.base.literal(forKeys: under))
        XCTAssertEqual(controller.proxy.text, composer.preview)
        XCTAssertEqual(engine.ranked.last, under, "Within the bound the word is ranked again")
        let expected = composer.commitText
        XCTAssertFalse(expected.isEmpty)
        try space(controller)
        XCTAssertEqual(controller.proxy.text, expected + " ")
    }

    /// Past the bound the literal comes from `obadh_transliterate` after the
    /// khanda-ta escape; within it that path gives what the bounded call gives.
    func testTheUnboundedLiteralIsTheBoundedOne() {
        let engine = ObadhEngineClient()
        for keys in ["ami", "utqpol", "Tq", "tq", "tqq", "sotq", "bidyutq", "tqtq", "Ami TOmake", "kotha bolo",
                     String(repeating: "ha", count: 32)] {
            XCTAssertTrue(PreeditBound.contains(keys))
            XCTAssertFalse(engine.literal(forKeys: keys).isEmpty, keys)
            XCTAssertEqual(engine.transliterate(PreeditBound.escaped(keys)), engine.literal(forKeys: keys), keys)
        }
        let long = String(repeating: "utqpol", count: 20)
        XCTAssertFalse(PreeditBound.contains(long))
        XCTAssertEqual(engine.literal(forKeys: long), engine.transliterate(PreeditBound.escaped(long)))
        XCTAssertTrue(engine.literal(forKeys: long).contains("ৎ"), "The escape applies past the bound")
    }

    // MARK: What reaches the engine

    /// A password field's text never reaches the engine: no sync, ranking,
    /// next words or learning, and no call is handed any of its text.
    func testAPasswordFieldNeverReachesTheEngine() throws {
        let proxy = SessionDocumentProxy()
        proxy.isSecureTextEntry = true
        proxy.text = "hunter2 "
        let (controller, engine) = try make(proxy)
        engine.forget()
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        try type("secret", controller)
        try space(controller)
        try type("pass", controller)
        try backspace(controller)
        controller.selectionWillChange(nil)
        proxy.cursor = 3
        controller.selectionDidChange(nil)
        try settle(controller)
        XCTAssertEqual(proxy.text, "hunter2 secret pas")
        XCTAssertEqual(engine.synced, [])
        XCTAssertEqual(engine.ranked, [])
        XCTAssertEqual(engine.nextWordContexts, [])
        XCTAssertEqual(engine.learned, [])
        XCTAssertFalse(engine.texts.contains { $0.contains("hunter") || $0.contains("secret") || $0.contains("pas") },
                       "\(engine.texts)")
    }

    /// A name field is read as in 1.1: the session follows it and next words
    /// are offered after it. It is not ranked (correction is off for names,
    /// so the bar shows the literal) and teaches the engine nothing.
    func testANameFieldIsReadButNeitherRankedNorLearnedFrom() throws {
        let proxy = SessionDocumentProxy()
        proxy.textContentType = .name
        proxy.text = "আমি "
        let (controller, engine) = try make(proxy)
        engine.forget()
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        XCTAssertEqual(engine.synced, ["আমি "], "The session follows the field")
        try type("rohim", controller)
        XCTAssertEqual(try bar(controller).texts.first, controller.proxy.text.components(separatedBy: " ").last,
                       "The literal leads the bar")
        try space(controller)
        let text = proxy.text
        XCTAssertTrue(text.hasPrefix("আমি "))
        XCTAssertGreaterThan(text.count, "আমি ".count)
        XCTAssertEqual(engine.ranked, [], "No ranking in a name field, as in 1.1")
        XCTAssertEqual(engine.learned, [], "Nothing is learned from a name")
        XCTAssertEqual(engine.nextWordContexts.last, text, "Next words follow the name")
        XCTAssertFalse(try bar(controller).texts.isEmpty, "Next words are offered")
    }

    // MARK: Swipe

    /// Lets a swipe's decode finish and the main actor apply it.
    private func finishSwipe(_ controller: KeyboardViewController) throws {
        let session: SwipeTypingSession = try stored("swipeSession", controller)
        session.finishPending()
        try settle(controller)
    }

    /// A swipe is read after the field's text. When the next swipe changes
    /// the word before it, what the first reading taught is taken back and
    /// the reading that replaces it is learned the same way.
    func testALookBackChangeUnlearnsTheFirstReadingAndLearnsItsReplacement() throws {
        let proxy = SessionDocumentProxy()
        let (controller, engine) = try make(proxy)
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in KeyboardPreferences().swipeTypingEnabled = saved }
        engine.forget()
        controller.handleDebugCommand("swipe", argument: "sara")
        try finishSwipe(controller)
        XCTAssertEqual(proxy.text, "সারা ")
        XCTAssertEqual(engine.scoredContexts, [], "An empty field is read by the decoder alone")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try finishSwipe(controller)
        XCTAssertEqual(proxy.text, "সাড়া দিয়েছে ")
        XCTAssertEqual(engine.scoredContexts.first, "সারা ", "Read after the text before the cursor")
        XCTAssertEqual(engine.learned, [
            .init(committed: "", word: "সারা", event: .automaticKept),
            .init(committed: "", word: "সাড়া", event: .automaticKept),
            .init(committed: "সাড়া ", word: "দিয়েছে", event: .automaticKept)
        ])
        XCTAssertEqual(engine.unlearned, 1, "The first reading's receipt is taken back")
    }

    /// The next finger-up can come before the swipe before it is decoded.
    /// That swipe goes in first, so the next one is read after it and
    /// look-back still weighs it.
    func testASwipeEndingBeforeTheOneBeforeIsDecodedIsReadAfterIt() throws {
        let proxy = SessionDocumentProxy()
        let (controller, engine) = try make(proxy)
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in KeyboardPreferences().swipeTypingEnabled = saved }
        engine.forget()
        controller.handleDebugCommand("swipe", argument: "sara")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try finishSwipe(controller)
        XCTAssertEqual(engine.scoredContexts.first, "সারা ", "Read after the swipe before it")
        XCTAssertEqual(proxy.text, "সাড়া দিয়েছে ")
    }

    /// While the finger is down, the engine queue prepares every text the
    /// finger-up reads the swipe after: the look-back ones first, the swipe's
    /// own last, so the engine holds it and keeps the others.
    func testASwipePreparesTheContextsItsFingerUpReadsWhileTheFingerIsDown() throws {
        let proxy = SessionDocumentProxy()
        let (controller, engine) = try make(proxy)
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in KeyboardPreferences().swipeTypingEnabled = saved }
        engine.forget()
        controller.handleDebugCommand("swipe", argument: "sara")
        try finishSwipe(controller)
        XCTAssertEqual(engine.preparedContexts, [], "An empty field has no context to prepare")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try finishSwipe(controller)
        XCTAssertEqual(proxy.text, "সাড়া দিয়েছে ")
        XCTAssertEqual(engine.preparedContexts.last, "সারা ")
        XCTAssertGreaterThan(engine.preparedContexts.count, 1, "The look-back's contexts are prepared too")
        XCTAssertEqual(engine.preparedContexts.sorted(), engine.scoredContexts.sorted())
    }

    /// A key touched while the finger is still down goes first: the
    /// preparation the engine queue has not started is dropped.
    func testAKeyTouchedDuringASwipeDropsItsPreparation() throws {
        let proxy = SessionDocumentProxy()
        proxy.text = "আমি "
        let (controller, engine) = try make(proxy)
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in KeyboardPreferences().swipeTypingEnabled = saved }
        engine.forget()
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let queue: DispatchQueue = try stored("engineQueue", controller)
        // The engine queue is busy until the key's touch-down.
        queue.suspend()
        controller.keyboardTouchSurface(surface, didBeginSwipe: [SwipePoint(x: 40, y: 80, time: 0)])
        controller.keyboardTouchSurface(surface, didBegin: .character("k"))
        queue.resume()
        controller.keyboardTouchSurfaceDidCancelSwipe(surface)
        controller.keyboardTouchSurface(surface, didEnd: .character("k"), flickedDown: false)
        try settle(controller)
        XCTAssertEqual(engine.preparedContexts, [])
        XCTAssertEqual(proxy.text, "আমি ক")
    }

    /// A host can name the next field while the proxy still describes the one
    /// being left (here a password field). Nothing syncs until the change
    /// lands, so the first sync in the next field reads that field, and the
    /// appearance syncs the settled field too.
    func testTheFirstSyncInTheNextFieldReadsThatField() throws {
        let proxy = SessionDocumentProxy()
        proxy.isSecureTextEntry = true
        proxy.text = "hunter2"
        let (controller, engine) = try make(proxy)
        engine.forget()
        proxy.documentIdentifier = UUID()
        proxy.isSecureTextEntry = false
        controller.textWillChange(nil)
        try settle(controller)
        XCTAssertEqual(engine.synced, [], "Nothing syncs before the change lands")
        proxy.text = "নতুন "
        controller.textDidChange(nil)
        try settle(controller)
        XCTAssertEqual(engine.synced, ["নতুন "])

        engine.forget()
        let next = SessionDocumentProxy()
        next.text = "অন্য মাঠ "
        controller.proxy = next
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
        try settle(controller)
        XCTAssertEqual(engine.synced, ["অন্য মাঠ "])
        XCTAssertFalse(engine.texts.contains { $0.contains("hunter") })
    }

    // MARK: A clear from the app

    /// The app clears and posts a Darwin notification; a running keyboard
    /// handles it on its sync's queue and drops what it learned.
    func testAClearFromTheAppReachesARunningKeyboard() throws {
        let (controller, engine) = try make()
        try type("ami", controller)
        try space(controller)
        XCTAssertFalse(engine.learned.isEmpty)
        let store = try XCTUnwrap(SessionKeyboardController.lastStore)
        XCTAssertEqual(store.requestClear(), .cleared(1))
        notify_post(PersonalStore.clearedNotification)
        let deadline = Date().addingTimeInterval(5)
        while engine.base.generation < 1, Date() < deadline { try settle(controller) }
        XCTAssertEqual(engine.base.generation, 1, "The keyboard honoured the clear")
    }

    // MARK: Asking the host

    /// In a literal field every key starts a word. The text around it is for
    /// the engine, which reads only fields Obadh composes Bangla in, so a
    /// letter there asks the host for nothing; as in 1.1, only a key that may
    /// start a smiley reads what is before it.
    func testALetterInALiteralFieldAsksTheHostForNothing() throws {
        for kind: UIKeyboardType in [.emailAddress, .URL, .asciiCapable] {
            let proxy = SessionDocumentProxy()
            proxy.keyboardType = kind
            proxy.text = "name"
            let (controller, engine) = try make(proxy)
            engine.forget()
            proxy.forgetReads()
            try type("abcdefgh", controller)
            XCTAssertEqual(proxy.text, "nameabcdefgh")
            XCTAssertEqual(proxy.contextReads, 0, "\(kind.rawValue)")
            XCTAssertTrue(engine.synced.isEmpty && engine.ranked.isEmpty, "The engine reads nothing here")
        }
        let proxy = SessionDocumentProxy()
        proxy.keyboardType = .asciiCapable
        proxy.text = "hi "
        let (controller, _) = try make(proxy)
        proxy.forgetReads()
        try type(":", controller)
        XCTAssertGreaterThan(proxy.contextReads, 0, "A colon may start a smiley: what is before it decides")
    }

    // MARK: Two controllers, one engine

    private func second(sharing engine: RecordingEngine) throws -> SessionKeyboardController {
        SessionKeyboardController.nextEngine = engine
        // In the keyboard every controller's store is the App Group's one.
        SessionKeyboardController.nextStore = SessionKeyboardController.lastStore
        defer { SessionKeyboardController.nextStore = nil }
        let controller = SessionKeyboardController(proxy: SessionDocumentProxy())
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 414, height: 253)
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in controller.textWillChange(nil) }
        try settle(controller)
        return controller
    }

    private func show(_ controller: KeyboardViewController, _ visible: Bool) throws {
        controller.beginAppearanceTransition(visible, animated: false)
        controller.endAppearanceTransition()
        try settle(controller)
    }

    /// iOS can make a second controller while the first holds learning it
    /// has not saved yet (saves wait two seconds). Both use the process's one
    /// engine and its one sync: the second controller's load imports nothing,
    /// so the first one's save writes everything it learned.
    func testASecondControllerKeepsWhatTheFirstLearnedAndHasNotSaved() throws {
        let (first, engine) = try make()
        let store = try XCTUnwrap(SessionKeyboardController.lastStore)
        let url = try XCTUnwrap(store.storeURL)
        try show(first, true)
        try type("ami", first)
        try space(first)
        try show(first, false)
        let saved = try Data(contentsOf: url)
        XCTAssertEqual(saved, engine.base.exportStore(), "আমি is saved")

        try show(first, true)
        try type("vat", first)
        try space(first)
        let learned = engine.base.exportStore()
        XCTAssertNotEqual(learned, saved, "ভাত is learned and not saved yet")

        let second = try second(sharing: engine)
        XCTAssertEqual(engine.imports, 0, "The store was loaded once, when it was empty")
        XCTAssertEqual(engine.base.exportStore(), learned, "The second controller replaced nothing")
        let firstSync: PersonalSync = try stored("personalSync", first)
        let secondSync: PersonalSync = try stored("personalSync", second)
        XCTAssertTrue(firstSync === secondSync, "One sync for the engine")

        try show(first, false)
        XCTAssertEqual(try Data(contentsOf: url), learned, "The save holds আমি and ভাত")
    }

    /// The app's clear reaches both controllers through their one sync, and
    /// neither saves anything it cleared.
    func testAClearReachesBothControllersAndNothingClearedIsSaved() throws {
        let (first, engine) = try make()
        let store = try XCTUnwrap(SessionKeyboardController.lastStore)
        try show(first, true)
        try type("ami", first)
        try space(first)
        let second = try second(sharing: engine)
        try show(second, true)
        try type("vat", second)
        try space(second)
        XCTAssertEqual(engine.learned.count, 2)

        XCTAssertEqual(store.requestClear(), .cleared(1))
        notify_post(PersonalStore.clearedNotification)
        let deadline = Date().addingTimeInterval(5)
        while engine.base.generation < 1, Date() < deadline { try settle(first) }
        XCTAssertEqual(engine.base.generation, 1)
        try show(first, false)
        try show(second, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path),
                       "Nothing learned before the clear is written again")
    }

    /// A clear whose notification never came applies from the marker when
    /// the other controller appears, and nothing older is written again.
    func testAMarkerRaisedWhileAwayAppliesToWhicheverControllerAppears() throws {
        let (first, engine) = try make()
        let store = try XCTUnwrap(SessionKeyboardController.lastStore)
        try show(first, true)
        try type("ami", first)
        try space(first)
        try show(first, false)
        let second = try second(sharing: engine)
        XCTAssertEqual(store.requestClear(), .cleared(1))
        try show(second, true)
        XCTAssertEqual(engine.base.generation, 1, "The marker applied on appearance")
        try show(second, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.storeURL).path))
    }

    /// Without an App Group container nothing of the app's reaches the
    /// keyboard but the notification. The sync observes it once however many
    /// controllers ask, and clears what it holds in memory.
    func testWithoutAContainerTheNotificationClearsMemoryOnce() throws {
        SessionKeyboardController.nextStore = PersonalStore(directory: nil, placement: .memory)
        defer { SessionKeyboardController.nextStore = nil }
        let (first, engine) = try make()
        let second = try second(sharing: engine)
        try show(second, true)
        try type("ami", second)
        try space(second)
        let sync: PersonalSync = try stored("personalSync", first)
        XCTAssertEqual(sync.state, .ready)
        XCTAssertEqual(sync.store.placement, .memory)
        XCTAssertTrue(sync.summary.contains("clear=notification-memory"), sync.summary)
        XCTAssertGreaterThan(engine.base.exportStore().count, emptyStore(at: 0).count, "আমি is learned")

        notify_post(PersonalStore.clearedNotification)
        let deadline = Date().addingTimeInterval(5)
        while engine.base.generation < 1, Date() < deadline { try settle(first) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(engine.base.generation, 1, "Cleared once, not once per controller")
        XCTAssertEqual(engine.base.exportStore().count, emptyStore(at: 1).count, "Nothing learned is left")
    }

    /// What a store holds with nothing learned, at `generation`. Two such
    /// exports differ in their bytes, so tests compare sizes.
    private func emptyStore(at generation: UInt64) -> Data {
        let client = ObadhEngineClient()
        client.openModel(in: Bundle(for: KeyboardViewController.self))
        client.clear(generation: generation)
        return client.exportStore()
    }

    // MARK: A held space's prefetch

    /// Romanised sentences typed in the prefetch tests.
    private static let sentences = [
        "ami ajke office e jabo na", "tumi kemon acho", "amar bari dhakay", "bhat kheye ghumabo",
        "kalke onek brishti hoyeche", "ei boi ta onek valo", "amra sobai mile khelbo", "ma amake dakche",
        "rastay onek jam", "shuvo jonmodin bondhu",
    ]

    /// Two controllers with engines on one fixed time, so what they learn
    /// weighs the same in both.
    private func pair() throws -> (tapped: (SessionKeyboardController, RecordingEngine),
                                   held: (SessionKeyboardController, RecordingEngine)) {
        let time: UInt64 = 1_800_000_000
        return (try make(clock: { time }), try make(clock: { time }))
    }

    private static func key(_ character: Character) -> KeyboardKey {
        character == " " ? .space : .character(String(character))
    }

    /// Keys through the press handler alone, as the debug channel taps them:
    /// nothing at touch-down, so no prefetch.
    private func tap(_ keys: String, _ controller: KeyboardViewController) throws {
        for character in keys {
            controller.handleDebugCommand("tap", argument: character == " " ? "space" : String(character))
            try settle(controller)
        }
    }

    /// Keys as touches: the touch-down, the engine queue left to finish what
    /// it asked (a held space's prefetch), then the release.
    private func press(_ keys: String, _ controller: KeyboardViewController) throws {
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        for character in keys {
            controller.keyboardTouchSurface(surface, didBegin: Self.key(character))
            try settle(controller)
            controller.keyboardTouchSurface(surface, didEnd: Self.key(character), flickedDown: false)
            try settle(controller)
        }
    }

    /// A held space asks for the next words after the text its release
    /// leaves, and the release asks again: the bar after every key, every
    /// ranking's bytes and the text typed are those of spaces that asked
    /// nothing while held.
    func testAHeldSpacesPrefetchLeavesEveryBarAsATappedSpaceDoes() throws {
        let (tapped, held) = try pair()
        var spaces = 0
        for sentence in Self.sentences {
            for character in sentence + " " {
                try tap(String(character), tapped.0)
                try press(String(character), held.0)
                let label = "\(sentence) after \(tapped.0.proxy.text.debugDescription)"
                XCTAssertEqual(try bar(held.0).texts, try bar(tapped.0).texts, label)
                XCTAssertEqual(try bar(held.0).emojis, try bar(tapped.0).emojis, label)
                if character == " " { spaces += 1 }
            }
        }
        XCTAssertEqual(held.0.proxy.text, tapped.0.proxy.text)
        XCTAssertEqual(held.1.rankings, tapped.1.rankings, "Every ranking's bytes")
        XCTAssertGreaterThan(tapped.1.rankings.count, spaces)
        // Each space asked once held and once released, after the same text.
        let asked = tapped.1.nextWordContexts
        XCTAssertEqual(asked.count, spaces)
        XCTAssertEqual(held.1.nextWordContexts, asked.flatMap { [$0, $0] })
    }

    /// A prefetch that ran and was then cancelled leaves the session where
    /// the next ranking reads the open word as if it had never run.
    func testAPrefetchTheFingerCancelsChangesNoRankingAfterIt() throws {
        let (tapped, held) = try pair()
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", held.0)
        try tap("ami", tapped.0)
        try press("ami", held.0)
        held.1.forget()
        tapped.1.forget()
        // The space goes down and its prefetch runs; the finger then slides
        // onto o and lifts there.
        held.0.keyboardTouchSurface(surface, didBegin: .space)
        try settle(held.0)
        XCTAssertEqual(held.1.nextWordContexts, ["আমি "])
        held.0.keyboardTouchSurface(surface, didMoveTo: .character("o"))
        held.0.keyboardTouchSurface(surface, didEnd: .character("o"), flickedDown: false)
        try settle(held.0)
        try tap("o", tapped.0)
        XCTAssertEqual(held.1.rankings, tapped.1.rankings, "The next key's ranking")
        XCTAssertEqual(try bar(held.0).texts, try bar(tapped.0).texts)
        for character in " ke bolbo" {
            try tap(String(character), tapped.0)
            try press(String(character), held.0)
            XCTAssertEqual(try bar(held.0).texts, try bar(tapped.0).texts, tapped.0.proxy.text)
        }
        XCTAssertEqual(held.0.proxy.text, "আমিও কে বলব")
        XCTAssertEqual(held.0.proxy.text, tapped.0.proxy.text)
        XCTAssertEqual(held.1.rankings, tapped.1.rankings)
    }

    /// Whatever ends a held space without a space drops a prefetch the
    /// engine queue has not started, and so does the release, whose own
    /// query then runs alone.
    func testEveryWayAHeldSpaceEndsDropsAPrefetchNotStarted() throws {
        let endings: [(String, (SessionKeyboardController, KeyboardTouchSurfaceView) -> Void)] = [
            ("a slide off the space bar", { controller, surface in
                controller.keyboardTouchSurface(surface, didMoveTo: .character("o"))
                controller.keyboardTouchSurface(surface, didEnd: .character("o"), flickedDown: false)
            }),
            ("the space bar's cursor drag", { controller, surface in
                controller.keyboardTouchSurfaceDidBeginCursorDrag(surface)
                controller.keyboardTouchSurfaceDidEndCursorDrag(surface)
            }),
            ("another key's touch", { controller, surface in
                controller.keyboardTouchSurface(surface, didBegin: .character("k"))
                controller.keyboardTouchSurface(surface, didEnd: .character("k"), flickedDown: false)
            }),
            ("a change in the field", { controller, _ in
                controller.textWillChange(nil)
                controller.proxy.text = "নতুন "
                controller.textDidChange(nil)
            }),
            ("a cancelled touch", { controller, surface in
                controller.keyboardTouchSurfaceDidCancel(surface)
            }),
        ]
        for (name, ending) in endings {
            let (controller, engine) = try make()
            let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
            let queue: DispatchQueue = try stored("engineQueue", controller)
            try tap("ami", controller)
            engine.forget()
            queue.suspend()
            controller.keyboardTouchSurface(surface, didBegin: .space)
            ending(controller, surface)
            queue.resume()
            try settle(controller)
            XCTAssertFalse(engine.nextWordContexts.contains("আমি "), name)
        }
        let (controller, engine) = try make()
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let queue: DispatchQueue = try stored("engineQueue", controller)
        try tap("ami", controller)
        engine.forget()
        queue.suspend()
        controller.keyboardTouchSurface(surface, didBegin: .space)
        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
        queue.resume()
        try settle(controller)
        XCTAssertEqual(engine.nextWordContexts, ["আমি "], "The release's own query, once")
        XCTAssertFalse(try bar(controller).texts.isEmpty)
    }

    /// A space touched before its word's ranking arrives cannot tell what
    /// the auto-insert gate will commit, so it asks nothing until the
    /// ranking lands while it is still held, and nothing at all if it is
    /// released first.
    func testASpaceTouchedBeforeTheWordsRankingWaitsForIt() throws {
        let (controller, engine) = try make()
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let queue: DispatchQueue = try stored("engineQueue", controller)
        queue.suspend()
        controller.handleDebugCommand("tap", argument: "a,m,i")
        controller.keyboardTouchSurface(surface, didBegin: .space)
        let prefetch: DispatchWorkItem? = try stored("nextWordsPrefetch", controller)
        XCTAssertNil(prefetch, "Nothing is asked before the ranking")
        queue.resume()
        try settle(controller)
        XCTAssertEqual(engine.nextWordContexts, ["আমি "], "Asked once the ranking arrived")
        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
        try settle(controller)
        XCTAssertEqual(engine.nextWordContexts, ["আমি ", "আমি "])

        engine.forget()
        queue.suspend()
        controller.handleDebugCommand("tap", argument: "t,u,m,i")
        controller.keyboardTouchSurface(surface, didBegin: .space)
        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
        queue.resume()
        try settle(controller)
        XCTAssertEqual(engine.nextWordContexts, ["আমি তুমি "], "Released first: the release's query alone")
    }

    /// A swipe's finger-up reads the contexts prepared while its finger was
    /// down, and the engine keeps four. A space touched while a swipe is read
    /// asks nothing (its release types the swipe's word first), so no
    /// prefetch lands between a swipe's preparation and its finger-up. A
    /// prefetch made before a swipe began is queued ahead of that swipe's
    /// preparation, whose contexts are then the latest the engine holds.
    func testASpaceTouchedWhileASwipeIsReadAsksNothing() throws {
        let proxy = SessionDocumentProxy()
        proxy.text = "আমি "
        let (controller, engine) = try make(proxy)
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in KeyboardPreferences().swipeTypingEnabled = saved }
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let queue: DispatchQueue = try stored("engineQueue", controller)
        try tap("ke", controller)
        engine.forget()
        queue.suspend()
        controller.handleDebugCommand("swipe", argument: "bolo")
        controller.keyboardTouchSurface(surface, didBegin: .space)
        let prefetch: DispatchWorkItem? = try stored("nextWordsPrefetch", controller)
        XCTAssertNil(prefetch)
        queue.resume()
        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
        try settle(controller)
        XCTAssertFalse(engine.nextWordContexts.contains("আমি কে "), "Only the text after the swiped word is asked")
        XCTAssertTrue(proxy.text.hasPrefix("আমি কে "), proxy.text)
        XCTAssertFalse(engine.scoredContexts.isEmpty, "The swipe was read in context")
    }
}

/// The production controller with a recording engine.
@MainActor
private final class SessionKeyboardController: KeyboardViewController {
    static var nextEngine: RecordingEngine?
    /// The store the next sync is made over; an isolated directory when nil.
    static var nextStore: PersonalStore?
    /// The store the last controller made, so a test can clear it as the app does.
    static var lastStore: PersonalStore?
    var proxy: SessionDocumentProxy
    init(proxy: SessionDocumentProxy) { self.proxy = proxy; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Unused") }
    override var textDocumentProxy: any UITextDocumentProxy { proxy }
    override class func makeEngine() -> KeyboardEngine { nextEngine ?? RecordingEngine() }
    override class func makePersonalStore() -> PersonalStore {
        let store = nextStore ?? IsolatedPersonalData.store()
        lastStore = store
        return store
    }
}

/// A fresh engine client that records the session and learning calls it
/// passes on, and every text any call is handed.
private final class RecordingEngine: KeyboardEngine, @unchecked Sendable {
    struct Learned: Equatable { let committed: String; let word: String; let event: LearnEvent }

    let base: ObadhEngineClient
    private let lock = NSLock()
    private var syncedStorage: [String] = []
    private var learnedStorage: [Learned] = []
    private var rankedStorage: [String] = []
    private var rankingStorage: [RankedCandidates] = []
    private var nextWordStorage: [String] = []
    private var scoredStorage: [String] = []
    private var preparedStorage: [String] = []
    private var unlearnedStorage = 0
    private var importStorage = 0
    private var textStorage: [String] = []

    var synced: [String] {
        get { lock.withLock { syncedStorage } }
        set { lock.withLock { syncedStorage = newValue } }
    }
    var learned: [Learned] { lock.withLock { learnedStorage } }
    /// The keys of every ranking asked for.
    var ranked: [String] { lock.withLock { rankedStorage } }
    /// Every ranking's answer, in order.
    var rankings: [RankedCandidates] { lock.withLock { rankingStorage } }
    /// The text before the caret of every next-word query.
    var nextWordContexts: [String] { lock.withLock { nextWordStorage } }
    /// The text every swipe's candidates were scored after.
    var scoredContexts: [String] { lock.withLock { scoredStorage } }
    /// The texts prepared for a swipe's finger-up, in order.
    var preparedContexts: [String] { lock.withLock { preparedStorage } }
    /// How many receipts were taken back.
    var unlearned: Int { lock.withLock { unlearnedStorage } }
    /// Every text handed to any call, in order.
    var texts: [String] { lock.withLock { textStorage } }
    /// How many snapshots were imported into the personal store.
    var imports: Int { lock.withLock { importStorage } }
    func noteImport() { lock.withLock { importStorage += 1 } }

    init(clock: @escaping @Sendable () -> UInt64 = ObadhEngineClient.systemTime) {
        base = ObadhEngineClient(clock: clock)
    }

    func forget() {
        lock.withLock {
            syncedStorage = []; learnedStorage = []; rankedStorage = []; rankingStorage = []
            nextWordStorage = []; textStorage = []
            scoredStorage = []; preparedStorage = []; unlearnedStorage = 0
        }
    }

    private func saw(_ values: String...) { lock.withLock { textStorage += values } }

    func literal(forKeys keys: String) -> String { saw(keys); return base.literal(forKeys: keys) }
    func smiley(_ keys: String) -> SmileyMatch { saw(keys); return base.smiley(keys) }
    func detailed(keys: String, limit: Int) -> [DetailedCorrection] {
        saw(keys)
        return base.detailed(keys: keys, limit: limit)
    }
    func wordEmoji(endingWith text: String) -> WordEmojiMatch { saw(text); return base.wordEmoji(endingWith: text) }
    func openModel(in bundle: Bundle) -> ModelParts { base.openModel(in: bundle) }
    var parts: ModelParts { base.parts }
    func transliterate(_ text: String) -> String { saw(text); return base.transliterate(text) }
    func rank(committed: String, keys: String, gateLimit: Int) -> RankedCandidates {
        saw(committed, keys)
        let ranking = base.rank(committed: committed, keys: keys, gateLimit: gateLimit)
        lock.withLock { rankedStorage.append(keys); rankingStorage.append(ranking) }
        return ranking
    }
    func nextWords(committed: String, limit: Int) -> [NextWord] {
        saw(committed)
        lock.withLock { nextWordStorage.append(committed) }
        return base.nextWords(committed: committed, limit: limit)
    }
    func score(committed: String, words: [String]) -> [WordScore] {
        saw(committed)
        lock.withLock { scoredStorage.append(committed) }
        return base.score(committed: committed, words: words)
    }
    func sync(committed: String) {
        saw(committed)
        lock.withLock { syncedStorage.append(committed) }
        base.sync(committed: committed)
    }
    func prepareContext(committed: String) {
        saw(committed)
        lock.withLock { preparedStorage.append(committed) }
        base.prepareContext(committed: committed)
    }
    func alternatives(for word: String, limit: Int) -> [String] {
        saw(word)
        return base.alternatives(for: word, limit: limit)
    }
    func frequency(of word: String) -> UInt64 { saw(word); return base.frequency(of: word) }
    func learn(committed: String, word: String, event: LearnEvent) -> UInt64 {
        saw(committed, word)
        lock.withLock { learnedStorage.append(.init(committed: committed, word: word, event: event)) }
        return base.learn(committed: committed, word: word, event: event)
    }
    func unlearn(_ receipt: UInt64) {
        lock.withLock { unlearnedStorage += 1 }
        base.unlearn(receipt)
    }
    func isProtected(_ word: String) -> Bool { saw(word); return base.isProtected(word) }
}

/// A host field whose cursor counts UTF-16 code units.
@MainActor
private final class SessionDocumentProxy: NSObject, UITextDocumentProxy {
    var text = "" { didSet { cursor = min(cursor, text.utf16.count) } }
    lazy var cursor = text.utf16.count
    var exposesContext = true
    var documentIdentifier = UUID()
    private var utf16: [UInt16] { Array(text.utf16) }
    /// How many times the keyboard asked for the text around the cursor: in
    /// the keyboard each is a synchronous query to the host.
    private(set) var contextReads = 0
    func forgetReads() { contextReads = 0 }
    var documentContextBeforeInput: String? {
        contextReads += 1
        return exposesContext ? String(decoding: utf16.prefix(cursor), as: UTF16.self) : nil
    }
    var documentContextAfterInput: String? {
        contextReads += 1
        return exposesContext ? String(decoding: utf16.dropFirst(cursor), as: UTF16.self) : nil
    }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !text.isEmpty }
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType! = nil
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .default
    var spellCheckingType: UITextSpellCheckingType = .default
    var smartQuotesType: UITextSmartQuotesType = .default
    var smartDashesType: UITextSmartDashesType = .default
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .default
    var returnKeyType: UIReturnKeyType = .default
    var enablesReturnKeyAutomatically = false
    var keyboardAppearance: UIKeyboardAppearance = .default
    var isSecureTextEntry = false

    func insertText(_ value: String) {
        let units = utf16
        text = String(decoding: units.prefix(cursor), as: UTF16.self) + value
            + String(decoding: units.dropFirst(cursor), as: UTF16.self)
        cursor += value.utf16.count
    }

    func deleteBackward() {
        guard cursor > 0 else { return }
        var before = String(decoding: utf16.prefix(cursor), as: UTF16.self)
        let after = String(decoding: utf16.dropFirst(cursor), as: UTF16.self)
        before.unicodeScalars.removeLast()
        text = before + after
        cursor = before.utf16.count
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        cursor = min(utf16.count, max(0, cursor + offset))
    }

    func setMarkedText(_ markedText: String, selectedRange: NSRange) { XCTFail("Fields stay plain text") }
    func unmarkText() { XCTFail("Fields stay plain text") }
}

/// The personal store goes to the real engine, as in the keyboard.
extension RecordingEngine: PersonalStoreHandle {
    func importStore(_ bytes: Data, marker: UInt64, now: UInt64) -> UInt32 {
        noteImport()
        return base.importStore(bytes, marker: marker, now: now)
    }
    func exportStore() -> Data { base.exportStore() }
    var generation: UInt64 { base.generation }
    func clear(generation: UInt64) { base.clear(generation: generation) }
}
