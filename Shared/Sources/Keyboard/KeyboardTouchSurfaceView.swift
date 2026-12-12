import UIKit
#if DEBUG
import QuartzCore
#endif

@MainActor
protocol KeyboardTouchSurfaceViewDelegate: AnyObject {
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBegin key: KeyboardKey)
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveTo key: KeyboardKey)
    /// 0...1 of the way through a downward flick on `key`. Drives the animation
    /// that lifts the secondary glyph into the primary's place as the finger
    /// travels, which is the whole of what makes the gesture feel native — iPadOS
    /// does it in a private layer no extension can reach.
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didUpdateFlickProgress progress: CGFloat,
        on key: KeyboardKey
    )
    /// `flickedDown` is the iPad secondary-glyph gesture: the touch was dragged
    /// downward far enough before lifting, without leaving the key.
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEnd key: KeyboardKey?,
        flickedDown: Bool
    )
    func keyboardTouchSurfaceDidCancel(_ view: KeyboardTouchSurfaceView)
    func keyboardTouchSurfaceDidBeginCursorDrag(_ view: KeyboardTouchSurfaceView)
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didDragCursorBy translation: CGPoint)
    func keyboardTouchSurfaceDidEndCursorDrag(_ view: KeyboardTouchSurfaceView)
    func keyboardTouchSurfaceDidCancelCursorDrag(_ view: KeyboardTouchSurfaceView)
    func keyboardTouchSurfaceShouldBeginCursorDrag(_ view: KeyboardTouchSurfaceView) -> Bool
    /// A letter was held for `longPressDuration`. Return true to take over the
    /// touch for a long-press popup; its movement and lift are then reported
    /// below instead of as key changes and a key press.
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, shouldBeginLongPressOn key: KeyboardKey) -> Bool
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveLongPressTo point: CGPoint)
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndLongPressAt point: CGPoint)
    func keyboardTouchSurfaceDidCancelLongPress(_ view: KeyboardTouchSurfaceView)
    /// Another finger landed while Shift was still down. From here Shift is a
    /// held modifier: keys typed under it report through the usual calls, and
    /// its own lift is reported below instead of as a key press.
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginHolding modifier: KeyboardKey)
    /// The held modifier lifted, or its touch was cancelled. `typedWhileHeld` is
    /// whether any key was committed under it.
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndHolding modifier: KeyboardKey,
        typedWhileHeld: Bool,
        cancelled: Bool
    )
    /// A finger that landed on a letter has travelled far enough to be swiping
    /// a word. From here its movement and lift are reported below instead of
    /// as key changes and a key press. `points` is the path so far, in this
    /// view's coordinates.
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginSwipe points: [SwipePoint])
    /// The samples added since the last report.
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didContinueSwipe points: [SwipePoint])
    /// The finger lifted. `fallbackKey` is the key under it, for a path that
    /// turns out to spell nothing.
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndSwipe points: [SwipePoint],
        fallbackKey: KeyboardKey?
    )
    func keyboardTouchSurfaceDidCancelSwipe(_ view: KeyboardTouchSurfaceView)
}

extension KeyboardTouchSurfaceViewDelegate {
    func keyboardTouchSurfaceDidBeginCursorDrag(_ view: KeyboardTouchSurfaceView) {}
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didDragCursorBy translation: CGPoint) {}
    func keyboardTouchSurfaceDidEndCursorDrag(_ view: KeyboardTouchSurfaceView) {}
    func keyboardTouchSurfaceDidCancelCursorDrag(_ view: KeyboardTouchSurfaceView) {}
    func keyboardTouchSurfaceShouldBeginCursorDrag(_ view: KeyboardTouchSurfaceView) -> Bool { true }
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, shouldBeginLongPressOn key: KeyboardKey) -> Bool { false }
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveLongPressTo point: CGPoint) {}
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndLongPressAt point: CGPoint) {}
    func keyboardTouchSurfaceDidCancelLongPress(_ view: KeyboardTouchSurfaceView) {}
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginHolding modifier: KeyboardKey) {}
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndHolding modifier: KeyboardKey,
        typedWhileHeld: Bool,
        cancelled: Bool
    ) {}
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginSwipe points: [SwipePoint]) {}
    func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didContinueSwipe points: [SwipePoint]) {}
    func keyboardTouchSurface(
        _ view: KeyboardTouchSurfaceView,
        didEndSwipe points: [SwipePoint],
        fallbackKey: KeyboardKey?
    ) {}
    func keyboardTouchSurfaceDidCancelSwipe(_ view: KeyboardTouchSurfaceView) {}
}

