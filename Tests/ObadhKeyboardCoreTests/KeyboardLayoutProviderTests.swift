import XCTest
@testable import ObadhKeyboardCore

final class KeyboardLayoutProviderTests: XCTestCase {
    private let phoneWidth = 440.0
    private let sideInset = 6.67
    private let keySpacing = 6.0

    func testAllModesKeepFourNativeRows() {
        for mode in [KeyboardMode.letters, .numbers, .symbols] {
            let rows = KeyboardLayoutProvider.rows(for: mode)

            XCTAssertEqual(rows.count, 4)
        }
    }

    func testLetterModeUsesNativeQwertyRowCounts() {
        let rows = KeyboardLayoutProvider.rows(for: .letters)

        XCTAssertEqual(rows[0].keys.count, 10)
        XCTAssertEqual(rows[1].keys.count, 9)
        XCTAssertEqual(rows[2].keys.count, 9)
        XCTAssertEqual(rows[3].keys, [.modeSwitch("123"), .emoji, .space, .returnKey])
    }

    func testPunctuationModesUseMeasuredNativeRowCounts() {
        for mode in [KeyboardMode.numbers, .symbols] {
            let rows = KeyboardLayoutProvider.rows(for: mode)

            XCTAssertEqual(rows[0].keys.count, 10)
            XCTAssertEqual(rows[1].keys.count, 10)
            XCTAssertEqual(rows[2].keys.count, 7)
            XCTAssertEqual(rows[3].keys, [.modeSwitch("ABC"), .space, .returnKey])
        }
    }

    func testCommandRowsKeepNativeLikeBottomGeometryAcrossModes() {
        let letterBottom = KeyboardLayoutProvider.rows(for: .letters)[3]
        let numberBottom = KeyboardLayoutProvider.rows(for: .numbers)[3]
        let symbolBottom = KeyboardLayoutProvider.rows(for: .symbols)[3]

        // The leading block is native's measured 102.0: one key takes all of it,
        // two split it around a 6pt gap and land on 48.0 each. Space and return
        // never move, whatever leads the row.
        XCTAssertEqual(letterBottom.keyWeights, [48.0, 48.0, 210.67, 102.33])
        XCTAssertEqual(numberBottom.keyWeights, [102.0, 210.67, 102.33])
        XCTAssertEqual(symbolBottom.keyWeights, numberBottom.keyWeights)
    }

    func testNumberAndSymbolModesUseMeasuredNativePunctuationGrid() {
        for mode in [KeyboardMode.numbers, .symbols] {
            let rows = KeyboardLayoutProvider.rows(for: mode)

            XCTAssertNil(rows[0].keyWeights)
            XCTAssertNil(rows[1].keyWeights)
            XCTAssertEqual(rows[0].leadingFlex, 0)
            XCTAssertEqual(rows[1].leadingFlex, 0)
            XCTAssertEqual(rows[2].customSpacingAfterKeyIndex, [0: 14.67, 5: 14.67])
            XCTAssertEqual(rows[2].keyWeights, [50.33, 54.53, 54.53, 54.53, 54.53, 54.53, 50.33])
        }
    }

    func testNumberAndSymbolModesKeepIdenticalCommandGeometry() {
        let numberRows = KeyboardLayoutProvider.rows(for: .numbers)
        let symbolRows = KeyboardLayoutProvider.rows(for: .symbols)

        XCTAssertEqual(numberRows[2].keyWeights, symbolRows[2].keyWeights)
        XCTAssertEqual(numberRows[2].customSpacingAfterKeyIndex, symbolRows[2].customSpacingAfterKeyIndex)
        XCTAssertEqual(numberRows[3].keyWeights, symbolRows[3].keyWeights)
    }

