import CryptoKit
import UIKit
import XCTest

/// The engine's shared typing cases run through the production controller.
///
/// `TypingCases/cases.json` is `tests/typing-cases/cases.json` of obadh_engine
/// at tag v1.0.1, unchanged (its README there says how a case runs). Each case
/// carries the engine's answers, so the controller types against a stub that
/// answers from them and the cases check only what the keyboard does with
/// those answers. For every step the runner compares the field's text and
/// cursor, the open word (keys, literal, replacement), the bar's entries and
/// its quoted entry, and the learn and unlearn calls with their context and
/// receipts. It does not compare `open.protection`, `committed` or `undo`:
/// the text, the bar and the learn calls show their effects.
@MainActor
final class SharedTypingCasesTests: XCTestCase {
    /// SHA-256 of the vendored file; update it with the file.
    static let casesSHA256 = "6619f204c37de834dda2be372bb369b06e4c58a60c9bda00bb01bcf903d7d6db"

    /// Cases the runner cannot drive, by id, with the reason.
    static let notDriven: [String: String] = [
        "delete-word-unit-clears-open-word": "a held backspace's word unit has no single-step entry point in the controller",
        "slots-six": "six slots need an iPad layout; the runner hosts an iPhone-width keyboard",
    ]

    func testTheVendoredCasesAreTheEngineV1Set() throws {
        let data = try Data(contentsOf: Self.casesURL())
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, Self.casesSHA256)
    }

    func testEveryCaseForIOS() throws {
        let cases = try Self.loadCases().filter { ($0["appliesTo"] as? [String])?.contains("ios") == true }
        XCTAssertEqual(cases.count, 151)
        var failures: [String] = []
        var ran = 0
        for spec in cases {
            let id = spec["id"] as? String ?? "?"
            if Self.notDriven[id] != nil { continue }
            failures += try run(spec)
            ran += 1
        }
        print("OBADH-TYPING-CASES ios ran=\(ran) failed=\(Set(failures.map { $0.components(separatedBy: " ").first ?? "" }).count) not_driven=\(Self.notDriven.count)")
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// The word emoji cases name only the web, since they were written before
    /// the keyboard took word emoji from the engine. They run here for the
    /// record: a mismatch is printed, not failed, and the report says which
    /// differ and why.
    func testTheWebOnlyWordEmojiCasesForTheRecord() throws {
        let cases = try Self.loadCases().filter {
            ($0["appliesTo"] as? [String]) == ["web"] && ($0["category"] as? String) == "emoji"
        }
        var differing: [String] = []
        for spec in cases {
            let failures = try run(spec)
            if !failures.isEmpty {
                differing.append(spec["id"] as? String ?? "?")
                failures.forEach { print("OBADH-TYPING-CASES web-emoji \($0)") }
            }
        }
        print("OBADH-TYPING-CASES web-emoji ran=\(cases.count) differing=\(differing.count) \(differing)")
    }

    // MARK: Running one case

    private static let sentenceTerminators: Set<String> = ["\u{0964}", "?", "!"]

    private func run(_ spec: [String: Any]) throws -> [String] {
        let id = spec["id"] as? String ?? "?"
        let fixtures = spec["engine"] as? [String: Any] ?? [:]
        let engine = TypingCaseEngine(fixtures)
        StubbedController.nextEngine = engine
        let proxy = CaseDocumentProxy()
        let start = spec["start"] as? [String: Any] ?? [:]
        proxy.text = start["text"] as? String ?? ""
        proxy.cursor = start["cursor"] as? Int ?? 0
        proxy.configure(field: spec["field"] as? String ?? "text",
                        options: spec["fieldOptions"] as? [String: Any] ?? [:])

        let settings = spec["settings"] as? [String: Any] ?? [:]
        let defaults = KeyboardPreferences.sharedDefaults
        let key = "keyboard.autoInsertTopCorrection"
        let saved = defaults.object(forKey: key)
        defaults.set(settings["autoReplace"] as? Bool ?? true, forKey: key)
        defer { defaults.set(saved, forKey: key) }

        let controller = StubbedController(proxy: proxy)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 414, height: 253)
        controller.view.layoutIfNeeded()
        defer { controller.textWillChange(nil) }
        if !proxy.text.isEmpty {
            controller.textWillChange(nil)
            controller.textDidChange(nil)
        }
        let queue: DispatchQueue = try stored("engineQueue", controller)
        settle(queue)
        engine.resetCalls()

        var failures: [String] = []
        var lastSpace: CFTimeInterval?
        var visible: (texts: [KeyboardSuggestion], emojis: [EmojiSuggestion]) = ([], [])
        for (index, step) in (spec["steps"] as? [[String: Any]] ?? []).enumerated() {
            let event = step["event"] as? [String: Any] ?? [:]
            let expect = step["expect"] as? [String: Any] ?? [:]
            var answers = true
            switch event["type"] as? String {
            case "insert":
                for character in (event["text"] as? String ?? "") {
                    let value = String(character)
                    if character.isASCII && character.isLetter {
                        controller.handleDebugCommand("tap", argument: value)
                    } else if Self.sentenceTerminators.contains(value) {
                        // The `sym` command presses a literal symbol; these
                        // keys are terminators on every page.
                        controller.keyboardTouchSurface(KeyboardTouchSurfaceView(), didEnd: .symbol(.terminator(value)),
                                                        flickedDown: false)
                    } else {
                        controller.handleDebugCommand("sym", argument: value)
                    }
                }
                answers = (event["answer"] as? String) != "pending"
            case "space":
                if event["quick"] as? Bool != true, let lastSpace {
                    // A space that is not a double tap comes after the window.
                    let wait = 0.4 - (CACurrentMediaTime() - lastSpace)
                    if wait > 0 { RunLoop.main.run(until: Date().addingTimeInterval(wait)) }
                }
                controller.handleDebugCommand("tap", argument: "space")
                lastSpace = CACurrentMediaTime()
            case "enter":
                controller.handleDebugCommand("tap", argument: "return")
            case "tab":
                controller.keyboardTouchSurface(KeyboardTouchSurfaceView(), didEnd: .tab, flickedDown: false)
            case "deleteBackward":
                // A whole tap: the delete happens at touch down, the bar
                // follows at the lift.
                let surface = KeyboardTouchSurfaceView()
                controller.keyboardTouchSurface(surface, didBegin: .backspace)
                controller.keyboardTouchSurface(surface, didEnd: .backspace, flickedDown: false)
            case "tap":
                let entry = event["index"] as? Int ?? -1
                let bar: SuggestionBarView = try stored("suggestionBar", controller)
                if visible.texts.indices.contains(entry) {
                    controller.suggestionBar(bar, didSelect: visible.texts[entry])
                } else if visible.emojis.indices.contains(entry - visible.texts.count) {
                    controller.suggestionBar(bar, didSelectEmoji: visible.emojis[entry - visible.texts.count].display)
                } else {
                    failures.append("\(id) step \(index): no entry \(entry) to tap")
                }
            case "moveCursor":
                controller.selectionWillChange(nil)
                proxy.cursor = event["cursor"] as? Int ?? 0
                controller.selectionDidChange(nil)
            case "externalEdit":
                controller.textWillChange(nil)
                proxy.text = event["text"] as? String ?? ""
                proxy.cursor = event["cursor"] as? Int ?? 0
                controller.textDidChange(nil)
            case let other:
                failures.append("\(id) step \(index): unknown event \(other ?? "nil")")
            }
            if answers { settle(queue) }

            visible = try shown(controller)
            let composer: KeyboardComposer = try stored("composer", controller)
            var actual: [String: Any] = [
                "text": proxy.text,
                "cursor": proxy.cursor,
                "offered": visible.texts.map(\.text) + visible.emojis.map(\.display),
                "quoted": try quoted(controller, among: visible.texts) as Any? ?? NSNull(),
            ]
            if composer.hasActiveInput {
                let replacement = composer.commitText == composer.preview ? nil : composer.commitText
                actual["open"] = ["keys": composer.romanBuffer, "literal": composer.preview,
                                  "replacement": replacement as Any? ?? NSNull()]
            } else {
                actual["open"] = NSNull()
            }
            let calls = engine.takeCalls()
            actual["learn"] = calls.learned
            actual["unlearn"] = calls.unlearned

            for field in ["text", "cursor", "open", "offered", "quoted", "learn", "unlearn"] {
                var expected = expect[field] ?? NSNull()
                if field == "open", var open = expected as? [String: Any] {
                    open["protection"] = nil
                    expected = open
                }
                if !Self.equal(expected, actual[field] ?? NSNull()) {
                    failures.append("\(id) step \(index) \(field): expected \(Self.describe(expected)) got \(Self.describe(actual[field] ?? NSNull()))")
                }
            }
        }
        return failures
    }

    /// Lets every engine query the last event started answer: the engine
    /// queue finishes, then the main actor applies what it posted.
    private func settle(_ queue: DispatchQueue) {
        for _ in 0..<3 {
            queue.sync {}
            RunLoop.main.run(until: Date().addingTimeInterval(0.003))
        }
    }

    private func shown(_ controller: KeyboardViewController) throws -> ([KeyboardSuggestion], [EmojiSuggestion]) {
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        let suggestions: [KeyboardSuggestion] = try stored("suggestions", bar)
        let emojis: [EmojiSuggestion] = try stored("emojis", bar)
        let slots: [UIControl] = try stored("slotControls", bar)
        let textSlots = emojis.isEmpty ? slots.count : slots.count - 1
        return (Array(suggestions.prefix(textSlots)), emojis)
    }

    private func quoted(_ controller: KeyboardViewController, among texts: [KeyboardSuggestion]) throws -> String? {
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        let quoted: String? = try stored("quotedText", bar)
        return quoted.flatMap { text in texts.contains { $0.text == text } ? text : nil }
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

    private static func equal(_ lhs: Any, _ rhs: Any) -> Bool {
        (lhs as AnyObject).isEqual(rhs as AnyObject)
    }

    private static func describe(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "\(value)" }
        return String(text.dropFirst().dropLast())
    }

    private static func casesURL() throws -> URL {
        try XCTUnwrap(Bundle(for: SharedTypingCasesTests.self).url(forResource: "cases", withExtension: "json"))
    }

    private static func loadCases() throws -> [[String: Any]] {
        let data = try Data(contentsOf: casesURL())
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }
}

