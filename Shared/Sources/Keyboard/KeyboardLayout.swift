import CoreGraphics
import Foundation

enum KeyboardMode: Equatable {
    case letters
    case numbers
    case symbols
}

enum KeyboardKey: Equatable {
    case character(String)
    case symbol(KeyboardSymbol)
    case shift
    case backspace
    case modeSwitch(String)
    case emoji
    /// Next-keyboard switch. Only laid out when the system does NOT provide its
    /// own (see `needsInputModeSwitchKey`): on iPhone the system draws a globe in
    /// the row below our view, but on iPad it does not, which left no way out of
    /// Obadh at all.
    case globe
    case space
    case returnKey
    /// iPad-only keys. Native iPadOS carries a tab and a caps lock on every
    /// layout wider than an iPad mini, and a dismiss-keyboard key at the end of
    /// the command row on all of them. See KNOWN-ISSUES.md#ki-007.
    case tab
    case capsLock
    case hideKeyboard
    /// An inert cell preserves pad geometry or an unavailable command's slot.
    case spacer

    var weight: Double {
        switch self {
        case .space:
            5.0
        case .returnKey:
            2.25
        case .modeSwitch, .emoji, .globe, .hideKeyboard:
            1.25
        case .shift, .backspace, .tab, .capsLock:
            1.35
        case .character, .symbol, .spacer:
            1
        }
    }

    /// The flick-down label iPadOS draws in the top-left of a letter key, and
    /// emits when the touch is dragged downward before lifting. Purely an iPad
    /// affordance — iPhone keys have no secondary.
    var padSecondary: KeyboardSymbol? {
        switch self {
        case let .character(value):
            KeyboardLayoutProvider.padSecondaryByCharacter[value].map { KeyboardSymbol.literal($0) }
        case let .symbol(symbol):
            KeyboardLayoutProvider.padSecondaryBySymbolOutput[symbol.output].map { label in
                label == "?" || label == "!"
                    ? KeyboardSymbol.terminator(label)
                    : KeyboardSymbol.literal(label)
            }
        default:
            nil
        }
    }
}

struct KeyboardSymbol: Equatable {
    let label: String
    let output: String
    let role: Role

    enum Role: Equatable {
        case literal
        case sentenceTerminator
    }

    static func literal(_ value: String, output: String? = nil) -> Self {
        Self(label: value, output: output ?? value, role: .literal)
    }

    /// A sentence-ending symbol: it commits any active composition with the
    /// mark. Used for দাঁড়ি `।`, `?`, and `!`.
    static func terminator(_ value: String, output: String? = nil) -> Self {
        Self(label: value, output: output ?? value, role: .sentenceTerminator)
    }

    /// দাঁড়ি — the Bangla full stop.
    static let dari = Self.terminator("\u{0964}")
}

/// A row of keys. Widths are in key units (the row's unit is solved from the
/// available width); spacings are in points at a 6pt gap and scale with the
/// actual gap. Native mixes the two: a phone's home row is indented half a key
/// plus half a gap, so some widths and gaps carry a part of each.
struct KeyboardRow: Equatable {
    let keys: [KeyboardKey]
    let keyWeights: [Double]?
    /// Points (at a 6pt gap) added to each key's width, on top of its weight.
    let keyExtraSpacing: [Double]?
    let customSpacingAfterKeyIndex: [Int: Double]
    /// Key units added to the gap after a key, on top of its points.
    let unitSpacingAfterKeyIndex: [Int: Double]
    let leadingFlex: Double
    let trailingFlex: Double
    /// The gap (points at a 6pt gap) between a flex spacer and its key.
    let flexSpacing: Double