    func testLetterRowsUseMeasuredNativePhoneGeometry() throws {
        let rows = KeyboardLayoutProvider.rows(for: .letters)
        let homeRow = rows[1]
        let lowerRow = rows[2]

        XCTAssertEqual(homeRow.leadingFlex, 21.33 / 37.33, accuracy: 0.001)
        XCTAssertEqual(homeRow.trailingFlex, 21.33 / 37.33, accuracy: 0.001)
        XCTAssertEqual(lowerRow.customSpacingAfterKeyIndex[0], 14.67)
        XCTAssertEqual(lowerRow.customSpacingAfterKeyIndex[7], 14.67)

        let weights = try XCTUnwrap(lowerRow.keyWeights)
        XCTAssertEqual(weights[0], 50.33 / 37.33, accuracy: 0.001)
        XCTAssertEqual(weights[8], 50.33 / 37.33, accuracy: 0.001)
    }

    func testNumberAndSymbolPunctuationRowsResolveToMeasuredNativeFrames() {
        let availableWidth = phoneWidth - 2 * sideInset
        for mode in [KeyboardMode.numbers, .symbols] {
            let row = KeyboardLayoutProvider.rows(for: mode)[2]
            let frames = KeyboardLayoutGeometry.keyFrames(
                for: row,
                availableWidth: availableWidth,
                keySpacing: keySpacing
            )

            XCTAssertEqual(frames.count, 7)
            XCTAssertEqual(frames[0].width, 50.33, accuracy: 0.05)
            XCTAssertEqual(frames[1].width, 54.53, accuracy: 0.05)
            XCTAssertEqual(frames[5].width, 54.53, accuracy: 0.05)
            XCTAssertEqual(frames[6].width, 50.33, accuracy: 0.05)
            XCTAssertEqual(frames[1].x - frames[0].x - frames[0].width, 14.67, accuracy: 0.01)
            XCTAssertEqual(frames[2].x - frames[1].x - frames[1].width, 6.0, accuracy: 0.01)
            XCTAssertEqual(frames[6].x - frames[5].x - frames[5].width, 14.67, accuracy: 0.01)
        }
    }

    func testNumberAndSymbolSecondRowsResolveToMeasuredTenKeyFrames() {
        let availableWidth = phoneWidth - 2 * sideInset
        for mode in [KeyboardMode.numbers, .symbols] {
            let frames = KeyboardLayoutGeometry.keyFrames(
                for: KeyboardLayoutProvider.rows(for: mode)[1],
                availableWidth: availableWidth,
                keySpacing: keySpacing
            )

            XCTAssertEqual(frames.count, 10)
            XCTAssertEqual(frames[0].x + sideInset, 6.67, accuracy: 0.01)
            XCTAssertEqual(frames[0].width, 37.27, accuracy: 0.02)
            XCTAssertEqual(frames[9].width, 37.27, accuracy: 0.02)
            XCTAssertEqual(frames[1].x - frames[0].x - frames[0].width, 6.0, accuracy: 0.01)
        }
    }

    func testLetterRowsResolveToMeasuredNativeFrames() {
        let rows = KeyboardLayoutProvider.rows(for: .letters)
        let availableWidth = phoneWidth - 2 * sideInset

        let topRow = KeyboardLayoutGeometry.keyFrames(
            for: rows[0],
            availableWidth: availableWidth,
            keySpacing: keySpacing
        )
        XCTAssertEqual(topRow.count, 10)
        XCTAssertEqual(topRow[0].x + sideInset, 6.67, accuracy: 0.01)
        XCTAssertEqual(topRow[0].width, 37.27, accuracy: 0.01)
        XCTAssertEqual(topRow[1].x - topRow[0].x - topRow[0].width, 6.0, accuracy: 0.01)

        let homeRow = KeyboardLayoutGeometry.keyFrames(
            for: rows[1],
            availableWidth: availableWidth,
            keySpacing: keySpacing
        )
        XCTAssertEqual(homeRow.count, 9)
        XCTAssertEqual(homeRow[0].key, .character("a"))
        XCTAssertEqual(homeRow[0].x + sideInset, 28.0, accuracy: 0.02)
        XCTAssertEqual(homeRow[0].width, 37.33, accuracy: 0.02)
        XCTAssertEqual(homeRow[1].x - homeRow[0].x - homeRow[0].width, 6.0, accuracy: 0.01)

        let lowerRow = KeyboardLayoutGeometry.keyFrames(
            for: rows[2],
            availableWidth: availableWidth,
            keySpacing: keySpacing
        )
        XCTAssertEqual(lowerRow.count, 9)
        XCTAssertEqual(lowerRow[0].key, .shift)
        XCTAssertEqual(lowerRow[1].key, .character("z"))
        XCTAssertEqual(lowerRow[0].width, 50.25, accuracy: 0.03)
        XCTAssertEqual(lowerRow[1].width, 37.26, accuracy: 0.03)
        XCTAssertEqual(lowerRow[1].x - lowerRow[0].x - lowerRow[0].width, 14.67, accuracy: 0.01)
        XCTAssertEqual(lowerRow[8].x - lowerRow[7].x - lowerRow[7].width, 14.67, accuracy: 0.01)
    }

