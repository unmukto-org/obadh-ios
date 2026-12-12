import UIKit
import XCTest

/// From a swipe's finger-up to its word in the document, for swipes made word
/// after word, through the production controller with the real engine and
/// models: the decode with its sentence context and look-back on the engine
/// queue, then the commit on the main thread. Each swipe takes as long as its
/// path, a point every sixtieth of a second, with the main run loop running,
/// as a finger would.
///
/// It measures and prints `OBADH-BUDGET` lines rather than failing on
/// whatever runs it, and runs only when asked, optimised:
///
///     TEST_RUNNER_OBADH_BUDGETS=1 xcodebuild test -project Obadh.xcodeproj \
///       -scheme ObadhKeyboardLifecycleTests -destination <simulator> \
///       SWIFT_OPTIMIZATION_LEVEL=-O \
///       -only-testing:ObadhKeyboardLifecycleTests/SwipeCommitTimingTests
@MainActor
final class SwipeCommitTimingTests: XCTestCase {
    /// Bangladeshi Bangla sentences, swiped by their Roman keys.
    static let sentences = [
        "ami ajke office e jabo na", "tumi kemon acho", "amar bari dhakay", "bhat kheye ghumabo",
        "kalke onek brishti hoyeche", "ei boi ta onek valo", "amra sobai mile khelbo", "ma amake dakche",
        "rastay onek jam", "shuvo jonmodin bondhu", "cha khabe naki kofi", "shondhay dekha hobe",
        "ami tomake pore phone dibo", "ajke amar mon valo nei", "kal theke porikkha shuru",
        "tara bazare gese", "amader desh bangladesh", "khub khushi holam", "eta kono kotha holo",
        "porer bar theke shabdhane thakbe",
    ]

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

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
    }

    private static func line(_ name: String, _ values: [Double]) -> String {
        String(format: "OBADH-BUDGET %@ n=%d p50=%.3f p95=%.3f p99=%.3f max=%.3f ms", name, values.count,
               percentile(values, 0.5), percentile(values, 0.95), percentile(values, 0.99), values.max() ?? 0)
    }

    /// A straight path through the keys' centres, as the debug channel draws it.
    private func path(_ letters: String, _ geometry: SwipeKeyboardGeometry) -> [SwipePoint] {
        var points: [SwipePoint] = []
        let keys = letters.utf8.filter { $0 >= 97 && $0 <= 122 }.map { geometry.centers[Int($0 - 97)] }
        for (index, key) in keys.enumerated() {
            let previous = index == 0 ? key : keys[index - 1]
            for step in 1...(index == 0 ? 1 : 8) {
                let position = previous + (key - previous) * (Float(step) / Float(index == 0 ? 1 : 8))
                points.append(SwipePoint(x: position.x, y: position.y, time: Float(points.count) / 60))
            }
        }
        return points
    }

    func testFingerUpToCommittedWord() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OBADH_BUDGETS"] != nil, "Runs only when asked")
        let proxy = TimingDocumentProxy()
        let controller = TimingKeyboardController(proxy: proxy)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 253)
        controller.view.layoutIfNeeded()
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        defer {
            controller.textWillChange(nil)
            KeyboardPreferences().swipeTypingEnabled = saved
        }
        let queue: DispatchQueue = try stored("engineQueue", controller)
        let session: SwipeTypingSession = try stored("swipeSession", controller)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
        func settle() {
            for _ in 0..<3 {
                queue.sync {}
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }
        settle()
        var total: [Double] = []
        var engineQueue: [Double] = []
        var mainThread: [Double] = []
        var began: [Double] = []
        var moved: [Double] = []
        // The first round warms the files and the caches; it is not counted.
        for round in 0..<4 {
            for sentence in Self.sentences {
                proxy.text = ""
                proxy.cursor = 0
                controller.textWillChange(nil)
                controller.textDidChange(nil)
                settle()
                for word in sentence.split(separator: " ") {
                    let points = path(String(word), geometry)
                    let before = proxy.text
                    let touched = CACurrentMediaTime()
                    controller.keyboardTouchSurface(surface, didBeginSwipe: [points[0]])
                    let beginDone = CACurrentMediaTime()
                    // The finger moves on: each point once its time comes.
                    var sent = 1
                    var longestMove = 0.0
                    while sent < points.count {
                        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
                        let elapsed = Float(CACurrentMediaTime() - touched)
                        let due = points[sent...].prefix { $0.time <= elapsed }
                        guard !due.isEmpty else { continue }
                        let start = CACurrentMediaTime()
                        controller.keyboardTouchSurface(surface, didContinueSwipe: Array(due))
                        longestMove = max(longestMove, CACurrentMediaTime() - start)
                        sent += due.count
                    }
                    // Finger-up: from here on, the production path.
                    let lifted = CACurrentMediaTime()
                    controller.keyboardTouchSurface(surface, didEndSwipe: points, fallbackKey: nil)
                    let handed = CACurrentMediaTime()
                    queue.sync {}
                    let read = CACurrentMediaTime()
                    session.finishPending()
                    let committed = CACurrentMediaTime()
                    if round > 0, proxy.text != before {
                        total.append((committed - lifted) * 1000)
                        engineQueue.append((read - handed) * 1000)
                        mainThread.append(((handed - lifted) + (committed - read)) * 1000)
                        began.append((beginDone - touched) * 1000)
                        moved.append(longestMove * 1000)
                    }
                    settle()
                }
            }
        }
        print(Self.line("swipe_commit_total", total))
        print(Self.line("swipe_commit_engine_queue", engineQueue))
        print(Self.line("swipe_commit_main_thread", mainThread))
        print(Self.line("swipe_begin_main_thread", began))
        print(Self.line("swipe_move_main_thread_longest", moved))
        XCTAssertGreaterThan(total.count, 100)
    }

    /// A word tapped out fast, the next one swiped, then a space at once:
    /// when the space lands the engine queue still holds the tapped word's
    /// ranking and the swipe's decode. Measures the main thread in the
    /// space's touch-down and in its release, and the longest single stretch
    /// it is held while the finger is down, for a finger down 0, 30 and 60 ms.
    func testASpaceRightAfterASwipe() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OBADH_BUDGETS"] != nil, "Runs only when asked")
        let proxy = TimingDocumentProxy()
        let controller = TimingKeyboardController(proxy: proxy)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 253)
        controller.view.layoutIfNeeded()
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        defer {
            controller.textWillChange(nil)
            KeyboardPreferences().swipeTypingEnabled = saved
        }
        let queue: DispatchQueue = try stored("engineQueue", controller)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
        func settle() {
            for _ in 0..<3 {
                queue.sync {}
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }
        settle()
        for hold in [0.0, 0.030, 0.060] {
            var down: [Double] = []
            var release: [Double] = []
            var held: [Double] = []
            var words = 0
            // The first round warms the files and the caches; it is not counted.
            for round in 0..<6 {
                for sentence in Self.sentences {
                    proxy.text = ""
                    proxy.cursor = 0
                    controller.textWillChange(nil)
                    controller.textDidChange(nil)
                    settle()
                    let pairs = sentence.split(separator: " ").map(String.init)
                    for index in stride(from: 0, to: pairs.count - 1, by: 2) {
                        // Tapped fast: each letter's ranking queued behind the last.
                        controller.handleDebugCommand("tap", argument: pairs[index].map(String.init).joined(separator: ","))
                        let points = path(pairs[index + 1], geometry)
                        let before = proxy.text
                        controller.keyboardTouchSurface(surface, didBeginSwipe: [points[0]])
                        controller.keyboardTouchSurface(surface, didContinueSwipe: Array(points.dropFirst()))
                        controller.keyboardTouchSurface(surface, didEndSwipe: points, fallbackKey: nil)
                        // The space, at once.
                        let touched = CACurrentMediaTime()
                        controller.keyboardTouchSurface(surface, didBegin: .space)
                        let downDone = CACurrentMediaTime()
                        var longest = 0.0
                        while CACurrentMediaTime() - downDone < hold {
                            let slice = CACurrentMediaTime()
                            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
                            longest = max(longest, CACurrentMediaTime() - slice)
                        }
                        let lifted = CACurrentMediaTime()
                        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
                        let released = CACurrentMediaTime()
                        if round > 0, proxy.text != before {
                            words += 1
                            down.append((downDone - touched) * 1000)
                            release.append((released - lifted) * 1000)
                            held.append(longest * 1000)
                        }
                        settle()
                    }
                }
            }
            let label = "space_after_swipe_hold\(Int(hold * 1000))ms"
            print(Self.line(label + "_touch_down", down))
            print(Self.line(label + "_release", release))
            print(Self.line(label + "_longest_while_held", held))
            XCTAssertGreaterThan(words, 100)
        }
    }
}