class KeyboardTouchSurfaceView: UIView {
    weak var delegate: KeyboardTouchSurfaceViewDelegate?
    /// Refresh host hints before resolving a fresh finger against the layout.
    /// The owner may cancel old contacts or replace rows synchronously here.
    var prepareForNewContacts: (() -> Void)?
    /// Which keys type a secondary glyph on a downward flick (iPad letters
    /// page). Nil disables the gesture, which is what iPhone uses: no iPhone key
    /// has a secondary, so a flick there would be a mystery keystroke.
    var hasFlickSecondary: ((KeyboardKey) -> Bool)?

    /// Downward travel, from where the finger landed, beyond which lifting
    /// types the key's secondary. Measured on native iPadOS 26.5 (11 and 13
    /// inch, both orientations) and matching UIKeyboardLayoutStar
    /// updatePanAlternativesForTouchInfo: a letter needs more than 45 pt
    /// whatever its height; a two-glyph key (punctuation, the number row) needs
    /// more than 0.6 of its padded height, the cap plus 5 pt. Only vertical
    /// travel counts, and where on the key the finger landed does not matter.
    static func flickThreshold(for region: KeyboardTouchResolvedRegion) -> CGFloat {
        switch region.key {
        case .character: 45
        default: 0.6 * (region.visualFrame.height + flickKeyPadding)
        }
    }

    /// Native stops a pending long press once a flick key has been pulled down
    /// a quarter of its padded height, so a slow flick never opens the popup.
    static func flickLongPressCancelTravel(for region: KeyboardTouchResolvedRegion) -> CGFloat {
        0.25 * (region.visualFrame.height + flickKeyPadding)
    }

    private static let flickKeyPadding: CGFloat = 5
    /// Native space-bar cursor (trackpad) entry, UIKitCore 26.5: a 0.375 s hold
    /// with at most 16 pt of movement, extended by 0.4 s when a key was released
    /// within the previous 0.375 s, so fast typing never drops into cursor mode.
    var cursorDragHoldDuration: TimeInterval = 0.375
    var cursorDragMovementTolerance: CGFloat = 16
    var cursorDragRecentTypingExtension: TimeInterval = 0.4
    private var lastTouchUpTimestamp: TimeInterval?
    /// Native long-press delay for a key's variants (UIKitCore touchLongPressTimer).
    var longPressDuration: TimeInterval = 0.375
    /// Native iPhone rollover: when a new finger lands, every earlier unfinished
    /// contact is committed at once, as if it had lifted, in touch-down order
    /// (UIKeyboardLayout touchesBegan force-commits preceding touches). The new
    /// finger then gets its highlight, preview and feedback immediately instead
    /// of waiting for the first finger to lift. It stops at the first held
    /// modifier (see `isForceCommittable`), so holding Shift while tapping a
    /// letter still works. Docked iPad keeps true rollover, so this is off there.
    var forceCommitsOnNewContact = false
    /// Native drag thresholds (UIKeyboardLayoutStar touchPassesDragThreshold:):
    /// a finger re-picks its key only after this much travel (Chebyshev, points)
    /// from where it landed, then after `subsequentDragThreshold` from the last
    /// re-pick. Small rolls of the fingertip, including at lift-off, keep the
    /// key the finger landed on. iPhone 18/12; iPad 42/34.
    var dragThreshold: CGFloat = 18
    var subsequentDragThreshold: CGFloat = 12
    /// How far a finger that landed on a letter must get from where it landed
    /// before it is swiping a word. Nil turns swipe typing off, and then this
    /// view behaves exactly as it did before swipe typing existed.
    var swipeStartDistance: CGFloat?
    private final class Contact {
        #if DEBUG
        var timingOrigin: TypingTiming.Origin?
        #endif
        let touch: UITouch
        let beganTimestamp: TimeInterval
        let beganLocation: CGPoint
        let beganKey: KeyboardKey
        var location: CGPoint
        var region: KeyboardTouchResolvedRegion?
        /// Where travel is measured from; reset each time the drag threshold is
        /// passed (native `initialDragPoint`).
        var dragAnchor: CGPoint
        var dragged = false
        /// When the touch last moved, for cursor acceleration.
        var lastMoveTimestamp: TimeInterval
        var ended = false
        var announced = false
        var cursorDragActive = false
        var cursorDragHold: DispatchWorkItem?
        var longPressActive = false
        var longPressHold: DispatchWorkItem?
        /// Zero for a key without a flick secondary.
        let flickThreshold: CGFloat
        let flickLongPressCancelTravel: CGFloat
        /// The path of a finger that may be, or is, swiping a word. Nil for a
        /// touch that can only ever be a tap.
        var swipe: SwipeGestureTracker?
        var isSwiping: Bool { swipe?.isSwiping == true }