    init(
        keys: [KeyboardKey],
        keyWeights: [Double]? = nil,
        keyExtraSpacing: [Double]? = nil,
        customSpacingAfterKeyIndex: [Int: Double] = [:],
        unitSpacingAfterKeyIndex: [Int: Double] = [:],
        leadingFlex: Double = 0,
        trailingFlex: Double = 0,
        flexSpacing: Double = 0
    ) {
        assert(keyWeights == nil || keyWeights?.count == keys.count)
        assert(keyExtraSpacing == nil || keyExtraSpacing?.count == keys.count)
        self.keys = keys
        self.keyWeights = keyWeights?.count == keys.count ? keyWeights : nil
        self.keyExtraSpacing = keyExtraSpacing?.count == keys.count ? keyExtraSpacing : nil
        self.customSpacingAfterKeyIndex = customSpacingAfterKeyIndex
        self.unitSpacingAfterKeyIndex = unitSpacingAfterKeyIndex
        self.leadingFlex = leadingFlex
        self.trailingFlex = trailingFlex
        self.flexSpacing = flexSpacing
    }

    /// The same geometry with other keys in the same cells.
    func withKeys(_ keys: [KeyboardKey]) -> KeyboardRow {
        KeyboardRow(keys: keys, keyWeights: keyWeights, keyExtraSpacing: keyExtraSpacing,
                    customSpacingAfterKeyIndex: customSpacingAfterKeyIndex,
                    unitSpacingAfterKeyIndex: unitSpacingAfterKeyIndex,
                    leadingFlex: leadingFlex, trailingFlex: trailingFlex, flexSpacing: flexSpacing)
    }
}

enum KeyboardLayoutProvider {
    // MARK: - iPad secondary (flick-down) labels
    //
    // Native iPadOS prints a second glyph in the top-left of each letter key and
    // emits it when you flick the key downward. We keep native's POSITIONS and
    // visual shape exactly, and substitute content only where a Bangla keyboard
    // makes a strictly better choice than the US-English original:
    //
    //   * Prose uses ১২৩৪৫৬৭৮৯০ rather than 1234567890. The field adapter
    //     restores ASCII digits for addresses, codes, and literal Latin input.
    //   * `d` carries ৳ where native carries $. The taka sign is the one Bangla
    //     symbol worth promoting out of the numbers page, and a dollar sign is
    //     dead weight here.
    //
    // Everything else — @ # & * ( ) ' " % - + = / ; : ! ? — is kept exactly where
    // native puts it. Those are the "important ones" and moving them would cost
    // muscle memory for no gain.
    static let padSecondaryByCharacter: [String: String] = [
        "q": "১", "w": "২", "e": "৩", "r": "৪", "t": "৫",
        "y": "৬", "u": "৭", "i": "৮", "o": "৯", "p": "০",
        "a": "@", "s": "#", "d": "৳", "f": "&", "g": "*",
        "h": "(", "j": ")", "k": "'", "l": "\"",
        "z": "%", "x": "-", "c": "+", "v": "=", "b": "/", "n": ";", "m": ":"
    ]

    /// Secondaries for the punctuation keys iPad adds to the letters page, and
    /// for the dedicated number row the 13-inch layout gains. Native prints the
    /// shifted ASCII pair above each digit (`!1 @2 #3 …`); we keep that pairing
    /// and swap only $ for ৳, for the reason given above.
    static let padSecondaryBySymbolOutput: [String: String] = [
        ",": "!",
        "\u{0964}": "?",   // দাঁড়ি → ?
        ".": "?",         // The literal Latin field adapter's period.
        "/": "\\",
        "`": "~",
        "-": "_",
        "=": "+",
        "[": "{",
        "]": "}",
        "\\": "|",
        ";": ":",
        "'": "\"",
        // The 13-inch number row. Native puts the shifted ASCII pair here
        // (`!1 @2 #3 …`), but we already carry every one of those glyphs on the
        // letter-row flicks, which the extended layout keeps. That frees this row
        // for something Obadh has nowhere else: the LATIN digits. A Bangla writer
        // needs both numeral systems — phone numbers, prices and code are routinely
        // Latin — and this is the only place they can sit without displacing
        // anything. Nothing native offers is lost; it just moved one row.
        "১": "1", "২": "2", "৩": "3", "৪": "4", "৫": "5",
        "৬": "6", "৭": "7", "৮": "8", "৯": "9", "০": "0",
        // Literal fields restore native shifted pairs on the extended digit row.
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")"
    ]

