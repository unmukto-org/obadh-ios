import Foundation

/// Host hints, expressed without UIKit so layout and typing decisions share one
/// contract. Platform adapters translate their input-field metadata into this value.
struct KeyboardFieldTraits: Equatable {
    enum Kind: CaseIterable {
        case text, ascii, numbersAndPunctuation, email, url, webSearch, social
        case numberPad, decimalPad, phonePad, namePhonePad
    }

    enum Content {
        case ordinary, email, url, identifier, personName, privateText
    }

    enum Preference { case unspecified, disabled, enabled }
    enum Capitalization { case none, words, sentences, allCharacters }
    enum Appearance { case automatic, light, dark }

    var kind: Kind = .text
    var content: Content = .ordinary
    var correction: Preference = .unspecified
    var spelling: Preference = .unspecified
    var smartQuotes: Preference = .unspecified
    var smartDashes: Preference = .unspecified
    var smartInsertDelete: Preference = .unspecified
    var capitalization: Capitalization = .none
    var returnAction: KeyboardReturnAction = .default
    var automaticallyEnablesReturn = false
    var appearance: Appearance = .automatic
    var isSecure = false
    var decimalSeparator = "."
}

enum KeyboardReturnAction: CaseIterable {
    case `default`, go, google, join, next, route, search, send, yahoo, done, emergencyCall, `continue`

    /// Spoken name. Activation always sends a separate newline to the host;
    /// navigation/submission belongs to its text-input implementation.
    var title: String {
        switch self {
        case .default: "Return"
        case .go: "Go"
        case .google: "Google"
        case .join: "Join"
        case .next: "Next"
        case .route: "Route"
        case .search: "Search"
        case .send: "Send"
        case .yahoo: "Yahoo"
        case .done: "Done"
        case .emergencyCall: "Emergency Call"
        case .continue: "Continue"
        }
    }

    /// The SF Symbol native draws on the Return key from iOS 26, where the key
    /// is always a glyph on iPhone and iPad (UIKBRenderFactory
    /// returnKeyImageNameForKey:, and every action captured on the iOS 26.5 and
    /// 27.2 simulators).
    var symbolName: String {
        switch self {
        case .default: "return"
        case .go, .join, .route: "arrow.forward"
        case .google, .search, .yahoo: "magnifyingglass"
        case .next, .continue: "chevron.forward"
        case .send: "arrow.up"
        case .done: "checkmark"
        case .emergencyCall: "phone"
        }
    }

    /// The word native's English keyboard prints before iOS 26, in lower case
    /// as its own strings have it. Google and Yahoo have no word of their own
    /// there and read as a search.
    var word: String {
        switch self {
        case .default: "return"
        case .go: "go"
        case .google, .search, .yahoo: "search"
        case .join: "join"
        case .next: "next"
        case .route: "route"
        case .send: "send"
        case .done: "done"
        case .emergencyCall: "Emergency Call"
        case .continue: "continue"
        }
    }

    /// Native fills the key blue for an action that submits or leaves; plain
    /// Return, Next and Continue keep the ordinary key.
    var isProminent: Bool {
        switch self {
        case .default, .next, .continue: false
        default: true
        }
    }
}

/// What the Return key shows. Native switched from words to glyphs in iOS 26.
enum KeyboardReturnLabel: Equatable {
    case symbol(String)
    case word(String)

    static func native(for action: KeyboardReturnAction, usesGlyphs: Bool) -> KeyboardReturnLabel {
        usesGlyphs ? .symbol(action.symbolName) : .word(action.word)
    }
}

struct KeyboardReturnPresentation: Equatable {
    var action: KeyboardReturnAction = .default
    var isEnabled = true
}

struct KeyboardFieldPolicy: Equatable {
    enum Layout: Equatable {
        case standard, email, url, webSearch, social, numberPad, decimalPad, phonePad

        var isNumeric: Bool {
            switch self {
            case .numberPad, .decimalPad, .phonePad: true
            default: false
            }
        }
    }

    let traits: KeyboardFieldTraits
    let layout: Layout
    let usesBanglaComposition: Bool