/// The production controller typing against a case's stub engine.
@MainActor
private final class StubbedController: KeyboardViewController {
    static var nextEngine: TypingCaseEngine?
    let proxy: CaseDocumentProxy
    init(proxy: CaseDocumentProxy) { self.proxy = proxy; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Unused") }
    override var textDocumentProxy: any UITextDocumentProxy { proxy }
    override class func makeEngine() -> KeyboardEngine {
        nextEngine ?? TypingCaseEngine([:])
    }
    override class func makePersonalStore() -> PersonalStore { IsolatedPersonalData.store() }
}

/// Answers only from one case's `engine` fixtures, and records the learn and
/// unlearn calls. Receipts are numbered in call order, so receipt n is the
/// case's `rn`.
private final class TypingCaseEngine: KeyboardEngine, @unchecked Sendable {
    private let literals: [String: String]
    private let answers: [String: [String: Any]]
    private let alternativesByWord: [String: [String]]
    private let nextWordsByContext: [String: [String]]
    private let emojiByText: [String: [String: Any]]
    private let smileys: [String: [String: Any]]
    private let protectedWords: Set<String>
    private let frequencies: [String: UInt64]

    private let lock = NSLock()
    private var receipts: [UInt64: String] = [:]
    private var kept: Set<String> = []
    private var learned: [[String: Any]] = []
    private var unlearned: [String] = []