    private enum NativeGeometry {
        /// Shift and delete (and the page keys in their place), in letter widths.
        /// Native's bound layout objects put them at 42 / 44 / 50pt on 375 /
        /// 393 / 440pt portrait phones and 85 / 87.67pt on 393 / 440pt landscape
        /// (63pt on a home-button phone): a ratio, not a fixed width.
        static func edgeKeyWeight(landscape: Bool, homeButton: Bool) -> Double {
            guard landscape else { return 1.352 }
            return homeButton ? 1.34 : 1.328
        }
    }

    /// The home row: nine letters indented half a pitch (half a key and half a
    /// gap) from each edge, as native's are at every phone width.
    private static func phoneHomeRow(_ keys: [KeyboardKey]) -> KeyboardRow {
        KeyboardRow(keys: keys, leadingFlex: 0.5, trailingFlex: 0.5, flexSpacing: 3)
    }

    /// The row above the command row. Native puts its middle keys exactly under
    /// the home row's s…k (1.5 pitches in): seven letters, or five wide keys
    /// spanning the same seven letters and six gaps. The edge keys take their
    /// ratio of a letter and the side gap takes the rest of the 1.5 pitches,
    /// so the gap is 14.67pt on a 440pt phone and 13pt on a 375pt one.
    private static func phoneLowerRow(
        edge leading: KeyboardKey,
        middle: [KeyboardKey],
        landscape: Bool,
        homeButton: Bool
    ) -> KeyboardRow {
        let edge = NativeGeometry.edgeKeyWeight(landscape: landscape, homeButton: homeButton)
        let last = middle.count
        // Five keys over seven letters: 1.4 letters and 0.4 gaps each.
        let wide = middle.count == 5
        return KeyboardRow(
            keys: [leading] + middle + [.backspace],
            keyWeights: [edge] + Array(repeating: wide ? 1.4 : 1, count: middle.count) + [edge],
            keyExtraSpacing: wide ? [0] + Array(repeating: 2.4, count: middle.count) + [0] : nil,
            customSpacingAfterKeyIndex: [0: 9, last: 9],
            unitSpacingAfterKeyIndex: [0: 1.5 - edge, last: 1.5 - edge]
        )
    }


    /// The bottom command row. Native's is one leading key, space and return,
    /// and its space bar lines up with letters: on a notched phone it spans the
    /// home row's d…j in portrait (five letters and four gaps: 210.67pt at 440,
    /// 187 at 393) and six letters and five gaps in landscape (426 / 414), the
    /// leading key and return taking the rest. Obadh's letter page puts two keys
    /// (mode and emoji) in the leading cell, so that cell is SUBDIVIDED and space
    /// and return never move. Widths are letters plus points at a 6pt gap.
    /// When the system withholds its next-keyboard key, the row follows native's
    /// home-button layout instead.
    private static func commandRow(leading: [KeyboardKey], includesGlobeKey: Bool, landscape: Bool) -> KeyboardRow {
        if includesGlobeKey, let mode = leading.first {
            return homeButtonCommandRow(mode: mode, landscape: landscape)
        }
        let (block, blockPoints, space, spacePoints) = landscape ? (2.0, 6.0, 6.0, 30.0) : (2.5, 9.0, 5.0, 24.0)
        let count = Double(leading.count)
        return KeyboardRow(
            keys: leading + [.space, .returnKey],
            keyWeights: Array(repeating: block / count, count: leading.count) + [space, block],
            keyExtraSpacing: Array(repeating: (blockPoints - (count - 1) * 6) / count, count: leading.count)
                + [spacePoints, blockPoints]
        )
    }

    /// The bottom row when the system withholds its next-keyboard key, which on
    /// iPhone means a home-button phone with no system row below the keyboard.
    /// Native draws five cells there on every page (bound layout objects, 375pt,
    /// iOS 26.5): mode, globe, dictation, space, return, at 40/40/31/141/86 in
    /// portrait and 47/47/36/269/100 in landscape. Obadh puts emoji in
    /// dictation's cell, so the row is identical on every page.
    private static func homeButtonCommandRow(mode: KeyboardKey, landscape: Bool) -> KeyboardRow {
        KeyboardRow(
            keys: [mode, .globe, .emoji, .space, .returnKey],
            keyWeights: landscape ? [1, 1, 36.0 / 47, 5, 2] : [1.25, 1.25, 1, 4, 2.5],
            keyExtraSpacing: landscape ? [0, 0, 0, 34, 6] : [1.5, 1.5, 0, 18, 9]
        )
    }

