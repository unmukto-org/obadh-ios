import Foundation

/// Drives held-delete repeats at the policy's exact times. Each repeat schedules
/// the next one-shot timer (instead of polling a fast repeating timer, which
/// rounded every interval up to its tick), in the run loop's common modes so a
/// repeat is not held back while UIKit is tracking touches.
final class BackspaceRepeatController: NSObject {
    private let policy: BackspaceRepeatPolicy
    private var timer: Timer?
    private var completedRepeats = 0
    private var action: ((BackspaceDeletionUnit) -> Void)?

    init(policy: BackspaceRepeatPolicy = .nativeLike) {
        self.policy = policy
        super.init()
    }

    deinit {
        timer?.invalidate()
    }

    // Timer retains its target. A weak forwarding target lets a discarded
    // keyboard release the repeater even if no disappearance callback arrived.
    private final class TimerTarget: NSObject {
        weak var owner: BackspaceRepeatController?
        init(owner: BackspaceRepeatController) { self.owner = owner }
        @objc func timerFired(_ timer: Timer) { owner?.fire() }
    }

    var isActive: Bool {
        timer != nil
    }

    func begin(action: @escaping (BackspaceDeletionUnit) -> Void) {
        guard !isActive else { return }
        completedRepeats = 0
        self.action = action
        schedule(after: policy.initialDelay)
    }

    func end() {
        timer?.invalidate()
        timer = nil
        completedRepeats = 0
        action = nil
    }

    private func schedule(after delay: TimeInterval) {
        let timer = Timer(
            timeInterval: delay,
            target: TimerTarget(owner: self),
            selector: #selector(TimerTarget.timerFired(_:)),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fire() {
        guard let action else { return }
        let stage = policy.stage(completedRepeats: completedRepeats)
        completedRepeats += 1
        // Schedule first: the action may end the repeat (for example at the
        // start of the document), which must win.
        schedule(after: policy.stage(completedRepeats: completedRepeats).interval)
        action(stage.unit)
    }
}
