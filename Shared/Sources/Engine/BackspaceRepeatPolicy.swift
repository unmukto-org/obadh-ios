import Foundation

struct BackspaceRepeatStage: Equatable {
    let unit: BackspaceDeletionUnit
    let interval: TimeInterval
}

/// Held-delete timing, read from iOS 26.5 UIKitCore (`_UIKeyboardStateManager`
/// startAutoDeleteTimer / completeHandleAutoDelete): the first delete happens on
/// touch-down (the caller does that), repeating starts after 0.5 s at one
/// character every 0.1 s, and after 20 repeats it deletes a whole word every
/// 0.35 s. A slow, even character repeat keeps short corrections controllable;
/// word deletion takes over for clearing a phrase.
struct BackspaceRepeatPolicy {
    static let nativeLike = Self(
        initialDelay: 0.5,
        characterInterval: 0.1,
        characterRepeatsBeforeWords: 20,
        wordInterval: 0.35
    )

    let initialDelay: TimeInterval
    let characterInterval: TimeInterval
    let characterRepeatsBeforeWords: Int
    let wordInterval: TimeInterval

    /// The repeat to perform after `completedRepeats` repeats have already run,
    /// and the wait before the one after it.
    func stage(completedRepeats: Int) -> BackspaceRepeatStage {
        completedRepeats < characterRepeatsBeforeWords
            ? BackspaceRepeatStage(unit: .character, interval: characterInterval)
            : BackspaceRepeatStage(unit: .word, interval: wordInterval)
    }
}