    // MARK: - iPad
    //
    // scripts/parity/ipad-geometry.py reproduces the measurements below from
    // Reference/native-ipad/. Coverage limits are in KNOWN-ISSUES.md#ki-007.
    // The short version: iPad native quantizes the ROW STRUCTURE by
    // width, not just the key size, so there are three distinct layouts and a
    // ratio table taken from one iPad describes a keyboard the others do not have.

    enum PadFamily {
        /// 744pt — iPad mini. Four rows, no tab or caps lock, indented home row.
        case compact
        /// 820/834pt — iPad, iPad Air 11", iPad Pro 11". Four rows plus tab and caps.
        case standard
        /// 1024/1032pt — 13-inch. Five rows: a real number row appears.
        case extended

        /// Selected from the device's PORTRAIT width — the screen's shorter side —
        /// never from the current layout width.
        ///
        /// This distinction is the whole ballgame in landscape. An iPad Pro 11-inch
        /// is 1210pt wide in landscape, which is past the extended threshold, but
        /// native still draws it the 4-row standard layout: the family is a property
        /// of the DEVICE, and rotating only stretches whichever layout that device
        /// has. Keying off the live width would hand every rotated iPad a number row
        /// it does not have in native.
        ///
        /// Boundaries sit in the empty space between real device widths, so no
        /// shipping iPad lands near one. The fleet is 744 / 820 / 834 / 1024 / 1032.
        static func forPortraitWidth(_ width: Double) -> PadFamily {
            switch width {
            case ..<780: .compact
            case ..<1000: .standard
            default: .extended
            }
        }

        static func forScreen(_ size: CGSize) -> PadFamily {
            forPortraitWidth(Double(min(size.width, size.height)))
        }

        var margin: Double {
            switch self {
            case .compact: 6
            case .standard: 9
            case .extended: 3.5
            }
        }

        var gap: Double {
            switch self {
            case .compact: 12
            case .standard: 10
            case .extended: 7
            }
        }
    }

    /// Fitted key weights, in units of the letter-key width. Worst-case error
    /// against the measured native key is 0.56pt on `standard` and 0.15pt on
    /// `extended` (excluding the space bar, which absorbs the row remainder by
    /// construction and lands within 2.3pt).
    private enum PadWeight {
        /// Landscape command rows. The letter-row weights are orientation
        /// independent (every one reproduces within 0.01 of the portrait fit), but
        /// the command row is not: landscape gives the space bar more and the side
        /// keys less. Measured on 1133 / 1180 / 1210 / 1366 / 1376.
        enum Landscape {
            static let compactCommand = 1.021
            static let compactSpace = 5.770
            static let compactWide = 1.612
            static let standardCommand = 1.007
            static let standardSpace = 7.617
            static let standardWide = 1.503
            /// The 13-inch command row is absolute in landscape too.
            static let extendedSides: [Double] = [124, 123.5, 124, 191.5, 191.5]
            static let extendedSidesNoGlobe: [Double] = [123.5, 124, 191.5, 191.5]
            /// The compact home row is both less indented and has a shorter return
            /// key in landscape than in portrait.
            static let compactHomeRowIndent = 0.466
            static let compactReturn = 1.931
        }

        enum Compact {
            static let backspace = 1.239
            static let returnKey = 1.972
            static let leftShift = 1.0
            static let rightShift = 1.239
            static let homeRowIndent = 0.486
            static let command = 1.046
            static let space = 5.835
            static let commandWide = 1.679
        }

        enum Standard {
            static let tab = 1.292
            static let backspace = 1.292
            static let capsLock = 1.648
            static let returnKey = 2.120
            static let leftShift = 2.179
            static let rightShift = 1.589
            static let command = 1.067
            static let space = 7.284
            static let modeSwitchRight = 1.589
            static let hide = 1.594
        }

