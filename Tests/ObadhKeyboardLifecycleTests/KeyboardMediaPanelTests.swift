import UIKit
import XCTest

/// The GIF and sticker picker inside the real controller, against the DEBUG
/// stand-in for KLIPY. Nothing here touches the network or the system pasteboard.
@MainActor
final class KeyboardMediaPanelTests: XCTestCase {
    private final class SpyTransport: MediaTransport, @unchecked Sendable {
        let inner = MediaFixtureTransport()
        private let lock = NSLock()
        private var recorded: [URLRequest] = []
        var requests: [URLRequest] { lock.withLock { recorded } }

        func send(_ request: URLRequest, maxBytes: Int) async throws -> (data: Data, status: Int) {
            lock.withLock { recorded.append(request) }
            return try await inner.send(request, maxBytes: maxBytes)
        }
    }

    private final class SpyPasteboard: MediaPasteboard, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [(type: String, data: Data, lifetime: TimeInterval)] = []
        var writes: [(type: String, data: Data, lifetime: TimeInterval)] { lock.withLock { stored } }

        func write(_ data: Data, type: String, expiresAfter: TimeInterval) async -> Bool {
            lock.withLock { stored.append((type, data, expiresAfter)) }
            return true
        }
    }

    private var transport: SpyTransport!
    private var pasteboard: SpyPasteboard!
    private var defaults: UserDefaults!
    private var suite: String!
    private var window: UIWindow?
    private var fullAccess = true
    private var reduceMotion = false

    override func setUp() async throws {
        transport = SpyTransport()
        pasteboard = SpyPasteboard()
        suite = "KeyboardMediaPanelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        fullAccess = true
        reduceMotion = false
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        defaults.removePersistentDomain(forName: suite)
        MediaAnimationClock.shared.stop()
    }

    private func makeController(configured: Bool = true, enabled: Bool = true) -> KeyboardViewController {
        KeyboardTheme.legacyPresentation = false
        let controller = KeyboardViewController()
        let preferences = MediaPreferences(defaults: defaults)
        preferences.onlineMediaEnabled = enabled
        if configured {
            let transport = transport!, pasteboard = pasteboard!, defaults = defaults!
            var environment = MediaEnvironment(
                isConfigured: true,
                hasFullAccess: { [unowned self] in self.fullAccess },
                isEnabled: { preferences.onlineMediaEnabled },
                enable: { preferences.onlineMediaEnabled = true },
                makeClient: {
                    KlipyClient(appKey: "TESTKEY", customerID: preferences.customerID, version: "test", transport: transport)
                },
                pasteboard: pasteboard,
                recents: MediaRecentStore(defaults: defaults))
            environment.reduceMotion = { [unowned self] in self.reduceMotion }
            controller.mediaEnvironmentOverride = environment
        }
        // A real window: tiles animate only while they are actually on screen.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 303))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.frame = window.bounds
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
        return controller
    }

    private func panel(_ controller: KeyboardViewController) -> MediaPanelView? {
        Mirror(reflecting: controller).children.first { $0.label == "mediaPanelView" }?.value as? MediaPanelView
    }

    private func state(_ controller: KeyboardViewController) -> String {
        panel(controller)?.debugStateSummary ?? "no panel"
    }

    private func wait(_ what: String, timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            window?.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), what)
    }

    private func browseRequests() -> [URLRequest] {
        transport.requests.filter { $0.url?.host == "api.klipy.com" && $0.httpMethod != "POST" }
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testWithoutAKeyTheFeatureDoesNotExist() {
        let controller = makeController(configured: false)
        controller.handleDebugCommand("emoji", argument: nil)
        let emoji = Mirror(reflecting: controller).children.first { $0.label == "emojiPanelView" }?.value as? EmojiPanelView
        let entry = emoji?.subviews.compactMap { $0 as? UIButton }.first { $0.title(for: .normal) == "GIFs & Stickers" }
        XCTAssertEqual(entry?.isHidden, true)
        controller.handleDebugCommand("media", argument: "open")
        XCTAssertNil(panel(controller), "no panel is even created")
    }

    func testEmojiPanelOffersTheEntryWhenConfigured() {
        let controller = makeController()
        controller.handleDebugCommand("emoji", argument: nil)
        let emoji = Mirror(reflecting: controller).children.first { $0.label == "emojiPanelView" }?.value as? EmojiPanelView
        let entry = emoji?.subviews.compactMap { $0 as? UIButton }.first { $0.title(for: .normal) == "GIFs & Stickers" }
        XCTAssertEqual(entry?.isHidden, false)
        XCTAssertEqual(entry?.accessibilityLabel, "GIFs and stickers")
        XCTAssertNil(panel(controller), "opening emoji costs nothing for media")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testMediaCanReturnDirectlyToEmojiWithoutFullAccess() throws {
        fullAccess = false
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        let media = try XCTUnwrap(panel(controller))
        let emoji = try XCTUnwrap(
            Mirror(reflecting: controller).descendant("emojiPanelView") as? EmojiPanelView)
        let button = try XCTUnwrap(
            media.subviews.compactMap { $0 as? UIButton }.first { $0.title(for: .normal) == "Emoji" })
        XCTAssertFalse(button.isHidden)
        controller.mediaPanelViewDidRequestEmoji(media)
        XCTAssertTrue(media.isHidden)
        XCTAssertFalse(emoji.isHidden)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testNothingIsRequestedBeforeTheUserOptsIn() async {
        let controller = makeController(enabled: false)
        controller.handleDebugCommand("media", argument: "open")
        XCTAssertTrue(state(controller).contains("gate=needsConsent"), state(controller))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertFalse(MediaPreferences(defaults: defaults).hasCustomerID, "no identifier exists before opt-in")

        controller.handleDebugCommand("media", argument: "consent")
        XCTAssertTrue(MediaPreferences(defaults: defaults).onlineMediaEnabled)
        await wait("first page after opt-in") { self.state(controller).contains("phase=loaded") }
        XCTAssertEqual(browseRequests().count, 1)
        XCTAssertEqual(query(browseRequests()[0])["customer_id"], MediaPreferences(defaults: defaults).customerID)
    }

    func testWithoutFullAccessNothingIsRequested() async {
        fullAccess = false
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        XCTAssertTrue(state(controller).contains("gate=needsFullAccess"), state(controller))
        controller.handleDebugCommand("media", argument: "search=hello")
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(state(controller).contains("search=false"), "search is not offered behind the gate")
    }

    func testTrendingLoadsAndOnlyVisibleTilesFetchThumbnails() async {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded items=24") }
        XCTAssertEqual(browseRequests().first?.url?.path, "/api/v1/TESTKEY/gifs/trending")
        await wait("thumbnails") { self.transport.inner.requestCounts["thumbnail", default: 0] > 0 }
        try? await Task.sleep(for: .milliseconds(500))
        let thumbnails = transport.inner.requestCounts["thumbnail", default: 0]
        XCTAssertLessThan(thumbnails, 16, "24 items loaded, only the tiles on screen fetched: \(thumbnails)")
        XCTAssertEqual(transport.inner.requestCounts["media", default: 0], 0, "no full animation before a tap")
    }

    func testSearchSendsOnlyTheQueryAndKeepsItOutOfTheDocument() async throws {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        let before = controller.textDocumentProxy.documentContextBeforeInput ?? ""
        controller.handleDebugCommand("media", argument: "search=hello")
        XCTAssertTrue(state(controller).contains("search=true query=5ch"), state(controller))
        window?.layoutIfNeeded()
        let controls = Mirror(reflecting: try XCTUnwrap(panel(controller)))
        let language = try XCTUnwrap(controls.descendant("searchLanguageButton") as? UIButton)
        let clear = try XCTUnwrap(controls.descendant("searchClearButton") as? UIButton)
        XCTAssertEqual(language.frame.width, 44, accuracy: 0.5)
        XCTAssertEqual(clear.frame.minX - language.frame.maxX, 4, accuracy: 0.5)
        await wait("search results", timeout: 10) {
            self.browseRequests().contains { $0.url?.path.hasSuffix("/gifs/search") == true }
        }
        let search = browseRequests().filter { $0.url?.path.hasSuffix("/gifs/search") == true }
        XCTAssertEqual(search.count, 1, "typing five letters sends one search")
        XCTAssertEqual(query(search[0]), [
            "q": "hello", "page": "1", "per_page": "24", "locale": "bd", "content_filter": "high",
            "format_filter": "gif,webp", "customer_id": MediaPreferences(defaults: defaults).customerID
        ])
        XCTAssertEqual(controller.textDocumentProxy.documentContextBeforeInput ?? "", before)

        // Return puts the keys away and keeps the results.
        await wait("results") { self.state(controller).contains("phase=loaded") }
        controller.handleDebugCommand("media", argument: "enter")
        XCTAssertTrue(state(controller).contains("search=false query=5ch"), state(controller))
        XCTAssertTrue(state(controller).contains("source=search"), state(controller))
    }

    /// Found on the owner's iPhone: the GIF search's বাং toggle was on and the
    /// space bar still said English.
    func testSpaceBarNamesTheMediaSearchLanguage() async throws {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        controller.handleDebugCommand("media", argument: "search=")
        func caption() throws -> String? {
            let buttons: [KeyboardKeyButton] = try XCTUnwrap(
                Mirror(reflecting: controller).children.first { $0.label == "keyButtons" }?.value as? [KeyboardKeyButton])
            let space = try XCTUnwrap(buttons.first { $0.key == .space })
            return (Mirror(reflecting: space).children.first { $0.label == "spaceLanguageLabel" }?.value as? UILabel)?.text
        }
        let first = try caption()
        controller.mediaPanelViewDidToggleSearchLanguage(try XCTUnwrap(panel(controller)))
        let second = try caption()
        XCTAssertEqual(Set([first, second]), ["English", "বাংলা"], "the space bar follows the search's language toggle")
    }

    /// Found in the live run: the recents tab showed recents under a search
    /// field that still read "hello".
    func testRecentsTabDropsAFinishedSearch() async {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        controller.handleDebugCommand("media", argument: "search=hello")
        await wait("results", timeout: 10) { self.state(controller).contains("source=search(\"hello\") phase=loaded") }
        controller.handleDebugCommand("media", argument: "enter")
        XCTAssertTrue(state(controller).contains("search=false query=5ch"), state(controller))

        controller.handleDebugCommand("media", argument: "recents")
        XCTAssertTrue(state(controller).contains("source=recents"), state(controller))
        XCTAssertTrue(state(controller).contains("query=0ch"), state(controller))
        let requests = browseRequests().count

        // The tab again goes back to trending, not to the old search.
        controller.handleDebugCommand("media", argument: "recents")
        await wait("trending again") { self.state(controller).contains("source=trending phase=loaded") }
        XCTAssertEqual(browseRequests().count, requests + 1)
        XCTAssertEqual(browseRequests().last?.url?.path, "/api/v1/TESTKEY/gifs/trending")
        // And the search field starts empty next time.
        if let panel = panel(controller) { controller.mediaPanelViewDidRequestSearch(panel) }
        XCTAssertTrue(state(controller).contains("search=true query=0ch"), state(controller))
    }

    /// A reused panel must not keep the colors of the appearance it was last shown in.
    func testPanelColorsFollowTheAppearanceItIsShownIn() async throws {
        let controller = makeController()
        window?.overrideUserInterfaceStyle = .light
        controller.handleDebugCommand("media", argument: "open")
        let panel = try XCTUnwrap(panel(controller))
        func placeholder() -> UILabel? {
            func find(_ view: UIView) -> UILabel? {
                if let label = view as? UILabel, label.text == "Search KLIPY" { return label }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(panel)
        }
        let light = UITraitCollection(userInterfaceStyle: .light), dark = UITraitCollection(userInterfaceStyle: .dark)
        window?.layoutIfNeeded()
        XCTAssertEqual(placeholder()?.textColor, KeyboardTheme.emojiPlaceholderColor(for: light))

        // Closed, the appearance flips, and the panel is opened again.
        controller.handleDebugCommand("media", argument: "close")
        window?.overrideUserInterfaceStyle = .dark
        controller.handleDebugCommand("media", argument: "open")
        window?.layoutIfNeeded()
        XCTAssertEqual(panel.traitCollection.userInterfaceStyle, .dark)
        XCTAssertEqual(placeholder()?.textColor, KeyboardTheme.emojiPlaceholderColor(for: dark))
    }

    func testCopyPutsAnAnimatedGIFOnThePasteboardThenReportsTheShare() async throws {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        controller.handleDebugCommand("media", argument: "search=hello")
        await wait("search results") { self.state(controller).contains("phase=loaded") }
        controller.handleDebugCommand("media", argument: "copy=3")
        await wait("pasteboard") { self.pasteboard.writes.count == 1 }
        let write = try XCTUnwrap(pasteboard.writes.first)
        XCTAssertEqual(write.type, "com.compuserve.gif")
        XCTAssertEqual(write.lifetime, 600)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(write.data as CFData, nil))
        XCTAssertGreaterThan(CGImageSourceGetCount(source), 1, "the copy is the animation, not a still")

        await wait("share") { self.transport.requests.contains { $0.httpMethod == "POST" } }
        let share = try XCTUnwrap(transport.requests.first { $0.httpMethod == "POST" })
        XCTAssertTrue(share.url?.path.contains("/gifs/share/fixture-gifs-") == true)
        let order = transport.requests.map { $0.httpMethod == "POST" ? "share" : $0.url?.host == "static.klipy.com" ? "media" : "browse" }
        XCTAssertLessThan(try XCTUnwrap(order.lastIndex(of: "media")), try XCTUnwrap(order.firstIndex(of: "share")))
        XCTAssertEqual(MediaRecentStore(defaults: defaults).load(.gifs).count, 1)
        await wait("confirmation on typing keyboard") {
            controller.view.subviews.compactMap { $0 as? MediaToastView }.contains { $0.isShowing }
        }
        XCTAssertEqual(panel(controller)?.isHidden, true)
    }

    func testLongScrollStaysWithinItsBounds() async {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        for pass in 0..<3 {
            for step in 0...12 {
                let fraction = CGFloat(step) / 12
                panel(controller)?.debugScroll(toFraction: pass % 2 == 0 ? fraction : 1 - fraction, animated: false)
                window?.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(120))
                let summary = state(controller)
                let animating = Int(summary.components(separatedBy: "animating=").last?.prefix { $0.isNumber } ?? "") ?? -1
                let cached = Int(summary.components(separatedBy: "cache=").last?.prefix { $0.isNumber } ?? "") ?? -1
                let visible = Int(summary.components(separatedBy: "visible=").last?.prefix { $0.isNumber } ?? "") ?? -1
                XCTAssertLessThanOrEqual(animating, 12, summary)
                XCTAssertLessThanOrEqual(cached, 40, summary)
                XCTAssertLessThanOrEqual(visible, 20, summary)
            }
        }
        await wait("paging stops at the cap", timeout: 15) { self.state(controller).contains("items=120") }
        XCTAssertEqual(browseRequests().count, 5, "24 per page up to 120 items, then no more")
        XCTAssertFalse(state(controller).contains("items=121"))
    }

    func testReduceMotionShowsStillsOnly() async {
        reduceMotion = true
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        await wait("thumbnails") { self.transport.inner.requestCounts["thumbnail", default: 0] >= 4 }
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(MediaAnimationClock.shared.activeCount, 0)

        reduceMotion = false
        panel(controller)?.debugScroll(toFraction: 0.02, animated: false)
        await wait("animation resumes") { MediaAnimationClock.shared.activeCount > 0 }
    }

    func testLeavingThePanelCancelsEverythingAndFreesIt() async {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("trending") { self.state(controller).contains("phase=loaded") }
        await wait("animating") { MediaAnimationClock.shared.activeCount > 0 }
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        XCTAssertEqual(MediaAnimationClock.shared.activeCount, 0)
        // The hidden keyboard sheds its content, and the picker goes with it. If a
        // panel survives, it must hold nothing.
        if let survivor = panel(controller) {
            XCTAssertTrue(survivor.debugStateSummary.contains("phase=none items=0"), survivor.debugStateSummary)
            XCTAssertTrue(survivor.debugStateSummary.contains("cache=0/0KB"), survivor.debugStateSummary)
        }
        let settled = transport.requests.count
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(transport.requests.count, settled, "nothing is requested after the keyboard is gone")
    }

    func testMemoryWarningDropsTheCacheAndStopsAnimation() async {
        let controller = makeController()
        controller.handleDebugCommand("media", argument: "open")
        await wait("animating") { MediaAnimationClock.shared.activeCount > 0 }
        controller.didReceiveMemoryWarning()
        XCTAssertEqual(MediaAnimationClock.shared.activeCount, 0)
        XCTAssertTrue(state(controller).contains("cache=0/0KB"), state(controller))
    }
}