    init(traits: KeyboardFieldTraits = .init()) {
        self.traits = traits
        // Explicit keyboard types take precedence over supplemental semantic hints.
        // A code may be alphanumeric: its content type alone must not impose a pad.
        switch traits.kind {
        case .numberPad: layout = .numberPad
        case .decimalPad: layout = .decimalPad
        case .phonePad: layout = .phonePad
        case .email: layout = .email
        case .url: layout = .url
        case .webSearch: layout = .webSearch
        case .social: layout = .social
        case .text, .ascii, .numbersAndPunctuation, .namePhonePad:
            switch traits.content {
            case .email: layout = .email
            case .url: layout = .url
            default: layout = .standard
            }
        }
        usesBanglaComposition = !traits.isSecure
            && traits.kind != .ascii
            && !layout.isNumeric
            && layout != .email && layout != .url
            && traits.content != .identifier && traits.content != .privateText
    }

    var initialMode: KeyboardMode {
        traits.kind == .numbersAndPunctuation || layout.isNumeric ? .numbers : .letters
    }

    private var isProse: Bool {
        !traits.isSecure && !layout.isNumeric && layout != .email && layout != .url
            && traits.content != .identifier && traits.content != .privateText
    }

    var allowsSuggestions: Bool { usesBanglaComposition }

    // Three gates decide what the engine is given (docs/input-field-context.md).
    // None of them ever opens in a secure field.

    /// Reading: the engine may see this field's text. The session is synced
    /// to it, next words follow it and a swipe is read in it. Any field Obadh
    /// composes Bangla in, names included.
    var allowsEngineToRead: Bool { allowsSuggestions && !traits.isSecure }
    /// Ranking: the open word is ranked and may be corrected. Not in a name
    /// field or a field whose host turns correction off; there the bar shows
    /// the literal.
    var allowsCorrections: Bool {
        allowsEngineToRead && traits.correction != .disabled && traits.content != .personName
    }
    var allowsCursorCorrections: Bool { allowsCorrections && traits.spelling != .disabled }
    /// Learning: what is committed here teaches the engine. Ordinary text
    /// only, never names, codes or private text.
    var allowsLearning: Bool {
        allowsEngineToRead && traits.content == .ordinary
    }
    var allowsEmoji: Bool { isProse }
    /// Smileys are recognised as typed tokens, with their emoji offered.
    var allowsSmileys: Bool {
        isProse && traits.correction != .disabled && traits.content != .personName
    }
    var allowsVoice: Bool { usesBanglaComposition }
    var allowsSmartQuotes: Bool { isProse && traits.smartQuotes != .disabled }
    var allowsSmartDashes: Bool { isProse && traits.smartDashes != .disabled }
    var allowsSmartSpacing: Bool { isProse && traits.smartInsertDelete != .disabled }
    var allowsDoubleSpacePeriod: Bool { isProse && layout != .webSearch }
    var usesASCIISymbols: Bool { !usesBanglaComposition }
    var needsCapitalizationContext: Bool {
        !usesBanglaComposition && isProse
            && (traits.capitalization == .words || traits.capitalization == .sentences)
    }

    func returnIsEnabled(hasText: Bool) -> Bool {
        !traits.automaticallyEnablesReturn || hasText
    }

    /// Bangla has no case; capitalizing its roman keystrokes changes the phonetic
    /// spelling. Apply host capitalization only to literal Latin input.
    func shouldCapitalize(contextBefore: String?) -> Bool {
        guard !usesBanglaComposition, !layout.isNumeric else { return false }
        if traits.capitalization == .allCharacters { return true }
        guard isProse, let contextBefore else { return false }
        switch traits.capitalization {
        case .none: return false
        case .allCharacters: return true
        case .words:
            return contextBefore.last.map { $0.isWhitespace || "([{\"".contains($0) } ?? true
        case .sentences:
            if contextBefore.isEmpty { return true }
            if contextBefore.last?.isNewline == true { return true }
            guard contextBefore.last?.isWhitespace == true else { return false }
            let preceding = contextBefore.trimmingCharacters(in:
                .whitespaces.union(CharacterSet(charactersIn: "\"'”’)]}")))
            return preceding.isEmpty || preceding.last.map { ".!?।\n\r".contains($0) } == true
        }
    }
}