        enum Extended {
            static let tab = 1.601
            static let backspace = 1.601
            static let capsLock = 1.853
            static let returnKey = 1.853
            static let shift = 2.410
            static let command = 1.474
            static let mic = 1.482
            static let space = 6.523
            static let modeSwitchRight = 2.276
            static let hide = 2.272
        }
    }

    private static func character(_ value: Character) -> KeyboardKey { .character(String(value)) }

    /// Native's command row, in native's order: globe, mode switch, the dictation
    /// slot, space, a second mode switch, dismiss. We have no dictation, so that
    /// slot carries the emoji key — it is the one thing we own that belongs in a
    /// fixed-width command position.
    private static func padCommandRow(
        modeLabel: String,
        family: PadFamily,
        width: Double,
        margin: Double,
        gap: Double,
        landscape: Bool,
        includesGlobeKey: Bool
    ) -> KeyboardRow {
        // The 13-inch command row is the one place a proportional fit is provably
        // wrong: its side keys measure IDENTICALLY on 1024 and 1032 (93.5 / 93.5 /
        // 94 / 145 / 145) while the space bar grows by exactly the 8pt the screen
        // grew. So lay those out in points and let space take the remainder — the
        // weights are absolute widths, which sum to the content width and so
        // resolve to a unit of 1. Proportional weights here sat 3pt off native.
        if family == .extended {
            let sides: [Double] = landscape
                ? (includesGlobeKey ? PadWeight.Landscape.extendedSides
                                    : PadWeight.Landscape.extendedSidesNoGlobe)
                : (includesGlobeKey ? [93.5, 93.5, 94, 145, 145]
                                    : [93.5, 94, 145, 145])
            let keyCount = sides.count + 1
            let content = width - 2 * margin - Double(keyCount - 1) * gap
            let space = max(1, content - sides.reduce(0, +))
            var keys: [KeyboardKey] = includesGlobeKey ? [.globe] : []
            keys += [.modeSwitch(modeLabel), .emoji, .space, .modeSwitch(modeLabel), .hideKeyboard]
            let weights = Array(sides.prefix(sides.count - 2)) + [space] + Array(sides.suffix(2))
            return KeyboardRow(keys: keys, keyWeights: weights)
        }

        var keys: [KeyboardKey] = []
        var weights: [Double] = []
        let (narrow, space, wide, hide): (Double, Double, Double, Double) = switch (family, landscape) {
        case (.compact, false):
            (PadWeight.Compact.command, PadWeight.Compact.space,
             PadWeight.Compact.commandWide, PadWeight.Compact.commandWide)
        case (.compact, true):
            (PadWeight.Landscape.compactCommand, PadWeight.Landscape.compactSpace,
             PadWeight.Landscape.compactWide, PadWeight.Landscape.compactWide)
        case (_, true):
            (PadWeight.Landscape.standardCommand, PadWeight.Landscape.standardSpace,
             PadWeight.Landscape.standardWide, PadWeight.Landscape.standardWide)
        case (_, false):
            (PadWeight.Standard.command, PadWeight.Standard.space,
             PadWeight.Standard.modeSwitchRight, PadWeight.Standard.hide)
        }

        if includesGlobeKey {
            keys.append(.globe)
            weights.append(narrow)
        }
        keys.append(.modeSwitch(modeLabel))
        weights.append(narrow)
        keys.append(.emoji)
        weights.append(narrow)
        keys.append(.space)
        weights.append(space)
        keys.append(.modeSwitch(modeLabel))
        weights.append(wide)
        keys.append(.hideKeyboard)
        weights.append(hide)
        return KeyboardRow(keys: keys, keyWeights: weights)
    }

    /// The two punctuation keys native puts at the end of the bottom letter row.
    /// দাঁড়ি takes the position of the period, which is what it is.
    private static let padRowThreeTail: [KeyboardKey] = [
        .symbol(.literal(",")),
        .symbol(.dari)
    ]

