import XCTest
@testable import ObadhKeyboardCore

/// iPad pages against native's bound layout objects (iOS 26.5 render caps, portrait):
/// Medium 744, Large 834, Grand 1032. Native's undo and redo cells are left out;
/// Obadh keeps them as inert spacers.
final class KeyboardPadAlternatePageTests: XCTestCase {
    private typealias Native = (family: KeyboardLayoutProvider.PadFamily, width: Double, mode: KeyboardMode, rows: [[[Double]]])

    private let native: [Native] = [
        (.compact, 744, .letters, [
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]],
            [[32.5, 54.5], [99, 54.5], [165.5, 54.5], [232, 54.5], [298.5, 54], [364.5, 54.5], [431, 54.5], [497.5, 54.5], [564, 54.5], [630.5, 107.5]],
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]]
        ]),
        (.compact, 744, .numbers, [
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]],
            [[32.5, 54.5], [99, 54.5], [165.5, 54.5], [232, 54.5], [298.5, 54], [364.5, 54.5], [431, 54.5], [497.5, 54.5], [564, 54.5], [630.5, 107.5]],
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]]
        ]),
        (.compact, 744, .symbols, [
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]],
            [[32.5, 54.5], [99, 54.5], [165.5, 54.5], [232, 54.5], [298.5, 54], [364.5, 54.5], [431, 54.5], [497.5, 54.5], [564, 54.5], [630.5, 107.5]],
            [[6, 54.5], [72.5, 54.5], [139, 54.5], [205.5, 54], [271.5, 54.5], [338, 54.5], [404.5, 54.5], [471, 54.5], [537.5, 54.5], [604, 54.5], [670.5, 67.5]]
        ]),
        (.standard, 834, .letters, [
            [[9, 72.5], [91.5, 56], [157.5, 56.5], [224, 56], [290, 56], [356, 56], [422, 56], [488, 56], [554, 56], [620, 56.5], [686.5, 56], [752.5, 72.5]],
            [[9, 92.5], [111.5, 56], [177.5, 56], [243.5, 56], [309.5, 56], [375.5, 56.5], [442, 56], [508, 56], [574, 56], [640, 56], [706, 119]],
            [[9, 122], [141, 56], [207, 56.5], [273.5, 56], [339.5, 56], [405.5, 56], [471.5, 56], [537.5, 56], [603.5, 56.5], [670, 56], [736, 89]]
        ]),
        (.standard, 834, .numbers, [
            [[9, 72.5], [91.5, 56], [157.5, 56.5], [224, 56], [290, 56], [356, 56], [422, 56], [488, 56], [554, 56], [620, 56.5], [686.5, 56], [752.5, 72.5]],
            [[111.5, 56], [177.5, 56], [243.5, 56], [309.5, 56], [375.5, 56.5], [442, 56], [508, 56], [574, 56], [640, 56], [706, 119]],
            [[9, 122], [141, 56], [207, 56.5], [273.5, 56], [339.5, 56], [405.5, 56], [471.5, 56], [537.5, 56], [603.5, 56.5], [670, 56], [736, 89]]
        ]),
        (.standard, 834, .symbols, [
            [[9, 72.5], [91.5, 56], [157.5, 56.5], [224, 56], [290, 56], [356, 56], [422, 56], [488, 56], [554, 56], [620, 56.5], [686.5, 56], [752.5, 72.5]],
            [[111.5, 56], [177.5, 56], [243.5, 56], [309.5, 56], [375.5, 56.5], [442, 56], [508, 56], [574, 56], [640, 56], [706, 119]],
            [[9, 122], [141, 56], [207, 56.5], [273.5, 56], [339.5, 56], [405.5, 56], [471.5, 56], [537.5, 56], [603.5, 56.5], [670, 56], [736, 89]]
        ]),
        (.extended, 1032, .letters, [
            [[3.5, 64], [74.5, 64], [145.5, 64], [216.5, 64], [287.5, 64], [358.5, 64], [429.5, 64], [500.5, 64], [571.5, 64], [642.5, 64], [713.5, 63.5], [784, 64], [855, 64], [926, 102.5]],
            [[3.5, 102.5], [113, 64], [184, 64], [255, 63.5], [325.5, 64], [396.5, 64], [467.5, 64], [538.5, 64], [609.5, 64], [680.5, 64], [751.5, 64], [822.5, 64], [893.5, 64], [964.5, 64]],
            [[3.5, 118.5], [129, 64], [200, 64], [271, 64], [342, 64], [413, 64], [484, 64], [555, 64], [626, 64], [697, 64], [768, 64], [839, 64], [910, 118.5]],
            [[3.5, 154], [164.5, 64], [235.5, 64], [306.5, 64], [377.5, 64], [448.5, 64], [519.5, 64], [590.5, 64], [661.5, 64], [732.5, 64], [803.5, 64], [874.5, 154]]
        ]),
        (.extended, 1032, .numbers, [
            [[3.5, 64], [74.5, 64], [145.5, 64], [216.5, 64], [287.5, 64], [358.5, 64], [429.5, 64], [500.5, 64], [571.5, 64], [642.5, 64], [713.5, 63.5], [784, 64], [855, 64], [926, 102.5]],
            [[3.5, 102.5], [113, 64], [184, 64], [255, 63.5], [325.5, 64], [396.5, 64], [467.5, 64], [538.5, 64], [609.5, 64], [680.5, 64], [751.5, 64], [822.5, 64], [893.5, 64], [964.5, 64]],
            [[129, 64], [200, 64], [271, 64], [342, 64], [413, 64], [484, 64], [555, 64], [626, 64], [697, 64], [768, 64], [839, 64], [910, 118.5]],
            [[235.5, 64], [306.5, 64], [377.5, 64], [448.5, 64], [519.5, 64], [590.5, 64], [661.5, 64], [732.5, 64], [803.5, 64]]
        ]),
    ]

    private func visibleFrames(_ family: KeyboardLayoutProvider.PadFamily, width: Double, mode: KeyboardMode,
                               landscape: Bool = false) -> [[KeyboardKeyFrame]] {
        KeyboardLayoutProvider.rows(for: mode, isPad: true, width: width, family: family, landscape: landscape)
            .map { row in
                KeyboardLayoutGeometry.keyFrames(for: row, availableWidth: width - 2 * family.margin,
                                                 keySpacing: family.gap)
                    .filter { $0.key != .spacer }
            }
    }

    func testPadPagesMatchNativeCaps() {
        for page in native {
            let frames = visibleFrames(page.family, width: page.width, mode: page.mode)
            for (rowIndex, nativeRow) in page.rows.enumerated() {
                let row = frames[rowIndex]
                XCTAssertEqual(row.count, nativeRow.count, "\(page.width) \(page.mode) row \(rowIndex)")
                for (cell, expected) in zip(row, nativeRow) {
                    XCTAssertEqual(cell.x + page.family.margin, expected[0], accuracy: 0.5,
                                   "\(page.width) \(page.mode) row \(rowIndex) \(cell.key) x")
                    XCTAssertEqual(cell.width, expected[1], accuracy: 0.5,
                                   "\(page.width) \(page.mode) row \(rowIndex) \(cell.key) width")
                }
            }
        }
    }

    /// Switching pages never moves a key edge, in either orientation.
    func testAlternatePagesKeepTheLetterGeometry() {
        let devices: [(KeyboardLayoutProvider.PadFamily, Double, Double)] = [
            (.compact, 744, 1133), (.standard, 820, 1180), (.standard, 834, 1210),
            (.extended, 1024, 1366), (.extended, 1032, 1376)
        ]
        for (family, portrait, landscapeWidth) in devices {
            for (width, landscape) in [(portrait, false), (landscapeWidth, true)] {
                let rows = { (mode: KeyboardMode) in
                    KeyboardLayoutProvider.rows(for: mode, isPad: true, width: width, family: family, landscape: landscape)
                        .map { KeyboardLayoutGeometry.keyFrames(for: $0, availableWidth: width - 2 * family.margin,
                                                                keySpacing: family.gap).map { [$0.x, $0.width] } }
                }
                let letters = rows(.letters)
                for mode in [KeyboardMode.numbers, .symbols] {
                    XCTAssertEqual(rows(mode).dropLast(), letters.dropLast(), "\(width) \(mode)")
                }
            }
        }
    }

    func testThirteenInchHasOneCombinedPage() {
        let numbers = KeyboardLayoutProvider.rows(for: .numbers, isPad: true, width: 1032, family: .extended)
        XCTAssertEqual(KeyboardLayoutProvider.rows(for: .symbols, isPad: true, width: 1032, family: .extended), numbers)
        let keys = numbers.flatMap(\.keys)
        XCTAssertFalse(keys.contains(.modeSwitch("#+=")))
        XCTAssertEqual(keys.filter { $0 == .backspace }.count, 1)
        XCTAssertTrue(keys.contains(.symbol(.literal("৳"))))
        XCTAssertTrue(keys.contains(.symbol(.literal("$"))))
    }
}