        init(touch: UITouch, location: CGPoint, region: KeyboardTouchResolvedRegion, flicks: Bool) {
            flickThreshold = flicks ? KeyboardTouchSurfaceView.flickThreshold(for: region) : 0
            flickLongPressCancelTravel = flicks
                ? KeyboardTouchSurfaceView.flickLongPressCancelTravel(for: region) : 0
            self.touch = touch
            beganTimestamp = touch.timestamp
            beganLocation = location
            beganKey = region.key
            self.location = location
            dragAnchor = location
            lastMoveTimestamp = touch.timestamp
            self.region = region
        }
    }

    // Serialize commits by touch-down order. A second thumb may lift before the
    // first: retain its final position, but never insert ahead of the first key.
    // Delegate callbacks remain serial because delete repeat, shift and preview
    // currently have one active owner. No unfinished contact is committed early.
    private var contacts: [Contact] = []

    /// A Shift that is still down while other keys are typed (native
    /// downActionShift / upActionShift: every key typed under a held Shift is
    /// shifted, and Shift turns off when it lifts). It leaves the serial queue,
    /// so the keys under it highlight, click and commit at once instead of
    /// waiting for Shift to lift.
    private var heldModifier: Contact?
    private var typedUnderHeldModifier = false

    var keyRows: [[KeyboardTouchKeyRegion]] = [] {
        didSet {
            // Every layout pass assigns the rows again, usually unchanged, and
            // one can run under a held finger (a suggestion update arriving is
            // enough). Re-picking then would retarget a finger that has only
            // rolled a few points, which the drag threshold exists to prevent.
            guard keyRows != oldValue else { return }
            for contact in contacts where !contact.ended && !contact.isSwiping {
                // Rows that really changed: pick again from where this finger
                // last chose its key, not from wherever it has drifted to.
                let region = resolve(contact.dragAnchor)
                if let region, contact.dragged, !Self.canCaptureSlide(region.key) { continue }
                contact.region = region
            }
        }
    }

    /// Touches with y above this (the suggestion bar) are passed through so the
    /// suggestion bar beneath receives them. Below it, the surface resolves keys.
    /// Lets the surface be full-bleed (uniform, no rectangle) while only owning
    /// the key area.
    var keyAreaTop: CGFloat = 0
    /// Native fast-typing buffer (UIKeyboardLayoutStar hitBuffer): for 0.2 s after
    /// a touch-down, touches up to this far above the keys still count as key
    /// touches, fading to nothing at 0.35 s. A quick top-row tap that lands a
    /// little high then types its key instead of accepting a suggestion. Native
    /// uses 0.6 x the bar height.
    var fastTypingBuffer: CGFloat = 0
    private var lastTouchDownTimestamp: TimeInterval?

    /// The top of the key area for a touch at `timestamp`.
    func effectiveKeyAreaTop(at timestamp: TimeInterval?) -> CGFloat {
        guard fastTypingBuffer > 0, let timestamp, let lastTouchDownTimestamp else { return keyAreaTop }
        let elapsed = timestamp - lastTouchDownTimestamp
        let factor: CGFloat
        if elapsed < 0 || elapsed >= 0.35 {
            factor = 0
        } else if elapsed < 0.2 {
            factor = 1
        } else {
            factor = CGFloat((0.35 - elapsed) / 0.15)
        }
        return keyAreaTop - fastTypingBuffer * factor
    }