    private static func padLetterRows(
        family: PadFamily,
        width: Double,
        margin: Double,
        gap: Double,
        landscape: Bool,
        includesGlobeKey: Bool
    ) -> [KeyboardRow] {
        let top = "qwertyuiop".map(character)
        let home = "asdfghjkl".map(character)
        let lower = "zxcvbnm".map(character)

        switch family {
        case .compact:
            return [
                KeyboardRow(
                    keys: top + [.backspace],
                    keyWeights: Array(repeating: 1.0, count: 10) + [PadWeight.Compact.backspace]
                ),
                KeyboardRow(
                    keys: home + [.returnKey],
                    keyWeights: Array(repeating: 1.0, count: 9)
                        + [landscape ? PadWeight.Landscape.compactReturn : PadWeight.Compact.returnKey],
                    leadingFlex: landscape
                        ? PadWeight.Landscape.compactHomeRowIndent
                        : PadWeight.Compact.homeRowIndent
                ),
                KeyboardRow(
                    keys: [.shift] + lower + padRowThreeTail + [.shift],
                    keyWeights: [PadWeight.Compact.leftShift]
                        + Array(repeating: 1.0, count: 9)
                        + [PadWeight.Compact.rightShift]
                ),
                padCommandRow(modeLabel: "123", family: family, width: width, margin: margin,
                              gap: gap, landscape: landscape, includesGlobeKey: includesGlobeKey)
            ]
        case .standard:
            return [
                KeyboardRow(
                    keys: [.tab] + top + [.backspace],
                    keyWeights: [PadWeight.Standard.tab]
                        + Array(repeating: 1.0, count: 10)
                        + [PadWeight.Standard.backspace]
                ),
                KeyboardRow(
                    keys: [.capsLock] + home + [.returnKey],
                    keyWeights: [PadWeight.Standard.capsLock]
                        + Array(repeating: 1.0, count: 9)
                        + [PadWeight.Standard.returnKey]
                ),
                KeyboardRow(
                    keys: [.shift] + lower + padRowThreeTail + [.shift],
                    keyWeights: [PadWeight.Standard.leftShift]
                        + Array(repeating: 1.0, count: 9)
                        + [PadWeight.Standard.rightShift]
                ),
                padCommandRow(modeLabel: ".?123", family: family, width: width, margin: margin,
                              gap: gap, landscape: landscape, includesGlobeKey: includesGlobeKey)
            ]
        case .extended:
            return [padNumberRow()] + [
                KeyboardRow(
                    keys: [.tab] + top + ["[", "]", "\\"].map { .symbol(.literal($0)) },
                    keyWeights: [PadWeight.Extended.tab] + Array(repeating: 1.0, count: 13)
                ),
                KeyboardRow(
                    keys: [.capsLock] + home + [";", "'"].map { .symbol(.literal($0)) } + [.returnKey],
                    keyWeights: [PadWeight.Extended.capsLock]
                        + Array(repeating: 1.0, count: 11)
                        + [PadWeight.Extended.returnKey]
                ),
                KeyboardRow(
                    keys: [.shift] + lower + padRowThreeTail + [.symbol(.literal("/"))] + [.shift],
                    keyWeights: [PadWeight.Extended.shift]
                        + Array(repeating: 1.0, count: 10)
                        + [PadWeight.Extended.shift]
                ),
                padCommandRow(modeLabel: ".?123", family: .extended, width: width, margin: margin,
                              gap: gap, landscape: landscape, includesGlobeKey: includesGlobeKey)
            ]
        }
    }

    /// The 13-inch number row. Bangla numerals rather than Latin ones: Obadh has
    /// no Latin digits anywhere, so mirroring native's `1234567890` would be
    /// mirroring a keyboard we are not.
    private static func padNumberRow() -> KeyboardRow {
        let digits = ["১", "২", "৩", "৪", "৫", "৬", "৭", "৮", "৯", "০"]
        let keys: [KeyboardKey] = [.symbol(.literal("`"))]
            + digits.map { .symbol(.literal($0)) }
            + [.symbol(.literal("-")), .symbol(.literal("="))]
            + [.backspace]
        return KeyboardRow(
            keys: keys,
            keyWeights: Array(repeating: 1.0, count: 13) + [PadWeight.Extended.backspace]
        )
    }

