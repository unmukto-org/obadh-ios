import XCTest
@testable import ObadhKeyboardCore

/// iPhone letter pages against native's bound layout objects (iOS 26.5 render
/// caps, portrait). Native keeps a 6pt gap and a 6.67pt side margin at every
/// width, so the small phones are checked with the same constants as the large.
final class KeyboardPhoneGeometryTests: XCTestCase {
    private typealias Native = (width: Double, homeButton: Bool, rows: [[[Double]]])

    private let native: [Native] = [
        (375, true, [
            [[6.5, 31], [43.5, 30.5], [80, 31], [117, 30.5], [153.5, 31], [190.5, 31], [227.5, 30.5], [264, 31], [301, 30.5], [337.5, 31]],
            [[25, 30.5], [61.5, 31], [98.5, 31], [135.5, 30.5], [172, 31], [209, 30.5], [245.5, 31], [282.5, 31], [319.5, 30.5]],
            [[6.5, 42], [61.5, 31], [98.5, 31], [135.5, 30.5], [172, 31], [209, 30.5], [245.5, 31], [282.5, 31], [326.5, 42]],
            [[6.5, 40], [52.5, 40], [98.5, 31], [135.5, 141], [282.5, 86]]
        ]),
        (393, false, [
            [[6.67, 32.33], [45, 32.67], [83.67, 32.67], [122.33, 32.67], [161, 32.67], [199.67, 32.33], [238, 32.67], [276.67, 32.67], [315.33, 32.67], [354, 32.67]],
            [[25.67, 32.67], [64.33, 32.67], [103, 32.67], [141.67, 32.67], [180.33, 32.33], [218.67, 32.67], [257.33, 32.67], [296, 32.67], [334.67, 32.67]],
            [[6.67, 44], [64.33, 32.67], [103, 32.67], [141.67, 32.67], [180.33, 32.33], [218.67, 32.67], [257.33, 32.67], [296, 32.67], [342.33, 44.33]],
            [[103, 187], [296, 90.67]]
        ]),
        (440, false, [
            [[6.67, 37], [49.67, 37.33], [93, 37.33], [136.33, 37.33], [179.67, 37.33], [223, 37.33], [266.33, 37.33], [309.67, 37.33], [353, 37.33], [396.33, 37.33]],
            [[28, 37.33], [71.33, 37.33], [114.67, 37.33], [158, 37.33], [201.33, 37.33], [244.67, 37.33], [288, 37.33], [331.33, 37.33], [374.67, 37.33]],
            [[6.67, 50], [71.33, 37.33], [114.67, 37.33], [158, 37.33], [201.33, 37.33], [244.67, 37.33], [288, 37.33], [331.33, 37.33], [383.33, 50.33]],
            [[114.67, 210.67], [331.33, 102.33]]
        ]),
    ]

    func testPhoneLetterPagesMatchNativeCaps() {
        let margin = 6.67, gap = 6.0
        for page in native {
            let rows = KeyboardLayoutProvider.rows(for: .letters, includesGlobeKey: page.homeButton)
            for (rowIndex, nativeRow) in page.rows.enumerated() {
                var frames = KeyboardLayoutGeometry.keyFrames(for: rows[rowIndex], availableWidth: page.width - 2 * margin,
                                                              keySpacing: gap)
                // Notched phones: native's mode block is one cell where Obadh
                // splits it into 123 and emoji, so only space and return compare.
                if rowIndex == 3, !page.homeButton { frames = frames.filter { $0.key == .space || $0.key == .returnKey } }
                XCTAssertEqual(frames.count, nativeRow.count, "\(page.width) row \(rowIndex)")
                for (cell, expected) in zip(frames, nativeRow) {
                    XCTAssertEqual(cell.x + margin, expected[0], accuracy: 0.5, "\(page.width) row \(rowIndex) \(cell.key) x")
                    XCTAssertEqual(cell.width, expected[1], accuracy: 0.5, "\(page.width) row \(rowIndex) \(cell.key) width")
                }
            }
        }
    }
}