    func testCommandRowFramesStayStableAcrossModes() {
        let availableWidth = phoneWidth - 2 * sideInset
        for mode in [KeyboardMode.letters] {
            let row = KeyboardLayoutProvider.rows(for: mode)[3]
            let frames = KeyboardLayoutGeometry.keyFrames(
                for: row,
                availableWidth: availableWidth,
                keySpacing: keySpacing
            )

            XCTAssertEqual(frames.count, 4)
            XCTAssertEqual(frames[0].width, 47.96, accuracy: 0.03)
            XCTAssertEqual(frames[1].width, 47.96, accuracy: 0.03)
            XCTAssertEqual(frames[2].width, 210.50, accuracy: 0.05)
            XCTAssertEqual(frames[3].width, 102.25, accuracy: 0.05)
            XCTAssertEqual(frames[1].x - frames[0].x - frames[0].width, 6.0, accuracy: 0.01)
            XCTAssertEqual(frames[2].x - frames[1].x - frames[1].width, 6.0, accuracy: 0.01)
            XCTAssertEqual(frames[3].x - frames[2].x - frames[2].width, 6.0, accuracy: 0.01)
        }
    }

    /// The punctuation pages have a single leading key, so it takes the whole
    /// leading block. Its width is native's measured 102.0 rather than a reuse of
    /// `returnKeyWidth` (102.33), which is what these expectations used to encode:
    /// the resulting space and return, 210.50 and 102.25, land closer to the
    /// 210.7 / 102.3 measured off the native keyboard at this width than the old
    /// 210.33 / 102.16 did.
    func testPunctuationCommandRowsResolveToMeasuredNativeFrames() {
        let availableWidth = phoneWidth - 2 * sideInset
        for mode in [KeyboardMode.numbers, .symbols] {
            let frames = KeyboardLayoutGeometry.keyFrames(
                for: KeyboardLayoutProvider.rows(for: mode)[3],
                availableWidth: availableWidth,
                keySpacing: keySpacing
            )

            XCTAssertEqual(frames.count, 3)
            XCTAssertEqual(frames[0].width, 101.92, accuracy: 0.05)
            XCTAssertEqual(frames[1].width, 210.50, accuracy: 0.05)
            XCTAssertEqual(frames[2].width, 102.25, accuracy: 0.05)
            XCTAssertEqual(frames[1].x - frames[0].x - frames[0].width, 6.0, accuracy: 0.01)
            XCTAssertEqual(frames[2].x - frames[1].x - frames[1].width, 6.0, accuracy: 0.01)
        }
    }