    /// The iPad numbers and symbols pages, on native's structure: bound native
    /// layout objects (iOS 26.5, Medium 744 / Large 834 / Grand 1032) show these
    /// pages reuse the letter page's geometry cell for cell, so only the content
    /// changes and switching pages never moves a key edge. Native's undo and redo
    /// cells have no extension equivalent and stay as inert spacers, keeping every
    /// other key where native draws it.
    ///
    /// Obadh's substitutions, everywhere: Bangla digits, ৳ in place of $ on the
    /// numbers page (with $ taking ¥'s cell on symbols), and plain ' and ".
    /// দাঁড়ি is on the letter page, so these pages keep native's period.
    /// The 13-inch has a single combined page, as native does.
    private static func padAlternateRows(
        page: KeyboardMode,
        family: PadFamily,
        width: Double,
        margin: Double,
        gap: Double,
        landscape: Bool,
        includesGlobeKey: Bool
    ) -> [KeyboardRow] {
        let letters = padLetterRows(family: family, width: width, margin: margin, gap: gap,
                                    landscape: landscape, includesGlobeKey: includesGlobeKey)
        let content = padAlternateContent(page: page, family: family)
        assert(content.count == letters.count - 1)
        var rows = zip(letters.dropLast(), content).map { letterRow, keys in
            assert(keys.count == letterRow.keys.count)
            return KeyboardRow(
                keys: keys,
                keyWeights: letterRow.keyWeights,
                customSpacingAfterKeyIndex: letterRow.customSpacingAfterKeyIndex,
                leadingFlex: letterRow.leadingFlex,
                trailingFlex: letterRow.trailingFlex
            )
        }
        rows.append(padCommandRow(modeLabel: "ABC", family: family, width: width, margin: margin,
                                  gap: gap, landscape: landscape, includesGlobeKey: includesGlobeKey))
        return rows
    }

    /// The content rows of an iPad alternate page, one entry per letter-page cell.
    private static func padAlternateContent(page: KeyboardMode, family: PadFamily) -> [[KeyboardKey]] {
        func symbols(_ text: String) -> [KeyboardKey] {
            text.split(separator: " ").map { .symbol(.literal(String($0))) }
        }
        let digits = symbols("১ ২ ৩ ৪ ৫ ৬ ৭ ৮ ৯ ০")
        let leading: [KeyboardKey] = family == .compact ? [] : [.tab]
        let inert: [KeyboardKey] = family == .compact ? [] : [.spacer]

        if family == .extended {
            return [
                symbols("`") + digits + symbols("< >") + [.backspace],
                [.tab] + symbols("[ ] { } # % ^ * + = \\ | ~"),
                [.spacer] + symbols("- / : ; ( ) $ & @ £ ৳") + [.returnKey],
                [.spacer, .spacer] + symbols("… . ,")
                    + [.symbol(.terminator("?")), .symbol(.terminator("!"))]
                    + symbols("' \" _ €") + [.spacer]
            ]
        }
        if page == .symbols {
            return [
                leading + digits + [.backspace],
                inert + symbols("€ £ $ _ ^ [ ] { }") + [.returnKey],
                [.modeSwitch("123")] + symbols("§ | ~ … \\ < >")
                    + [.symbol(.terminator("!")), .symbol(.terminator("?"))]
                    + [.modeSwitch("123")]
            ]
        }
        return [
            leading + digits + [.backspace],
            inert + symbols("@ # ৳ & * ( ) ' \"") + [.returnKey],
            [.modeSwitch("#+=")] + symbols("% - + = / ; : , .") + [.modeSwitch("#+=")]
        ]
    }

