import Foundation

/// Punctuation the user taps in while dictating. The recognizer produces words
/// only, so marks are kept beside the words, each pinned to a word position, and
/// merged into the text for display and for the keyboard.
///
/// A mark is pinned by word index rather than character offset: the recognizer may
/// still revise the word being spoken, and a revision must never swallow or move a
/// mark. A mark is pinned only after the words before it are committed (see
/// `VoiceRecognitionPipeline.anchorMark`); until then it is pending and shown at
/// the end.
enum VoicePunctuation {
    /// How a mark sits against its neighbours.
    enum Attachment: Equatable {
        /// Closes what came before: no space before it (। , ? ! ; : … . ” ’ )).
        case left
        /// Opens what follows: no space after it (“ ‘ ().
        case right
        /// Joins two words: no space on either side (-).
        case both
    }

    /// What a button on the voice screen stands for. Paired buttons decide on tap
    /// whether they open or close.
    enum Key: String, CaseIterable, Identifiable, Sendable {
        case daari, comma, question, exclamation
        case semicolon, colon, hyphen, ellipsis, quote, parenthesis, period

        var id: String { rawValue }

        /// The four that Bangla prose uses most, always on screen.
        static let primary: [Key] = [.daari, .comma, .question, .exclamation]
        /// Shown when the user expands the row.
        static let secondary: [Key] = [.semicolon, .colon, .hyphen, .ellipsis, .quote, .parenthesis, .period]

        /// The button's face.
        var label: String {
            switch self {
            case .daari: "।"
            case .comma: ","
            case .question: "?"
            case .exclamation: "!"
            case .semicolon: ";"
            case .colon: ":"
            case .hyphen: "-"
            case .ellipsis: "…"
            case .quote: "“ ”"
            case .parenthesis: "( )"
            case .period: "."
            }
        }

        var accessibilityName: String {
            switch self {
            case .daari: "Daari, full stop"
            case .comma: "Comma"
            case .question: "Question mark"
            case .exclamation: "Exclamation mark"
            case .semicolon: "Semicolon"
            case .colon: "Colon"
            case .hyphen: "Hyphen"
            case .ellipsis: "Ellipsis"
            case .quote: "Quotation mark"
            case .parenthesis: "Parenthesis"
            case .period: "Period"
            }
        }

        /// The mark this key types next, given the marks already placed: a pair
        /// opens unless one of its kind is still open.
        func mark(after placed: [String]) -> String {
            switch self {
            case .quote: VoicePunctuation.isOpen("“", "”", in: placed) ? "”" : "“"
            case .parenthesis: VoicePunctuation.isOpen("(", ")", in: placed) ? ")" : "("
            default: label
            }
        }
    }

    static func attachment(of mark: String) -> Attachment {
        switch mark {
        case "“", "‘", "(": .right
        case "-": .both
        default: .left
        }
    }

    /// Whether `text` begins with a mark that belongs to whatever precedes it, so
    /// the keyboard must not put a space in front of it.
    static func startsAttachedLeft(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        let mark = String(first)
        return isMark(mark) && attachment(of: mark) != .right
    }

    static func isMark(_ token: String) -> Bool {
        allMarks.contains(token)
    }

    private static let allMarks: Set<String> = ["।", ",", "?", "!", ";", ":", "-", "…", "“", "”", "(", ")", "."]

    private static func isOpen(_ open: String, _ close: String, in placed: [String]) -> Bool {
        var depth = 0
        for mark in placed {
            if mark == open { depth += 1 } else if mark == close, depth > 0 { depth -= 1 }
        }
        return depth > 0
    }

    /// A placed mark. `afterWord` is how many words precede it; nil while pending.
    struct Placed: Equatable, Sendable {
        let id: Int
        let mark: String
        var afterWord: Int?
    }

    /// The recognizer's transcript with the marks merged in. Pending marks follow
    /// everything and are never stable; a pinned mark is stable once the words
    /// before it are.
    static func merge(_ transcript: VoiceTranscript, marks: [Placed]) -> VoiceTranscript {
        guard !marks.isEmpty else { return transcript }
        let words = VoiceTranscriptBuilder.words(transcript.text)
        let stableWords = transcript.isFinal ? words.count : VoiceTranscriptBuilder.words(String(transcript.stableText)).count
        var tokens: [String] = []
        var stableTokens = 0
        for index in 0...words.count {
            for placed in marks where placed.afterWord == index {
                tokens.append(placed.mark)
                if index <= stableWords { stableTokens = tokens.count }
            }
            if index < words.count {
                tokens.append(words[index])
                if index < stableWords { stableTokens = tokens.count }
            }
        }
        // Pinned past the words we have (a revision shrank the phrase): at the end.
        for placed in marks where placed.afterWord.map({ $0 > words.count }) ?? false {
            tokens.append(placed.mark)
        }
        for placed in marks where placed.afterWord == nil {
            tokens.append(placed.mark)
        }
        let stable = join(tokens.prefix(stableTokens))
        let text = join(tokens[...])
        return VoiceTranscript(text: text, stableLength: transcript.isFinal ? text.count : stable.count,
                               isFinal: transcript.isFinal)
    }

    /// Words and marks with Bangla/English spacing: a space between tokens, except
    /// before a mark that closes or joins, and after one that opens or joins.
    static func join<S: Sequence>(_ tokens: S) -> String where S.Element == String {
        var text = ""
        var previous: String?
        for token in tokens {
            if let previous, needsSpace(between: previous, and: token) { text += " " }
            text += token
            previous = token
        }
        return text
    }

    private static func needsSpace(between previous: String, and next: String) -> Bool {
        if isMark(next), attachment(of: next) != .right { return false }
        if isMark(previous), attachment(of: previous) != .left { return false }
        return true
    }
}
