import SwiftUI
import UIKit

// DEBUG-only. A text field to summon the keyboard for UI tests and the parity
// captures. Release ships no text input at all -- see ObadhApp.swift.
#if DEBUG
/// DEBUG-only navigation controller that can pin the interface orientation.
///
/// iPad apps are resizable, so `requestGeometryUpdate` alone is ignored — the
/// scene only rotates when the supported set actually excludes the current
/// orientation. Used by `--landscape` so the parity captures can be taken on
/// several simulators at once; `simctl` has no rotation primitive and the
/// alternatives all need the Simulator window to be frontmost.
final class OrientationPinningNavigationController: UINavigationController {
    var pinned: UIInterfaceOrientationMask?

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        pinned ?? super.supportedInterfaceOrientations
    }

    override var shouldAutorotate: Bool { true }
}

final class KeyboardTestViewController: UIViewController {
    private let geometryRecorder = HostKeyboardGeometryRecorder()
    private let textView = KeyboardProbeTextView()
    private let buildLabel = UILabel()
    // A vibrant gradient behind everything (incl. behind the keyboard) so the
    // key material's translucency is visible for native-vs-Obadh comparison.
    private let gradientLayer = CAGradientLayer()
    private var startsWithGradient: Bool {
        ProcessInfo.processInfo.arguments.contains("--gradient-bg")
    }
    /// Measurement backdrop: a flat mid-gray distinct from every keyboard material in
    /// BOTH appearances, so the parity suite can find the container edge without
    /// ambiguity (the normal solid background ≈ the panel color in dark mode).
    /// Contract with scripts/parity/.
    private var startsWithMeasureBackground: Bool {
        ProcessInfo.processInfo.arguments.contains("--measure-bg")
    }
    /// Sizing investigation: attach a host `inputAccessoryView` (what a chat
    /// composer like Messenger's uses) so we can test whether the system's
    /// container band above the extension depends on the host, not on us.
    /// `--accessory[=<pt>]`, default 44pt.
    private var accessoryHeight: CGFloat? {
        guard let argument = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("--accessory") }) else { return nil }
        let value = argument.split(separator: "=").last.flatMap { Double($0) }
        return CGFloat(value ?? 44)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildLabel.accessibilityIdentifier = "keyboard-host-geometry"
        geometryRecorder.onKeyboardHeightChange = { [weak self] height in
            self?.buildLabel.accessibilityValue = String(Double(height))
        }
        geometryRecorder.start(in: view)
        title = "Keyboard Test"
        view.backgroundColor = startsWithMeasureBackground
            ? UIColor(white: 0.5, alpha: 1)   // appearance-independent mid-gray
            : .systemGroupedBackground
        configureGradient()
        configureTextView()
        configureBuildLabel()
        layoutContent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        requestLandscapeIfAsked()
        textView.becomeFirstResponder()
    }

    /// `--landscape` rotates the harness for the parity captures. `simctl` has no
    /// rotation primitive and the alternatives all need the Simulator window
    /// (menu scripting or the mouse), which does not survive running several
    /// simulators at once — this is pure in-process API, so N devices can be
    /// captured in parallel.
    private func requestLandscapeIfAsked() {
        guard ProcessInfo.processInfo.arguments.contains("--landscape"),
              let scene = view.window?.windowScene else { return }
        (navigationController as? OrientationPinningNavigationController)?.pinned = .landscapeRight
        setNeedsUpdateOfSupportedInterfaceOrientations()
        navigationController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(
            .iOS(interfaceOrientations: .landscapeRight)
        ) { error in
            print("landscape request failed: \(error)")
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        ProcessInfo.processInfo.arguments.contains("--landscape")
            ? .landscapeRight
            : super.supportedInterfaceOrientations
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gradientLayer.frame = view.bounds
    }

    // MARK: Pieces

    private func configureGradient() {
        gradientLayer.colors = [
            UIColor.systemPurple.cgColor,
            UIColor.systemPink.cgColor,
            UIColor.systemOrange.cgColor,
            UIColor.systemTeal.cgColor,
            UIColor.systemBlue.cgColor
        ]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0)
        gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        gradientLayer.isHidden = !startsWithGradient
        view.layer.insertSublayer(gradientLayer, at: 0)
    }

    private func configureTextView() {
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .secondarySystemGroupedBackground
        textView.textColor = .label
        textView.tintColor = .systemBlue
        textView.font = .systemFont(ofSize: 24)
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        textView.layer.cornerCurve = .continuous
        textView.layer.cornerRadius = 16
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .yes
        textView.spellCheckingType = .yes
        // `--seed=<text>` prefills the field. The native keyboard's prediction row
        // is only populated when there is context, and `simctl` has no tap
        // primitive, so this is the only way to capture native predictions as a
        // reference for our own strip.
        let seedPrefix = "--seed="
        textView.text = ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix(seedPrefix) }
            .map { String($0.dropFirst(seedPrefix.count)) } ?? ""
        textView.accessibilityLabel = "Obadh keyboard test field"
        // `--name-field` makes the field one for a person's name, so a capture
        // shows what the keyboard offers there.
        if ProcessInfo.processInfo.arguments.contains("--name-field") {
            textView.textContentType = .name
        }
        if let accessoryHeight {
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: accessoryHeight))
            bar.items = [UIBarButtonItem(title: "accessory", style: .plain, target: nil, action: nil)]
            textView.inputAccessoryView = bar
        }
    }

    private func configureBuildLabel() {
        buildLabel.translatesAutoresizingMaskIntoConstraints = false
        buildLabel.text = "Obadh \(AppBuildInfo.summary)"
        buildLabel.textColor = .tertiaryLabel
        buildLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        buildLabel.numberOfLines = 0
        buildLabel.textAlignment = .center
    }

    // MARK: Layout

    private func layoutContent() {
        view.addSubview(buildLabel)
        view.addSubview(textView)

        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            buildLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            buildLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            buildLabel.bottomAnchor.constraint(equalTo: textView.topAnchor, constant: -10),

            textView.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -16),
            textView.heightAnchor.constraint(equalToConstant: 92)
        ])
    }
}
/// An explicit public-API selector for diagnostic captures. Simulator preference
/// writes can be accepted on disk while the keyboard daemon keeps its cached mode.
private final class KeyboardProbeTextView: UITextView {
    override var textInputMode: UITextInputMode? {
        let prefix = "--input-language="
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) else {
            return super.textInputMode
        }
        let language = String(argument.dropFirst(prefix.count))
        return UITextInputMode.activeInputModes.first { $0.primaryLanguage == language } ?? super.textInputMode
    }
}
#endif