    /// Native's bound layout objects on a 440pt phone in landscape (722pt view,
    /// 4pt sides, 6pt gaps): leading 138, space 426, return 138.
    func testPhoneLandscapeCommandRowMatchesNative() throws {
        for mode: KeyboardMode in [.letters, .numbers, .symbols] {
            let row = try XCTUnwrap(KeyboardLayoutProvider.rows(for: mode, landscape: true).last)
            let frames = KeyboardLayoutGeometry.keyFrames(for: row, availableWidth: 722 - 8, keySpacing: 6)
            let space = try XCTUnwrap(frames.first { $0.key == .space })
            let returnKey = try XCTUnwrap(frames.first { $0.key == .returnKey })
            let leadingEnd = try XCTUnwrap(frames.last { $0.key != .space && $0.key != .returnKey && $0.x < space.x })
            XCTAssertEqual(space.width, 426, accuracy: 0.5, "\(mode)")
            XCTAssertEqual(returnKey.width, 138, accuracy: 0.5, "\(mode)")
            XCTAssertEqual(leadingEnd.x + leadingEnd.width, 138, accuracy: 0.5, "\(mode): the leading block ends where native's single key does")
        }
    }

    func testPhonePortraitCommandRowIsUnchanged() throws {
        let row = try XCTUnwrap(KeyboardLayoutProvider.rows(for: .letters).last)
        let frames = KeyboardLayoutGeometry.keyFrames(for: row, availableWidth: 440 - 13.34, keySpacing: 6)
        XCTAssertEqual(try XCTUnwrap(frames.first { $0.key == .returnKey }).width, 102.33, accuracy: 0.5)
    }


    /// Native's bound layout objects on a 375pt home-button phone: five cells on
    /// every page (mode, globe, dictation, space, return); emoji takes dictation's.
    func testHomeButtonPhoneCommandRowMatchesNative() throws {
        let native: [(landscape: Bool, available: Double, cells: [[Double]])] = [
            (false, 375 - 13, [[0, 40], [46, 40], [92, 31], [129, 141], [276, 86]]),
            (true, 667 - 144, [[0, 47], [53, 47], [106, 36], [148, 269], [423, 100]])
        ]
        for page in native {
            for mode: KeyboardMode in [.letters, .numbers, .symbols] {
                let row = try XCTUnwrap(KeyboardLayoutProvider.rows(for: mode, includesGlobeKey: true,
                                                                    landscape: page.landscape).last)
                XCTAssertEqual(Array(row.keys.dropFirst()), [.globe, .emoji, .space, .returnKey], "\(mode)")
                let frames = KeyboardLayoutGeometry.keyFrames(for: row, availableWidth: page.available, keySpacing: 6)
                for (frame, expected) in zip(frames, page.cells) {
                    XCTAssertEqual(frame.x, expected[0], accuracy: 0.5, "\(mode) \(frame.key)")
                    XCTAssertEqual(frame.width, expected[1], accuracy: 0.5, "\(mode) \(frame.key)")
                }
            }
        }
    }

    /// Syntax fields keep the page's own leading block and return, in every
    /// orientation, and take each shortcut out of the space bar.
    func testFieldShortcutsKeepTheCommandRowGeometry() throws {
        let email = KeyboardFieldPolicy(traits: .init(kind: .email))
        for (landscape, available, returnWidth, letter) in [(false, 440 - 13.34, 102.33, 37.33), (true, 722 - 8, 138, 66)] {
            let plain = try XCTUnwrap(KeyboardLayoutProvider.rows(for: .letters, landscape: landscape).last)
            let field = try XCTUnwrap(KeyboardLayoutProvider.rows(for: .letters, landscape: landscape, field: email).last)
            let plainFrames = KeyboardLayoutGeometry.keyFrames(for: plain, availableWidth: available, keySpacing: 6)
            let frames = KeyboardLayoutGeometry.keyFrames(for: field, availableWidth: available, keySpacing: 6)
            XCTAssertEqual(frames.last?.key, KeyboardKey.returnKey)
            XCTAssertEqual(try XCTUnwrap(frames.last).width, returnWidth, accuracy: 0.5)
            let at = try XCTUnwrap(frames.first { $0.key == KeyboardKey.symbol(.literal("@")) })
            XCTAssertEqual(at.width, letter, accuracy: 0.5)
            let plainSpace = try XCTUnwrap(plainFrames.first { $0.key == .space })
            XCTAssertEqual(at.x, plainSpace.x, accuracy: 0.01, "the first shortcut starts where space did")
        }
    }

}