    private weak var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        TypingSignposts.event("touch_down")
        #if DEBUG
        if TypingTiming.shared.isEnabled {
            let receipt = CACurrentMediaTime()
            for touch in touches { TypingTiming.shared.receiveDown(ObjectIdentifier(touch), hardwareTime: touch.timestamp, receiptTime: receipt) }
        }
        #endif
        // Once the spacebar owns a cursor drag, other fingers cannot queue text
        // that would unexpectedly appear when the dragging finger lifts.
        guard contacts.first?.cursorDragActive != true else { return }
        // Without rollover commit (iPad) a second finger cannot end a swipe, so
        // it must not queue text behind one either.
        guard contacts.first?.isSwiping != true || forceCommitsOnNewContact else { return }
        prepareForNewContacts?()
        if contacts.first?.cursorDragHold != nil,
           touches.contains(where: { touch in !contacts.contains(where: { $0.touch === touch }) }) {
            // A second finger means the user is still typing. Preserve both
            // keystrokes in touch-down order instead of entering cursor mode.
            cancelCursorDragHold(contacts[0])
        }
        if let first = contacts.first, first.longPressHold != nil,
           touches.contains(where: { touch in !contacts.contains(where: { $0.touch === touch }) }) {
            cancelLongPressHold(first)
        }
        // Set iteration is not chronological. Exact timestamp ties have no
        // observable intended order; position provides a reproducible tie break.
        let ordered = touches.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            let a = lhs.location(in: self), b = rhs.location(in: self)
            return a.x != b.x ? a.x < b.x : a.y < b.y
        }
        if let latest = ordered.last?.timestamp {
            lastTouchDownTimestamp = max(lastTouchDownTimestamp ?? latest, latest)
        }
        for touch in ordered where !contacts.contains(where: { $0.touch === touch }) && heldModifier?.touch !== touch {
            holdLeadingModifier(for: touch)
            // Two fingers down is typing, not swiping: a finger that has not
            // started a swipe yet no longer can.
            for contact in contacts where !contact.isSwiping { contact.swipe = nil }
            // Native processes each landing finger in turn, so a finger also
            // commits one that landed earlier in the same event. A commit may
            // replace the layout or dismiss the keyboard (cancelling tracking);
            // the new finger then resolves against whatever is current.
            if forceCommitsOnNewContact, !contacts.isEmpty { commitPrecedingContacts() }
            let point = touch.location(in: self)
            guard let region = resolve(point) else { continue }
            let contact = Contact(touch: touch, location: point, region: region,
                                  flicks: hasFlickSecondary?(region.key) == true)
            #if DEBUG
            contact.timingOrigin = TypingTiming.shared.origin(for: ObjectIdentifier(touch))
            TypingTiming.shared.record("queue_enter", origin: contact.timingOrigin)
            #endif
            if let swipeStartDistance, contacts.isEmpty, heldModifier == nil,
               contact.flickThreshold == 0, Self.isLetter(region.key) {
                contact.swipe = SwipeGestureTracker(
                    origin: SwipePoint(x: Float(point.x), y: Float(point.y), time: 0),
                    startDistance: Float(swipeStartDistance))
            }
            contacts.append(contact)
        }
        drainContacts()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for contact in contacts where !contact.ended && touches.contains(contact.touch) {
            if contact.swipe != nil, contact === contacts.first, contact.announced {
                let count = contact.swipe?.points.count ?? 0
                let began = recordSwipeSamples(contact, event: event)
                if let swipe = contact.swipe, swipe.isSwiping {
                    contact.location = contact.touch.location(in: self)
                    if began {
                        cancelCursorDragHold(contact)
                        cancelLongPressHold(contact)
                        delegate?.keyboardTouchSurface(self, didBeginSwipe: swipe.points)
                    } else {
                        delegate?.keyboardTouchSurface(self, didContinueSwipe: Array(swipe.points.dropFirst(count)))
                    }
                    continue
                }
            }
            let previousKey = contact.region?.key
            let previousLocation = contact.location
            update(contact)
            guard contact === contacts.first, contact.announced else { continue }
            if contact.cursorDragActive {
                reportCursorDrag(contact, from: previousLocation)
                continue
            }
            if contact.longPressActive {
                delegate?.keyboardTouchSurface(self, didMoveLongPressTo: contact.location)
                continue
            }
            let travel = hypot(contact.location.x - contact.beganLocation.x, contact.location.y - contact.beganLocation.y)
            if contact.region?.key != .space || travel > cursorDragMovementTolerance { cancelCursorDragHold(contact) }
            if contact.region?.key != contact.beganKey { cancelLongPressHold(contact) }
            if contact.flickThreshold > 0,
               contact.location.y - contact.beganLocation.y > contact.flickLongPressCancelTravel {
                cancelLongPressHold(contact)
            }
            reportFlick(contact)
            guard contact === contacts.first else { return }
            if let region = contact.region, region.key != previousKey {
                #if DEBUG
                TypingTiming.shared.withOrigin(contact.timingOrigin) {
                    delegate?.keyboardTouchSurface(self, didMoveTo: region.key)
                }
                #else
                delegate?.keyboardTouchSurface(self, didMoveTo: region.key)
                #endif
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        TypingSignposts.event("touch_up")
        #if DEBUG
        if TypingTiming.shared.isEnabled {
            let receipt = CACurrentMediaTime()
            for touch in touches { TypingTiming.shared.receiveEnd(ObjectIdentifier(touch), hardwareTime: touch.timestamp, cancelled: false, receiptTime: receipt) }
        }
        #endif
        if let latest = touches.map(\.timestamp).max() {
            lastTouchUpTimestamp = max(lastTouchUpTimestamp ?? latest, latest)
        }
        for contact in contacts where !contact.ended && touches.contains(contact.touch) {
            if contact.isSwiping {
                _ = recordSwipeSamples(contact, event: event)
                contact.location = contact.touch.location(in: self)
                contact.ended = true
                continue
            }
            let previousLocation = contact.location
            update(contact)
            if contact.cursorDragActive, contact === contacts.first {
                reportCursorDrag(contact, from: previousLocation)
                guard contact === contacts.first else { continue }
            }
            contact.ended = true
            cancelCursorDragHold(contact)
            cancelLongPressHold(contact)
        }
        drainContacts()
        // After the keys: a key lifting in the same event was typed under Shift.
        if let heldModifier, touches.contains(heldModifier.touch) { endHeldModifier(cancelled: false) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        #if DEBUG
        if TypingTiming.shared.isEnabled {
            let receipt = CACurrentMediaTime()
            for touch in touches { TypingTiming.shared.receiveEnd(ObjectIdentifier(touch), hardwareTime: touch.timestamp, cancelled: true, receiptTime: receipt) }
        }
        #endif
        let first = contacts.first
        for contact in contacts where touches.contains(contact.touch) {
            cancelCursorDragHold(contact)
            cancelLongPressHold(contact)
        }
        contacts.removeAll { touches.contains($0.touch) }
        if let first, touches.contains(first.touch) {
            activeTouch = nil
            resetFlick(first)
            // A system interruption can cancel a touch while the keyboard stays
            // visible. Reconcile the caret just as for a normal finger lift.
            if first.cursorDragActive { delegate?.keyboardTouchSurfaceDidEndCursorDrag(self) }
            if first.longPressActive { delegate?.keyboardTouchSurfaceDidCancelLongPress(self) }
            if first.isSwiping { delegate?.keyboardTouchSurfaceDidCancelSwipe(self) }
            delegate?.keyboardTouchSurfaceDidCancel(self)
        }
        drainContacts()
        if let heldModifier, touches.contains(heldModifier.touch) { endHeldModifier(cancelled: true) }
    }

    /// Row replacement and dismissal invalidate every contact, including queued
    /// second-thumb releases. Later events from those fingers cannot type.
    func cancelTracking() {
        let first = contacts.first
        for contact in contacts {
            cancelCursorDragHold(contact)
            cancelLongPressHold(contact)
            #if DEBUG
            TypingTiming.shared.cancelTracked(ObjectIdentifier(contact.touch), origin: contact.timingOrigin)
            #endif
        }
        contacts.removeAll()
        activeTouch = nil
        if let first { resetFlick(first) }
        if first?.cursorDragActive == true { delegate?.keyboardTouchSurfaceDidCancelCursorDrag(self) }
        if first?.longPressActive == true { delegate?.keyboardTouchSurfaceDidCancelLongPress(self) }
        if first?.isSwiping == true { delegate?.keyboardTouchSurfaceDidCancelSwipe(self) }
        delegate?.keyboardTouchSurfaceDidCancel(self)
        endHeldModifier(cancelled: true)
    }

    /// Moves a Shift that is still down out of the queue when `touch` lands on
    /// another key.
    private func holdLeadingModifier(for touch: UITouch) {
        guard heldModifier == nil, let head = contacts.first, !head.ended,
              Self.holdsAsModifier(head.region?.key ?? head.beganKey),
              let landing = resolve(touch.location(in: self))?.key,
              !Self.holdsAsModifier(landing) else { return }
        // Both fingers can arrive in one event, before Shift was announced.
        if !head.announced { drainContacts() }
        guard contacts.first === head, head.announced, !head.ended else { return }
        contacts.removeFirst()
        activeTouch = nil
        heldModifier = head
        typedUnderHeldModifier = false
        delegate?.keyboardTouchSurface(self, didBeginHolding: head.beganKey)
    }

    private func endHeldModifier(cancelled: Bool) {
        guard let modifier = heldModifier else { return }
        heldModifier = nil
        let typed = typedUnderHeldModifier
        typedUnderHeldModifier = false
        #if DEBUG
        if cancelled { TypingTiming.shared.cancelTracked(ObjectIdentifier(modifier.touch), origin: modifier.timingOrigin) }
        #endif
        delegate?.keyboardTouchSurface(self, didEndHolding: modifier.beganKey, typedWhileHeld: typed, cancelled: cancelled)
    }

    static func holdsAsModifier(_ key: KeyboardKey) -> Bool {
        key == .shift
    }

    /// Adds the touch's new samples to its swipe path. UIKit delivers one
    /// event a frame but samples the finger more often; the coalesced touches
    /// are those samples, and the decoder is better for having them. Returns
    /// true when one of them turned the touch into a swipe.
    private func recordSwipeSamples(_ contact: Contact, event: UIEvent?) -> Bool {
        var began = false
        for sample in event?.coalescedTouches(for: contact.touch) ?? [contact.touch] {
            let point = sample.location(in: self)
            let added = contact.swipe?.add(SwipePoint(
                x: Float(point.x), y: Float(point.y), time: Float(sample.timestamp - contact.beganTimestamp)))
            if added == true { began = true }
        }
        return began
    }

    static func isLetter(_ key: KeyboardKey) -> Bool {
        guard case let .character(value) = key, value.utf8.count == 1,
              let letter = value.lowercased().utf8.first else { return false }
        return letter >= 97 && letter <= 122
    }

    private func update(_ contact: Contact) {
        contact.location = contact.touch.location(in: self)
        // A swiping finger types a word, not the key it happens to be over.
        guard !contact.isSwiping else { return }
        let threshold = contact.dragged ? subsequentDragThreshold : dragThreshold
        let travel = max(
            abs(contact.location.x - contact.dragAnchor.x),
            abs(contact.location.y - contact.dragAnchor.y)
        )
        // A held delete is never re-picked (native: delete's down action is
        // already committed), so sliding off it keeps deleting. Nor is a key
        // with a flick secondary: native iPadOS types that key or its secondary
        // however far the finger travels (measured to 220 pt sideways and two
        // rows down), where a re-pick would type a neighbour instead.
        guard travel >= threshold, contact.beganKey != .backspace,
              contact.flickThreshold == 0 else { return }
        contact.dragAnchor = contact.location
        contact.dragged = true
        // A slide is captured only by keys that type (native: string keys; never
        // Return or Delete), so sliding off a letter never deletes or sends.
        guard let region = resolve(contact.location), Self.canCaptureSlide(region.key) else { return }
        contact.region = region
    }

    static func canCaptureSlide(_ key: KeyboardKey) -> Bool {
        switch key {
        case .character, .symbol, .space: true
        default: false
        }
    }

    private func reportFlick(_ contact: Contact) {
        guard contact.flickThreshold > 0 else { return }
        delegate?.keyboardTouchSurface(
            self,
            didUpdateFlickProgress: max(0, min(1, (contact.location.y - contact.beganLocation.y) / contact.flickThreshold)),
            on: contact.beganKey
        )
    }

    private func resetFlick(_ contact: Contact) {
        guard contact.flickThreshold > 0 else { return }
        delegate?.keyboardTouchSurface(self, didUpdateFlickProgress: 0, on: contact.beganKey)
    }

    private func startCursorDragHold(_ contact: Contact) {
        guard contacts.count == 1, contact.region?.key == .space else { return }
        let hold = DispatchWorkItem { [weak self, weak contact] in
            guard let self, let contact,
                  self.contacts.first === contact,
                  !contact.ended, contact.region?.key == .space else { return }
            contact.cursorDragHold = nil
            guard self.delegate?.keyboardTouchSurfaceShouldBeginCursorDrag(self) == true else { return }
            contact.cursorDragActive = true
            self.delegate?.keyboardTouchSurfaceDidBeginCursorDrag(self)
        }
        contact.cursorDragHold = hold
        let typedJustBefore = lastTouchUpTimestamp.map { contact.touch.timestamp - $0 < cursorDragHoldDuration } ?? false
        let delay = cursorDragHoldDuration + (typedJustBefore ? cursorDragRecentTypingExtension : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: hold)
    }

    private func cancelCursorDragHold(_ contact: Contact) {
        contact.cursorDragHold?.cancel()
        contact.cursorDragHold = nil
    }

    private func startLongPressHold(_ contact: Contact) {
        guard contacts.count == 1, case .character = contact.beganKey else { return }
        let hold = DispatchWorkItem { [weak self, weak contact] in
            guard let self, let contact,
                  self.contacts.first === contact, !contact.ended,
                  contact.region?.key == contact.beganKey else { return }
            contact.longPressHold = nil
            contact.longPressActive = self.delegate?.keyboardTouchSurface(
                self, shouldBeginLongPressOn: contact.beganKey) == true
            // The popup owns the finger from here; sliding along it is not a swipe.
            if contact.longPressActive { contact.swipe = nil }
        }
        contact.longPressHold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: hold)
    }

    private func cancelLongPressHold(_ contact: Contact) {
        contact.longPressHold?.cancel()
        contact.longPressHold = nil
    }

    /// Reports cursor movement with native acceleration applied horizontally.
    private func reportCursorDrag(_ contact: Contact, from previousLocation: CGPoint) {
        let interval = contact.touch.timestamp - contact.lastMoveTimestamp
        contact.lastMoveTimestamp = contact.touch.timestamp
        let dx = contact.location.x - previousLocation.x
        let translation = CGPoint(
            x: KeyboardCursorAcceleration.accelerated(dx, over: interval),
            y: contact.location.y - previousLocation.y
        )
        guard translation != .zero else { return }
        delegate?.keyboardTouchSurface(self, didDragCursorBy: translation)
    }

    /// Ends the leading run of unfinished contacts at their current positions and
    /// commits them in order, stopping at the first one that must stay held.
    private func commitPrecedingContacts() {
        for contact in contacts where !contact.ended {
            guard Self.isForceCommittable(contact.region?.key ?? contact.beganKey) else { break }
            update(contact)
            contact.ended = true
            cancelCursorDragHold(contact)
            cancelLongPressHold(contact)
        }
        drainContacts()
    }

    /// Keys that change the layout (native `modifiesKeyplane`) stay held so a
    /// letter typed under them keeps today's behaviour.
    static func isForceCommittable(_ key: KeyboardKey) -> Bool {
        switch key {
        case .shift, .capsLock, .modeSwitch, .emoji, .globe: false
        default: true
        }
    }

    private func drainContacts() {
        while let contact = contacts.first {
            if !contact.announced {
                contact.announced = true
                activeTouch = contact.touch
                #if DEBUG
                TypingTiming.shared.withOrigin(contact.timingOrigin) {
                    TypingTiming.shared.record("announce")
                    delegate?.keyboardTouchSurface(self, didBegin: contact.region?.key ?? contact.beganKey)
                }
                #else
                delegate?.keyboardTouchSurface(self, didBegin: contact.region?.key ?? contact.beganKey)
                #endif
                // A delegate may replace the layout or dismiss the keyboard.
                guard contact === contacts.first else { return }
                startCursorDragHold(contact)
                startLongPressHold(contact)
            }
            guard contact.ended else { return }
            cancelCursorDragHold(contact)
            cancelLongPressHold(contact)
            let flicked = contact.flickThreshold > 0
                && contact.location.y - contact.beganLocation.y > contact.flickThreshold
            contacts.removeFirst()
            activeTouch = nil
            resetFlick(contact)
            if heldModifier != nil, Self.isForceCommittable(contact.region?.key ?? contact.beganKey) {
                typedUnderHeldModifier = true
            }
            if contact.cursorDragActive {
                delegate?.keyboardTouchSurfaceDidEndCursorDrag(self)
                continue
            }
            if contact.longPressActive {
                delegate?.keyboardTouchSurface(self, didEndLongPressAt: contact.location)
                continue
            }
            if let swipe = contact.swipe, swipe.isSwiping {
                #if DEBUG
                // A swipe is not a keystroke; close its timing record unmeasured.
                TypingTiming.shared.cancelTracked(ObjectIdentifier(contact.touch), origin: contact.timingOrigin)
                #endif
                let under = resolve(contact.location)?.key
                delegate?.keyboardTouchSurface(
                    self, didEndSwipe: swipe.points,
                    fallbackKey: under.flatMap { Self.canCaptureSlide($0) ? $0 : nil })
                continue
            }
            #if DEBUG
            TypingTiming.shared.withOrigin(contact.timingOrigin) {
                TypingTiming.shared.record("commit_dispatch")
                delegate?.keyboardTouchSurface(self, didEnd: flicked ? contact.beganKey : contact.region?.key, flickedDown: flicked)
            }
            #else
            delegate?.keyboardTouchSurface(
                self,
                didEnd: flicked ? contact.beganKey : contact.region?.key,
                flickedDown: flicked
            )
            #endif
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, !keyRows.isEmpty else {
            return false
        }
        return point.y >= effectiveKeyAreaTop(at: event?.timestamp) && bounds.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, !keyRows.isEmpty else {
            return nil
        }
        return (point.y >= effectiveKeyAreaTop(at: event?.timestamp) && bounds.contains(point)) ? self : nil
    }

    private func configure() {
        // CRITICAL: a custom keyboard EXTENSION drops touches over regions where
        // the touch-receiving view renders fully transparent (verified on-device
        // + on-sim; the system keyboard is exempt because it isn't an extension).
        // A visual-effect glass backdrop behind does NOT count — only a plain,
        // non-transparent background on THIS view makes the inter-key gaps
        // touchable. ~1/255 alpha: the system registers the color so touches
        // land, but it is genuinely imperceptible (0.02 was ~5x too high and
        // read as a tint). Do NOT set to `.clear`.
        // Ref: https://developer.apple.com/forums/thread/702798
        //
        // The tint must follow the appearance. White at 0.004 over a DARK keyboard
        // lifts it by 0.004 * 255 = 1.02, i.e. exactly one unit per channel — the
        // key area measured [23,23,24] against [22,22,23] everywhere else on a real
        // iPad, a visible seam between the keys and the strip above them. Black at
        // the same alpha over dark takes it to 21.91, which rounds back to 22 and is
        // genuinely invisible; light mode keeps white, where +0.13 of 223 is equally
        // invisible. Either way the view still has a non-nil backgroundColor, which
        // is the whole reason for doing this.
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black.withAlphaComponent(0.004)
                : UIColor.white.withAlphaComponent(0.004)
        }
        isOpaque = false
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityViewIsModal = false
    }

    private func resolve(_ point: CGPoint) -> KeyboardTouchResolvedRegion? {
        KeyboardTouchResolver.resolve(
            point: point,
            rows: keyRows,
            bounds: bounds
        )
    }
}