    /// `width` is the CURRENT layout width (it sizes the keys); `family` comes from
    /// the device's portrait width and does not change when the iPad rotates.
    static func padRows(
        for mode: KeyboardMode,
        width: Double,
        family: PadFamily,
        margin: Double,
        gap: Double,
        landscape: Bool,
        includesGlobeKey: Bool
    ) -> [KeyboardRow] {
        switch mode {
        case .letters:
            return padLetterRows(family: family, width: width, margin: margin, gap: gap,
                                 landscape: landscape, includesGlobeKey: includesGlobeKey)
        case .numbers, .symbols:
            return padAlternateRows(page: mode, family: family, width: width, margin: margin, gap: gap,
                                    landscape: landscape, includesGlobeKey: includesGlobeKey)
        }
    }

    static func rows(
        for mode: KeyboardMode,
        includesGlobeKey: Bool = false,
        isPad: Bool = false,
        width: Double = 0,
        family: PadFamily = .standard,
        landscape: Bool = false,
        margin: Double = 0,
        gap: Double = 0,
        field: KeyboardFieldPolicy = .init(),
        includesSearchExit: Bool = false
    ) -> [KeyboardRow] {
        if field.layout.isNumeric {
            return KeyboardFieldLayout.numericRows(field: field, includesGlobeKey: includesGlobeKey,
                                                   isPad: isPad, family: family)
        }
        let rows: [KeyboardRow]
        if isPad, width > 0 {
            rows = padRows(
                for: mode,
                width: width,
                family: family,
                margin: margin > 0 ? margin : family.margin,
                gap: gap > 0 ? gap : family.gap,
                landscape: landscape,
                includesGlobeKey: includesGlobeKey
            )
        } else {
            rows = phoneRows(for: mode, includesGlobeKey: includesGlobeKey, landscape: landscape,
                             includesSearchExit: includesSearchExit)
        }
        return KeyboardFieldLayout.adapt(rows, mode: mode, field: field, isPad: isPad,
                                         includesGlobeKey: includesGlobeKey)
    }

    private static let phonePunctuation: [KeyboardKey] = [
        .symbol(.dari), .symbol(.literal(".")), .symbol(.literal(",")),
        .symbol(.terminator("?")), .symbol(.terminator("!"))
    ]

    private static func phoneRows(for mode: KeyboardMode, includesGlobeKey: Bool, landscape: Bool,
                                  includesSearchExit: Bool) -> [KeyboardRow] {
        let alternateLeading: [KeyboardKey] = includesSearchExit ? [.modeSwitch("ABC"), .emoji] : [.modeSwitch("ABC")]
        return switch mode {
        case .letters:
            [
                KeyboardRow(keys: "qwertyuiop".map { .character(String($0)) }),
                phoneHomeRow("asdfghjkl".map { .character(String($0)) }),
                phoneLowerRow(edge: .shift, middle: "zxcvbnm".map { .character(String($0)) },
                              landscape: landscape, homeButton: includesGlobeKey),
                commandRow(leading: [.modeSwitch("123"), .emoji], includesGlobeKey: includesGlobeKey, landscape: landscape)
            ]
        case .numbers:
            [
                KeyboardRow(keys: ["১", "২", "৩", "৪", "৫", "৬", "৭", "৮", "৯", "০"].map { .symbol(.literal($0)) }),
                KeyboardRow(
                    keys: ["-", "/", ":", ";", "(", ")", "৳", "'", "@", "\""].map { .symbol(.literal($0)) }
                ),
                phoneLowerRow(edge: .modeSwitch("#+="), middle: phonePunctuation,
                              landscape: landscape, homeButton: includesGlobeKey),
                commandRow(leading: alternateLeading, includesGlobeKey: includesGlobeKey, landscape: landscape)
            ]
        case .symbols:
            [
                KeyboardRow(keys: ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { .symbol(.literal($0)) }),
                KeyboardRow(
                    keys: ["_", "\\", "|", "~", "<", ">", "&", "$", "€", "£"].map { .symbol(.literal($0)) }
                ),
                phoneLowerRow(edge: .modeSwitch("123"), middle: phonePunctuation,
                              landscape: landscape, homeButton: includesGlobeKey),
                commandRow(leading: alternateLeading, includesGlobeKey: includesGlobeKey, landscape: landscape)
            ]
        }
    }
}
