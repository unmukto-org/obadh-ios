import Foundation

/// Field-specific content reuses the measured QWERTY geometry. It never changes
/// a key's output through transliteration: syntax keys are literal symbols.
enum KeyboardFieldLayout {
    static func adapt(_ rows: [KeyboardRow], mode: KeyboardMode, field: KeyboardFieldPolicy,
                      isPad: Bool, includesGlobeKey: Bool) -> [KeyboardRow] {
        var rows = rows.map { row in
            KeyboardRow(keys: row.keys.map {
                if $0 == .emoji && !field.allowsEmoji { return .spacer }
                return asciiKey($0, enabled: field.usesASCIISymbols)
            },
                        keyWeights: row.keyWeights, customSpacingAfterKeyIndex: row.customSpacingAfterKeyIndex,
                        leadingFlex: row.leadingFlex, trailingFlex: row.trailingFlex)
        }
        guard mode == .letters else { return rows }
        let shortcuts: [KeyboardKey]
        switch field.layout {
        case .email: shortcuts = [literal("@"), literal(".")]
        case .url: shortcuts = [literal("/"), literal(".")]
        case .webSearch: shortcuts = [literal(".")]
        case .social: shortcuts = [literal("@"), literal("#")]
        default: return rows
        }
        if isPad {
            // All iPad families already have punctuation next to the lower letters.
            // Replace those cells instead of squeezing the command row or losing
            // its globe, microphone, or keyboard-dismiss controls.
            rows = rows.map { row in
                var shortcutIndex = 0
                let keys = row.keys.map { key -> KeyboardKey in
                    guard case .symbol(let symbol) = key,
                          symbol.output == "," || symbol.output == "।" || symbol.output == ".",
                          shortcutIndex < shortcuts.count else { return key }
                    defer { shortcutIndex += 1 }
                    return shortcuts[shortcutIndex]
                }
                return KeyboardRow(keys: keys, keyWeights: row.keyWeights,
                                   customSpacingAfterKeyIndex: row.customSpacingAfterKeyIndex,
                                   leadingFlex: row.leadingFlex, trailingFlex: row.trailingFlex)
            }
        } else if let commandRow = phoneFieldCommandRow(rows[rows.count - 1], shortcuts: shortcuts,
                                                         centre: field.layout == .url ? literal(".com") : .space) {
            rows[rows.count - 1] = commandRow
        }
        return rows
    }

    /// The phone command row of a syntax field, derived from the page's own row
    /// so it keeps that row's geometry (portrait, landscape or home-button): the
    /// leading block and return stay put, and each syntax key takes one letter
    /// width plus a gap out of the space bar. An emoji cell the field disallows
    /// is folded back into the leading block rather than left blank.
    private static func phoneFieldCommandRow(_ row: KeyboardRow, shortcuts: [KeyboardKey],
                                             centre: KeyboardKey) -> KeyboardRow? {
        guard let weights = row.keyWeights, let spaceIndex = row.keys.firstIndex(of: .space) else { return nil }
        // Row weights are points at the row's reference width, with 6pt gaps; a
        // letter is a tenth of that width less the top row's nine gaps.
        let gap = 6.0
        let letter = (weights.reduce(0, +) + Double(weights.count - 1) * gap - 9 * gap) / 10
        let leadingWeights = weights[..<spaceIndex]
        let leadingSpan = leadingWeights.reduce(0, +) + Double(leadingWeights.count - 1) * gap
        let leading = row.keys[..<spaceIndex].filter { $0 != .spacer }
        let each = (leadingSpan - Double(leading.count - 1) * gap) / Double(leading.count)
        let centreWidth = weights[spaceIndex] - Double(shortcuts.count) * (letter + gap)
        let middle: [KeyboardKey] = shortcuts.count == 2
            ? [shortcuts[0], centre, shortcuts[1]] : [centre] + shortcuts
        let middleWeights = shortcuts.count == 2
            ? [letter, centreWidth, letter] : [centreWidth] + Array(repeating: letter, count: shortcuts.count)
        return KeyboardRow(
            keys: Array(leading) + middle + row.keys[(spaceIndex + 1)...],
            keyWeights: Array(repeating: each, count: leading.count) + middleWeights
                + weights[(spaceIndex + 1)...]
        )
    }

    static func numericRows(field: KeyboardFieldPolicy, includesGlobeKey: Bool,
                            isPad: Bool, family: KeyboardLayoutProvider.PadFamily) -> [KeyboardRow] {
        var rows = ["123", "456", "789"].map { digits in
            KeyboardRow(keys: digits.map { literal(String($0)) })
        }
        var left: [KeyboardKey] = []
        if field.layout == .decimalPad { left.append(literal(field.traits.decimalSeparator)) }
        if field.layout == .phonePad { left.append(literal("+")) }
        if includesGlobeKey { left.append(.globe) }
        if left.isEmpty { left = [.spacer] }
        rows.append(KeyboardRow(keys: left + [literal("0"), .backspace],
                                keyWeights: Array(repeating: 1.0 / Double(left.count), count: left.count) + [1, 1]))
        if isPad {
            // A compact pad uses the same four rows. Wider iPads retain a path
            // to dismiss and to activate an explicit host action.
            var commands: [KeyboardKey] = [.hideKeyboard]
            if field.traits.returnAction != .default { commands.insert(.returnKey, at: 0) }
            if family == .extended {
                rows.insert(KeyboardRow(keys: commands), at: 0)
            } else {
                let bottom = rows.removeLast()
                rows.append(KeyboardRow(keys: bottom.keys + commands,
                                        keyWeights: (bottom.keyWeights ?? []) + Array(repeating: 0.65, count: commands.count)))
            }
        }
        return rows
    }

    static func asciiKey(_ key: KeyboardKey, enabled: Bool) -> KeyboardKey {
        guard enabled, case .symbol(let symbol) = key else { return key }
        let output: String
        switch symbol.output {
        case "।": output = "."
        case ".": output = "'" // The prose page already has a separate দাঁড়ি cell.
        case "৳": output = "$"
        default: output = asciiDigits(symbol.output)
        }
        return literal(output)
    }

    static func secondary(for key: KeyboardKey, field: KeyboardFieldPolicy) -> KeyboardSymbol? {
        guard let secondary = key.padSecondary else { return nil }
        guard field.usesASCIISymbols else { return secondary }
        let output = secondary.output == "৳" ? "$" : asciiDigits(secondary.output)
        return .literal(output)
    }

    private static func asciiDigits(_ value: String) -> String {
        String(value.unicodeScalars.map { scalar -> Character in
            if (0x09E6...0x09EF).contains(scalar.value) {
                return Character(UnicodeScalar(scalar.value - 0x09E6 + 0x30)!)
            }
            return Character(scalar)
        })
    }

    private static func literal(_ text: String) -> KeyboardKey { .symbol(.literal(text)) }
}