    init(_ fixtures: [String: Any]) {
        literals = fixtures["literals"] as? [String: String] ?? [:]
        answers = fixtures["answers"] as? [String: [String: Any]] ?? [:]
        alternativesByWord = fixtures["alternatives"] as? [String: [String]] ?? [:]
        nextWordsByContext = fixtures["nextWords"] as? [String: [String]] ?? [:]
        emojiByText = fixtures["wordEmoji"] as? [String: [String: Any]] ?? [:]
        smileys = fixtures["smileys"] as? [String: [String: Any]] ?? [:]
        protectedWords = Set(fixtures["protected"] as? [String] ?? [])
        var frequencies: [String: UInt64] = [:]
        for (keys, answer) in answers {
            if let literal = literals[keys], let value = (answer["literalFrequency"] as? String).flatMap(UInt64.init) {
                frequencies[literal] = value
            }
        }
        self.frequencies = frequencies
    }

    func resetCalls() { _ = takeCalls() }

    func takeCalls() -> (learned: [[String: Any]], unlearned: [String]) {
        lock.lock(); defer { lock.unlock() }
        defer { learned = []; unlearned = [] }
        return (learned, unlearned)
    }

    // CompositionEngine

    func literal(forKeys keys: String) -> String { literals[keys] ?? keys }

    func smiley(_ keys: String) -> SmileyMatch {
        guard let entry = smileys[keys] else { return SmileyMatch() }
        let emoji = entry["emoji"] as? String
        var match = SmileyMatch()
        match.exact = emoji != nil
        match.longer = (entry["prefix"] as? Bool ?? false) && emoji == nil
        match.emoji = emoji
        return match
    }

    func detailed(keys: String, limit: Int) -> [DetailedCorrection] {
        Array(gate(keys).prefix(limit))
    }

    func wordEmoji(endingWith text: String) -> WordEmojiMatch {
        guard let entry = emojiByText[text] else { return .none }
        var match = WordEmojiMatch()
        match.words = entry["words"] as? Int ?? 0
        match.emoji = entry["emoji"] as? [String] ?? []
        return match
    }

    // KeyboardEngine

