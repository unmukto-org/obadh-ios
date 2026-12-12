import SwiftUI
import UIKit

@main
enum ObadhMain {
    static func main() {
        UIApplicationMain(
            CommandLine.argc,
            CommandLine.unsafeArgv,
            NSStringFromClass(ObadhApplication.self),
            NSStringFromClass(ObadhAppDelegate.self)
        )
    }
}

final class ObadhApplication: UIApplication {
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    override var keyCommands: [UIKeyCommand]? {
        []
    }
}

final class ObadhAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // What the 0.x engine releases learned does not carry over; the keyboard
        // drops it too, but only the app can write the container without Full Access.
        // File work, so off the main thread.
        DispatchQueue.global(qos: .utility).async {
            PersonalStore.shared().removeLegacyData(defaults: KeyboardPreferences.sharedDefaults)
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = ObadhSceneDelegate.self
        return configuration
    }

    /// iOS relaunched us to deliver finished model downloads.
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == VoiceModelDownloader.sessionIdentifier else {
            completionHandler()
            return
        }
        MainActor.assumeIsolated {
            let downloader = VoiceModelLibrary.shared.downloader
            downloader.backgroundCompletionHandler = completionHandler
        }
    }
}

final class ObadhSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = makeRootViewController()
        window.makeKeyAndVisible()
        self.window = window

        // Cold launch from the keyboard's mic: the URL arrives with the connection.
        if let url = connectionOptions.urlContexts.first?.url {
            handle(url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        handle(url)
    }

    /// Returning to the app some other way (the icon, the switcher) after the voice
    /// screen did its job shows the normal app, not a stale voice screen.
    ///
    /// A screen presented for this very trip is never stale: a cold launch presents it
    /// in `willConnectTo` and only then enters the foreground, while its dictation is
    /// still starting, and a warm launch may deliver the URL before this callback.
    func sceneWillEnterForeground(_ scene: UIScene) {
        guard voiceScreen != nil, !voiceScreenIsCurrent,
              VoiceSessionController.shared.phase == .idle,
              VoiceSessionController.shared.transcript.text.isEmpty else { return }
        // Not animated: the app is not on screen yet, and a new voice screen may be
        // presented right after this.
        dismissVoiceScreen(animated: false)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        voiceScreenIsCurrent = false
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // A failed/undelivered final survives process death. Opening Obadh from
        // its icon must make that recovery copy reachable, not hide it at home.
        let session = VoiceSessionController.shared
        session.refreshAcknowledgement()
        if !voiceScreenIsCurrent { session.offersCopy = true }
        if session.phase == .idle, !session.transcript.text.isEmpty {
            presentVoiceScreen()
        }
    }

    private weak var voiceScreen: UIViewController?
    /// The voice screen was opened by the keyboard's mic since the app last left the
    /// foreground.
    private var voiceScreenIsCurrent = false

    private func handle(_ url: URL) {
        guard url.scheme == VoiceSessionChannel.urlScheme, url.host == VoiceSessionChannel.urlHost else { return }
        presentVoiceScreen()
        voiceScreenIsCurrent = true
        VoiceSessionController.shared.offersCopy = false
        VoiceSessionController.shared.handleVoiceURL(url)
    }

    private func presentVoiceScreen() {
        guard voiceScreen == nil, let root = window?.rootViewController else { return }
        let screen = UIHostingController(rootView: VoiceSessionScreen(
            session: .shared,
            models: .shared,
            onClose: { [weak self] in self?.dismissVoiceScreen() }
        ))
        screen.modalPresentationStyle = .fullScreen
        var top = root
        while let presented = top.presentedViewController { top = presented }
        top.present(screen, animated: false)
        voiceScreen = screen
    }

    private func dismissVoiceScreen(animated: Bool = true) {
        voiceScreen?.dismiss(animated: animated)
        voiceScreen = nil
    }

    private func makeRootViewController() -> UIViewController {
        // Measurement and test harnesses reachable only by launch argument, and only
        // in Debug. Release has no text input anywhere in the app.
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--keyboard-field-test") {
            return OrientationPinningNavigationController(rootViewController: KeyboardFieldTestViewController())
        }
        if arguments.contains("--keyboard-test") {
            return OrientationPinningNavigationController(rootViewController: KeyboardTestViewController())
        }

        // UI tests open settings directly rather than through onboarding.
        if arguments.contains("--screen=settings") {
            return UIHostingController(rootView: SettingsView(install: KeyboardInstallStateReader().read()))
        }
        // No launch argument: the app a user gets.
        return UIHostingController(rootView: RootView())
        #else
        return UIHostingController(rootView: RootView())
        #endif
    }
}
