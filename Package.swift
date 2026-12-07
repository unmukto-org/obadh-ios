// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ObadhIOSSupport",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ObadhKeyboardCore", targets: ["ObadhKeyboardCore"]),
        .executable(name: "typing-accuracy-report", targets: ["TypingAccuracyReport"]),
        .executable(name: "swipe-eval", targets: ["SwipeEval"])
    ],
    targets: [
        .target(name: "TypingAccuracyMetrics", path: "Tools/TypingAccuracy/Core"),
        .executableTarget(name: "TypingAccuracyReport", dependencies: ["TypingAccuracyMetrics"], path: "Tools/TypingAccuracy/Report"),
        .testTarget(name: "TypingAccuracyMetricsTests", dependencies: ["TypingAccuracyMetrics"]),
        .target(
            name: "ObadhKeyboardCore",
            path: "Shared/Sources",
            exclude: [
                "Design",
                "Appearance/KeyboardThemeUIKit.swift",
                "Appearance/KeyboardThemePreviewView.swift",
                "VoiceUI",
                "VoiceGlow",
                "Keyboard/Emoji/EmojiPanelView.swift",
                "Keyboard/Emoji/EmojiVariantPopoverView.swift",
                "Keyboard/KeyboardDebugChannel.swift",
                "Keyboard/Media/MediaCell.swift",
                "Keyboard/Media/MediaFramePlayer.swift",
                "Keyboard/Media/MediaGridLayout.swift",
                "Keyboard/Media/MediaPanelView.swift",
                "Keyboard/Media/MediaStateView.swift",
                "Keyboard/Media/MediaSupport.swift",
                "Settings/KeyboardSizingLog.swift",
                "Settings/KeystrokeProfile.swift",
                "Keyboard/KeyboardFeedbackController.swift",
                "Keyboard/KeyboardKeyButton.swift",
                "Keyboard/KeyboardKeyPreviewCallout.swift",
                "Keyboard/KeyboardRowView.swift",
                "Keyboard/KeyboardTouchSurfaceView.swift",
                "Keyboard/KeyboardVariantPopupView.swift",
                "Keyboard/SuggestionBarView.swift",
                "Keyboard/SwipeTrailView.swift",
                "Keyboard/VoiceStripIndicatorView.swift",
                "Engine/ObadhBridgeClient.swift"
            ]
        ),
        // Offline accuracy and latency harness for the swipe decoder.
        .target(name: "SwipeEvaluation", dependencies: ["ObadhKeyboardCore"], path: "Tools/Swipe/Support"),
        .executableTarget(name: "SwipeEval", dependencies: ["ObadhKeyboardCore", "SwipeEvaluation"], path: "Tools/Swipe/Eval"),
        .testTarget(
            name: "ObadhKeyboardCoreTests",
            dependencies: ["ObadhKeyboardCore", "SwipeEvaluation"]
        ),
        // Fails when the bridge's dependencies or the sherpa-onnx pin change
        // without scripts/generate-acknowledgements.py being rerun.
        .testTarget(name: "AcknowledgementsTests")
    ]
)