private final class TimingKeyboardController: KeyboardViewController {
    let proxy: TimingDocumentProxy
    init(proxy: TimingDocumentProxy) { self.proxy = proxy; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Unused") }
    override var textDocumentProxy: any UITextDocumentProxy { proxy }
    override class func makeEngine() -> KeyboardEngine { IsolatedPersonalData.engine() }
    override class func makePersonalStore() -> PersonalStore { IsolatedPersonalData.store() }
}

@MainActor
private final class TimingDocumentProxy: NSObject, UITextDocumentProxy {
    var text = ""
    var cursor = 0
    var documentIdentifier = UUID()
    var documentContextBeforeInput: String? { String(text.unicodeScalars.prefix(cursor)) }
    var documentContextAfterInput: String? { String(text.unicodeScalars.dropFirst(cursor)) }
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
        let before = String(text.unicodeScalars.prefix(cursor))
        let after = String(text.unicodeScalars.dropFirst(cursor))
        text = before + value + after
        cursor = before.unicodeScalars.count + value.unicodeScalars.count
    }
    func deleteBackward() {
        guard cursor > 0 else { return }
        var before = String(text.unicodeScalars.prefix(cursor))
        let after = String(text.unicodeScalars.dropFirst(cursor))
        before.removeLast()
        text = before + after
        cursor = before.unicodeScalars.count
    }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        let current = String(text.unicodeScalars.prefix(cursor)).utf16.count
        let destination = min(text.utf16.count, max(0, current + offset))
        var position = 0
        cursor = 0
        for scalar in text.unicodeScalars {
            let next = position + String(scalar).utf16.count
            guard next <= destination else { break }
            position = next
            cursor += 1
        }
    }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}