    func openModel(in bundle: Bundle) -> ModelParts { parts }
    var parts: ModelParts { ModelParts(bits: 0b1_1111) }
    func transliterate(_ text: String) -> String { text }

    func rank(committed: String, keys: String, gateLimit: Int) -> RankedCandidates {
        guard let answer = answers[keys] else { return RankedCandidates() }
        let gate = gate(keys)
        let display = answer["display"] as? [String] ?? gate.map(\.text)
        var result = RankedCandidates()
        result.items = ([literal(forKeys: keys)] + display).enumerated().map { index, text in
            .init(text: text, isLiteral: index == 0, isProposed: false, generatorIndex: nil, probability: nil)
        }
        result.gate = Array(gate.prefix(gateLimit))
        return result
    }

    func nextWords(committed: String, limit: Int) -> [NextWord] {
        (nextWordsByContext[committed] ?? []).prefix(limit).map {
            NextWord(text: $0, personal: false, offeredByModel: true, score: 0)
        }
    }

    func score(committed: String, words: [String]) -> [WordScore] { [] }
    func sync(committed: String) {}
    func alternatives(for word: String, limit: Int) -> [String] {
        Array((alternativesByWord[word] ?? []).prefix(limit))
    }
    func frequency(of word: String) -> UInt64 { frequencies[word] ?? 0 }

    func learn(committed: String, word: String, event: LearnEvent) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        let receipt = UInt64(receipts.count + 1)
        let label = "r\(receipt)"
        receipts[receipt] = label
        if event == .explicitKeep || event == .undo { kept.insert(word) }
        let names: [LearnEvent: String] = [.typed: "typed", .automaticKept: "autoKept", .tapped: "tapped",
                                           .explicitKeep: "keptLiteral", .undo: "undo"]
        learned.append(["receipt": label, "event": Int(event.rawValue), "eventName": names[event] ?? "?",
                        "committed": committed, "word": word])
        return receipt
    }

    func unlearn(_ receipt: UInt64) {
        lock.lock(); defer { lock.unlock() }
        unlearned.append(receipts[receipt] ?? "r?")
    }

    func isProtected(_ word: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return protectedWords.contains(word) || kept.contains(word)
    }

    private func gate(_ keys: String) -> [DetailedCorrection] {
        (answers[keys]?["gate"] as? [[String: Any]] ?? []).map {
            DetailedCorrection(
                text: $0["text"] as? String ?? "",
                source: UInt8($0["source"] as? Int ?? 255),
                editCost: UInt16($0["editCost"] as? Int ?? 0),
                romanRepairCost: ($0["romanRepairCost"] as? Int).map(UInt16.init),
                frequency: ($0["frequency"] as? String).flatMap(UInt64.init) ?? 0,
                confidence: ($0["confidence"] as? Int).map(UInt16.init))
        }
    }
}

/// A host field whose cursor counts UTF-16 code units, as the cases do. A
/// backspace on committed text removes one Unicode scalar.
@MainActor
private final class CaseDocumentProxy: NSObject, UITextDocumentProxy {
    var text = ""
    var cursor = 0
    var documentIdentifier = UUID()
    private var utf16: [UInt16] { Array(text.utf16) }
    var documentContextBeforeInput: String? { String(decoding: utf16.prefix(cursor), as: UTF16.self) }
    var documentContextAfterInput: String? { String(decoding: utf16.dropFirst(cursor), as: UTF16.self) }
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

    func configure(field: String, options: [String: Any]) {
        switch field {
        case "search": keyboardType = .webSearch
        case "ascii": keyboardType = .asciiCapable
        case "personName": textContentType = .name
        case "password": isSecureTextEntry = true
        case "email": keyboardType = .emailAddress
        case "url": keyboardType = .URL
        case "number": keyboardType = .numberPad
        case "oneTimeCode": textContentType = .oneTimeCode
        default: break
        }
        if options["autocorrection"] as? Bool == false { autocorrectionType = .no }
        if options["spellCheck"] as? Bool == false { spellCheckingType = .no }
        if options["smartQuotes"] as? Bool == false { smartQuotesType = .no }
        if options["smartDashes"] as? Bool == false { smartDashesType = .no }
        if options["smartSpacing"] as? Bool == false { smartInsertDeleteType = .no }
    }

    func insertText(_ value: String) {
        let units = utf16
        text = String(decoding: units.prefix(cursor), as: UTF16.self) + value
            + String(decoding: units.dropFirst(cursor), as: UTF16.self)
        cursor += value.utf16.count
    }

    func deleteBackward() {
        guard cursor > 0, var before = documentContextBeforeInput else { return }
        let after = documentContextAfterInput ?? ""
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
