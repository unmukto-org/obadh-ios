import UIKit

final class KeyboardKeyButton: UIButton {
    let key: KeyboardKey
    // Finger input is resolved by the overlay. Assistive technologies activate
    // the semantic key directly and need the same controller action.
    var onAccessibilityActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard isEnabled, let onAccessibilityActivate else { return false }
        onAccessibilityActivate()
        return true
    }

    /// iPad draws a flick-down glyph above the primary one. Set by the controller
    /// from the idiom, so iPhone keys never grow a second label.
    /// Where a command key's glyph sits inside its key.
    ///
    /// Native iPadOS does NOT centre them: it pins each one to the key's
    /// bottom-OUTER corner, so the row's modifiers hug the outside edges of the
    /// keyboard. Measured on an iPad Pro 11-inch, in points from the key's edges:
    ///
    /// | key | left | right | bottom |
    /// |---|---|---|---|
    /// | tab, caps lock, left shift, globe, mic | 6.5 | — | 6.0 |
    /// | backspace, return, right shift, hide | — | 8.0 | 6.0 |
    /// | `.?123` (text rather than a symbol) | 8.0 | 9.0 | 9.0 |
    ///
    /// We centred all of them, which is the single loudest reason the keyboard
    /// read as "not native" next to Apple's.
    enum GlyphAlignment {
        case centred
        case bottomLeading
        case bottomTrailing
    }

    var glyphAlignment: GlyphAlignment = .centred
    var showsSecondaryLabel = false
    var secondarySymbol: KeyboardSymbol?
    private var returnPresentation = KeyboardReturnPresentation()
    /// This key's row height, when the row is shorter than `minimumKeyHeight`.
    /// Only the 13-inch iPad's number row is (45.5pt against 61pt letter rows, 59
    /// against 79 in landscape); zero everywhere else, meaning "no adjustment".
    /// Type is scaled by the ratio, because `characterFontSize` is derived from the
    /// LETTER key — a 31.2pt Bangla digit in a 45.5pt key gave 19.5pt of ink where
    /// native's digit is 10pt, and no vertical placement rescues a glyph that size.
    var rowHeight: CGFloat = 0
    /// 0...1 through a downward flick. Native's Key Flicks animate the secondary
    /// glyph INTO the primary's place while the primary sinks and fades, so the key
    /// shows you what it is about to type before you commit. iPadOS does that in a
    /// private layer, so this reproduces it with plain transforms: the secondary
    /// travels to the primary's centre and grows to its size, the primary slides
    /// down and dissolves. Reset to 0 when the touch ends, whichever way it went.
    var flickProgress: CGFloat = 0 {
        didSet {
            guard oldValue != flickProgress else { return }
            applyFlickProgress()
        }
    }
    private let spaceLanguageLabel = UILabel()
    private let secondaryLabel = UILabel()
    private var keyPreviewText: String?
    private var currentMetrics = KeyboardTheme.defaultMetrics
    private var spaceLanguageTrailingConstraint: NSLayoutConstraint?
    private var spaceLanguageBottomConstraint: NSLayoutConstraint?
    private var secondaryTopConstraint: NSLayoutConstraint?
    private var titleOffsetRatio: CGFloat = 0
    private var characterTitleOffset: CGFloat = 0
    /// Resting colours, captured so the flick can interpolate between them and
    /// restore exactly what was there — resolved for the current trait collection,
    /// since both are dynamic.
    private var restingSecondaryColor: UIColor = .secondaryLabel
    private var restingTitleColor: UIColor = .label
    /// How far down the resting (small) secondary is scaled from the size it is
    /// actually rendered at.
    private var secondaryRestScale: CGFloat = 1
    /// iOS 26+ Liquid Glass backing (a backmost, non-interactive glass view).
    /// nil below iOS 26, where the solid `backgroundColor` fill is used instead.
    /// Touches are owned entirely by `KeyboardTouchSurfaceView`, so this is purely
    /// visual (`isInteractive = false`).
    private var glassEffectView: UIVisualEffectView?
    private var themedGlassIsClear = false

    private let themePalette: KeyboardThemePalette?
    private var keyOutlines: Bool
    private var keyTransparency: Double
    private var keyBorderStrength: Double

    init(key: KeyboardKey, themePalette: KeyboardThemePalette? = nil, keyOutlines: Bool = false,
         keyTransparency: Double = 0, keyBorderStrength: Double = 0.5) {
        self.themePalette = themePalette
        self.keyOutlines = keyOutlines
        self.keyTransparency = keyTransparency
        self.keyBorderStrength = keyBorderStrength
        self.key = key
        super.init(frame: .zero)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateThemeSurface(transparency: Double, outlines: Bool, borderStrength: Double) {
        keyOutlines = outlines
        if themePalette != nil {
            keyTransparency = transparency
            keyBorderStrength = borderStrength
        }
        applyPressedState(animated: false)
    }

    func updateAppearance(
        shifted: Bool,
        traitCollection: UITraitCollection,
        metrics: KeyboardMetrics,
        showsSpaceIntro: Bool = false,
        spaceIntroText: String = "বাংলা (অবাধ)",
        spaceCaption: String = "বাংলা",
        capsLocked: Bool = false,
        returnPresentation: KeyboardReturnPresentation = .init(),
        showsBackToTyping: Bool = false
    ) {
        currentMetrics = metrics
        self.returnPresentation = returnPresentation
        isEnabled = key != .spacer && (key != .returnKey || returnPresentation.isEnabled)
        alpha = restingAlpha
        characterTitleOffset = 0
        let typeScale = rowHeight > 0 && metrics.minimumKeyHeight > 0
            ? rowHeight / metrics.minimumKeyHeight
            : 1
        layer.cornerRadius = metrics.keyCornerRadius
        layer.shadowRadius = metrics.keyShadowRadius
        layer.shadowOffset = metrics.keyShadowOffset
        if #available(iOS 26.0, *) {
            glassEffectView?.cornerConfiguration = .uniformCorners(radius: .fixed(metrics.keyCornerRadius))
        }
        spaceLanguageLabel.font = .systemFont(ofSize: metrics.spaceLanguageFontSize, weight: .regular)
        spaceLanguageTrailingConstraint?.constant = -max(8, metrics.keySpacing + 5)
        spaceLanguageBottomConstraint?.constant = -max(5, metrics.keyboardInsets.bottom + 3)

        // Rows style keys before attaching them. A detached key's own traits
        // can still be light even when the controller is already dark.
        applyPressedState(animated: false, traits: traitCollection)
        let foreground = key == .returnKey && returnPresentation.action.isProminent && isEnabled
            ? (themePalette?.actionInk.uiColor ?? UIColor.white) : (themePalette?.ink.uiColor ?? KeyboardTheme.textColor(for: traitCollection))
        setTitleColor(foreground, for: .normal)
        if key == .returnKey {
            // Native draws a disabled Return's glyph or word at 0.32 opacity.
            let faint = (themePalette?.ink.uiColor ?? KeyboardTheme.textColor(for: traitCollection))
                .withAlphaComponent(Self.disabledReturnOpacity)
            setTitleColor(faint, for: .disabled)
            tintColor = isEnabled ? foreground : faint
            adjustsImageWhenDisabled = false
        } else {
            setTitleColor((themePalette?.ink.uiColor.withAlphaComponent(0.78) ?? KeyboardTheme.secondaryTextColor(for: traitCollection)), for: .disabled)
            tintColor = foreground
        }
        setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: metrics.commandFontSize, weight: .regular),
            forImageIn: .normal
        )
        spaceLanguageLabel.textColor = (themePalette?.ink.uiColor.withAlphaComponent(0.78) ?? KeyboardTheme.secondaryTextColor(for: traitCollection))

        switch key {
        case let .character(value):
            let displayText = shifted ? value.uppercased() : value
            setTitle(displayText, for: .normal)
            setImage(nil, for: .normal)
            let fontSize = shifted && metrics.uppercaseCharacterFontSize > 0
                ? metrics.uppercaseCharacterFontSize : metrics.characterFontSize
            titleLabel?.font = .systemFont(ofSize: fontSize * typeScale, weight: .regular)
            characterTitleOffset = shifted
                ? metrics.uppercaseCharacterTitleOffset : metrics.characterTitleOffset
            keyPreviewText = displayText
        case let .symbol(symbol):
            setTitle(symbol.label, for: .normal)
            setImage(nil, for: .normal)
            titleLabel?.font = .systemFont(ofSize: metrics.symbolFontSize * typeScale, weight: .regular)
            keyPreviewText = symbol.label
        case .space:
            setTitle(showsSpaceIntro ? spaceIntroText : nil, for: .normal)
            setImage(nil, for: .normal)
            titleLabel?.font = .systemFont(ofSize: metrics.spaceIntroFontSize, weight: .regular)
            spaceLanguageLabel.text = showsSpaceIntro ? nil : spaceCaption
            spaceLanguageLabel.alpha = showsSpaceIntro ? 0 : 1
            keyPreviewText = nil
        case .returnKey:
            // Native draws a glyph for every action from iOS 26 and a word before.
            switch KeyboardReturnLabel.native(for: returnPresentation.action, usesGlyphs: Self.returnKeyUsesGlyphs) {
            case let .symbol(name):
                setTitle(nil, for: .normal)
                setImage(UIImage(systemName: name), for: .normal)
            case let .word(word):
                setTitle(word, for: .normal)
                setImage(nil, for: .normal)
                titleLabel?.font = .systemFont(ofSize: metrics.modeSwitchFontSize, weight: .regular)
                titleLabel?.adjustsFontSizeToFitWidth = true
                titleLabel?.minimumScaleFactor = 0.55
            }
            keyPreviewText = nil
        case .shift:
            setTitle(nil, for: .normal)
            // A double-tapped Shift is Caps Lock on iPhone, drawn as native does.
            setImage(
                UIImage(systemName: capsLocked ? "capslock.fill" : shifted ? "shift.fill" : "shift"),
                for: .normal
            )
            keyPreviewText = nil
        case .backspace:
            setTitle(nil, for: .normal)
            setImage(UIImage(systemName: "delete.left"), for: .normal)
            keyPreviewText = nil
        case let .modeSwitch(value):
            setTitle(value, for: .normal)
            setImage(nil, for: .normal)
            titleLabel?.font = .systemFont(ofSize: metrics.modeSwitchFontSize, weight: .regular)
            keyPreviewText = nil
        case .emoji:
            setTitle(nil, for: .normal)
            let image = showsBackToTyping
                ? UIImage(systemName: "keyboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: metrics.commandFontSize))
                : nativeEmojiGlyph(pointSize: metrics.commandFontSize, inverse: inkIsLight)
            setImage(image, for: .normal)
            keyPreviewText = nil
        case .globe:
            setTitle(nil, for: .normal)
            setImage(
                UIImage(
                    systemName: "globe",
                    withConfiguration: UIImage.SymbolConfiguration(
                        pointSize: metrics.commandFontSize,
                        weight: .regular
                    )
                ),
                for: .normal
            )
            keyPreviewText = nil
        case .tab:
            setTitle(nil, for: .normal)
            setImage(UIImage(systemName: "arrow.right.to.line.compact"), for: .normal)
            keyPreviewText = nil
        case .capsLock:
            setTitle(nil, for: .normal)
            setImage(UIImage(systemName: capsLocked ? "capslock.fill" : "capslock"), for: .normal)
            keyPreviewText = nil
        case .hideKeyboard:
            setTitle(nil, for: .normal)
            setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
            keyPreviewText = nil
        case .spacer:
            setTitle(nil, for: .normal)
            setImage(nil, for: .normal)
            keyPreviewText = nil
        }

        isAccessibilityElement = key != .spacer
        accessibilityTraits = [.button, .keyboardKey]
        if !isEnabled { accessibilityTraits.insert(.notEnabled) }
        accessibilityValue = nil
        switch key {
        case .character, .symbol, .modeSwitch:
            accessibilityLabel = title(for: .normal)
        case .space: accessibilityLabel = "Space"
        case .returnKey: accessibilityLabel = returnPresentation.action.title
        case .shift:
            accessibilityLabel = capsLocked ? "Caps Lock" : "Shift"
            accessibilityValue = shifted || capsLocked ? "On" : "Off"
        case .backspace: accessibilityLabel = "Delete"
        case .emoji: accessibilityLabel = showsBackToTyping ? "Back to typing" : "Emoji"
        case .globe: accessibilityLabel = "Next keyboard"
        case .tab: accessibilityLabel = "Tab"
        case .capsLock:
            accessibilityLabel = "Caps Lock"
            accessibilityValue = capsLocked ? "On" : "Off"
        case .hideKeyboard: accessibilityLabel = "Hide keyboard"
        case .spacer: accessibilityLabel = nil
        }

        updateSecondaryLabel(traitCollection: traitCollection, metrics: metrics, typeScale: typeScale)
    }

    /// The iPad flick-down glyph, drawn small in the top-left the way native does.
    /// Nothing is drawn when the key has no secondary, which is every key on
    /// iPhone and every command key everywhere.
    private func updateSecondaryLabel(
        traitCollection: UITraitCollection,
        metrics: KeyboardMetrics,
        typeScale: CGFloat
    ) {
        guard showsSecondaryLabel, let secondary = secondarySymbol ?? key.padSecondary else {
            secondaryLabel.isHidden = true
            titleOffsetRatio = 0
            return
        }
        secondaryLabel.isHidden = false
        secondaryLabel.text = secondary.label
        // Rendered at the PRIMARY size and scaled DOWN to rest. The flick then
        // scales toward 1.0, where the glyph is drawn at its native resolution.
        // Rendering small and scaling UP is what made it look zoomed and soft — a
        // 2x raster upscale of an 11.8pt glyph.
        let restFont = metrics.padSecondaryFontSize * typeScale
        let fullFont = metrics.characterFontSize * typeScale
        secondaryRestScale = fullFont > 0 ? restFont / fullFont : 1
        secondaryLabel.font = .systemFont(ofSize: fullFont, weight: .regular)
        restingSecondaryColor = themePalette?.ink.uiColor.withAlphaComponent(0.78) ?? KeyboardTheme.padSecondaryTextColor(for: traitCollection)
        restingTitleColor = themePalette?.ink.uiColor ?? KeyboardTheme.textColor(for: traitCollection)
        secondaryLabel.textColor = restingSecondaryColor
        secondaryTopConstraint?.constant = metrics.padSecondaryTopInset * typeScale
            + UIFont.systemFont(ofSize: restFont).lineHeight / 2
        // Native centres the primary glyph at ~70% of the key height rather than at
        // 50%, which is what makes room for the secondary without shrinking it.
        titleOffsetRatio = 0.185
        if flickProgress == 0 {
            secondaryLabel.transform = restTransform
        }
        setNeedsLayout()
    }

    /// Offset the primary glyph by a fraction of THIS key's height, not of
    /// `minimumKeyHeight`. The two are the same on every row except the 13-inch
    /// iPad's number row, which native draws 45.5pt tall against 61pt letter rows
    /// (59 against 79 in landscape). Measuring from the letter-row height there
    /// pushed the digit to 78% of its key with the ink flush against the bottom
    /// edge, where native sits at 70.3% with 8.5pt of clearance.
    /// Both labels are laid out at progress 0 and then transformed, so the resting
    /// geometry stays the single source of truth and nothing re-lays-out mid-drag.
    private func applyFlickProgress() {
        guard showsSecondaryLabel, !secondaryLabel.isHidden, let title = titleLabel else { return }
        let t = max(0, min(1, flickProgress))
        guard t > 0 else {
            secondaryLabel.transform = restTransform
            secondaryLabel.textColor = restingSecondaryColor
            title.alpha = 1
            return
        }
        // Ends at the KEY's centre, not the primary's. The primary rests at ~70% of
        // the key height to leave room for this label above it; sending the glyph
        // there left it sitting low. A key showing one glyph centres it, and that is
        // what this becomes.
        let rise = bounds.midY - secondaryLabel.center.y
        let scale = secondaryRestScale + (1 - secondaryRestScale) * t
        secondaryLabel.transform = CGAffineTransform(translationX: 0, y: rise * t)
            .scaledBy(x: scale, y: scale)
        // Size AND colour. Without the colour it grows into a big faint grey glyph
        // that never actually becomes the primary — the morph is what sells the
        // gesture, and half a morph reads as a bug.
        secondaryLabel.textColor = Self.blend(restingSecondaryColor, restingTitleColor, t)
        // The primary only fades; it does NOT move. Translating it as well meant a
        // half-transparent glyph visibly sliding back up on release, which is the
        // "awkward" part — there is nothing to slide back if it never left.
        title.alpha = 1 - t
    }

    /// Put the key back to rest with no animation, cancelling any spring-back in
    /// flight. Used when the flick COMMITS: the character is already in the
    /// document, so animating the old glyph back would show the key un-typing
    /// itself for the length of the animation.
    func snapFlickToRest() {
        secondaryLabel.layer.removeAllAnimations()
        titleLabel?.layer.removeAllAnimations()
        flickProgress = 0
        secondaryLabel.transform = restTransform
        secondaryLabel.textColor = restingSecondaryColor
        titleLabel?.alpha = 1
    }

    private var restTransform: CGAffineTransform {
        CGAffineTransform(scaleX: secondaryRestScale, y: secondaryRestScale)
    }

    private static func blend(_ from: UIColor, _ to: UIColor, _ t: CGFloat) -> UIColor {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        guard from.getRed(&fr, green: &fg, blue: &fb, alpha: &fa),
              to.getRed(&tr, green: &tg, blue: &tb, alpha: &ta) else { return to }
        return UIColor(
            red: fr + (tr - fr) * t,
            green: fg + (tg - fg) * t,
            blue: fb + (tb - fb) * t,
            alpha: fa + (ta - fa) * t
        )
    }

    override func titleRect(forContentRect contentRect: CGRect) -> CGRect {
        let rect = super.titleRect(forContentRect: contentRect)
            .offsetBy(dx: 0, dy: contentRect.height * titleOffsetRatio + characterTitleOffset)
        // Text glyphs (`.?123`) sit a point further in and a point lower than the
        // symbols do — measured 8.0/9.0 against the symbols' 6.5/8.0 and 6.0.
        return align(rect, in: contentRect, textGlyph: true)
    }

    override func imageRect(forContentRect contentRect: CGRect) -> CGRect {
        let rect = align(super.imageRect(forContentRect: contentRect), in: contentRect, textGlyph: false)
        return traitCollection.userInterfaceIdiom == .phone ? rect.offsetBy(dx: 0, dy: phoneGlyphOffset) : rect
    }

    /// Native offsets its return and emoji glyphs 1pt up and leaves shift and
    /// delete at (0,0) (UIKitCore 26.5 `symbolImageControlKeyOffset`). Against
    /// UIButton's centring that measures, glyph centre to cap centre on a 440pt
    /// phone, as shift/delete 0.67pt lower and return/emoji 0.33-0.5pt higher.
    private var phoneGlyphOffset: CGFloat {
        switch key {
        case .shift, .backspace: 2.0 / 3
        case .returnKey where currentImage != nil: -1.0 / 3
        case .emoji: -0.5
        default: 0
        }
    }

    /// The insets here are the RECT's, not the ink's. An SF Symbol's visible ink
    /// sits inside its image rect by a couple of points, and a title rect carries
    /// its font's leading, so these are native's measured ink insets less that
    /// padding: aligning the rects to native's numbers directly put every glyph
    /// 2-3pt too far into the key.
    private func align(_ rect: CGRect, in contentRect: CGRect, textGlyph: Bool) -> CGRect {
        // nil insets means this family centres its command glyphs, which the iPad
        // mini does and every larger iPad does not.
        guard glyphAlignment != .centred, let ink = currentMetrics.padGlyphInsets else {
            return rect
        }
        // Native's numbers are INK insets; an SF Symbol's ink sits inside its image
        // rect and a title rect carries its font's leading, so back that padding out
        // or every glyph lands 2-3pt further into the key than it should.
        let padding: CGFloat = textGlyph ? 0.5 : 2
        let leading = max(0, ink.left - padding)
        let trailing = max(0, ink.right - padding)
        let bottom = max(0, ink.bottom - (textGlyph ? 4.5 : 2.5))
        var aligned = rect
        aligned.origin.y = contentRect.maxY - bottom - rect.height
        switch glyphAlignment {
        case .bottomLeading:
            aligned.origin.x = contentRect.minX + leading
        case .bottomTrailing:
            aligned.origin.x = contentRect.maxX - trailing - rect.width
        case .centred:
            break
        }
        return aligned
    }

    var previewText: String? {
        keyPreviewText
    }

    private func configure() {
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (button: KeyboardKeyButton, _) in
            // Inheritance can change after attachment without another controller
            // appearance pass. Correct the fill before drawing that environment.
            button.applyPressedState(animated: false)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(accessibilityMaterialDidChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil
        )
        translatesAutoresizingMaskIntoConstraints = true
        layer.cornerRadius = KeyboardTheme.defaultMetrics.keyCornerRadius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = KeyboardTheme.defaultMetrics.keyShadowOpacity
        layer.shadowRadius = KeyboardTheme.defaultMetrics.keyShadowRadius
        layer.shadowOffset = KeyboardTheme.defaultMetrics.keyShadowOffset
        contentHorizontalAlignment = .center
        contentVerticalAlignment = .center

        // Only the `.regular`/`.clear` styles use a Liquid Glass effect view (its
        // specular rim is what the product owner flagged as "raised"); the
        // default `.translucent` and `.solid` use a plain fill in
        // applyPressedState instead. The touch surface owns hit-testing, so the
        // glass is non-interactive; the button's own layer keeps the shadow
        // (a clipped effect view can't cast an outer shadow).
        if #available(iOS 26.0, *) {
            let glassStyle: UIGlassEffect.Style?
            switch themePalette == nil ? KeyboardGlassStyle.current
                : (keyTransparency >= 0.45 ? .clear : .regular) {
            case .regular: glassStyle = .regular
            case .clear: glassStyle = .clear
            case .translucent, .solid: glassStyle = nil
            }
            if let glassStyle {
                themedGlassIsClear = themePalette != nil && glassStyle == .clear
                let effect = UIGlassEffect(style: glassStyle)
                effect.isInteractive = false
                let effectView = UIVisualEffectView(effect: effect)
                effectView.isUserInteractionEnabled = false
                effectView.frame = bounds
                effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                effectView.cornerConfiguration = .uniformCorners(
                    radius: .fixed(KeyboardTheme.defaultMetrics.keyCornerRadius)
                )
                effectView.layer.cornerCurve = .continuous
                effectView.clipsToBounds = true
                insertSubview(effectView, at: 0)
                glassEffectView = effectView
            }
        }

        // Native iPad prints the flick-down glyph horizontally CENTRED near the top
        // of the key (not in a corner — verified by zooming the reference capture),
        // in the secondary text colour, with the primary glyph pushed below centre.
        secondaryLabel.translatesAutoresizingMaskIntoConstraints = false
        secondaryLabel.textAlignment = .center
        secondaryLabel.isUserInteractionEnabled = false
        secondaryLabel.isHidden = true
        addSubview(secondaryLabel)
        // Pinned by its CENTRE, not its top: the flick scales this label about its
        // centre, and a top-pinned label would drift as it grew.
        let secondaryCentre = secondaryLabel.centerYAnchor.constraint(equalTo: topAnchor, constant: 14)
        secondaryTopConstraint = secondaryCentre
        NSLayoutConstraint.activate([
            secondaryLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            secondaryCentre
        ])

        spaceLanguageLabel.translatesAutoresizingMaskIntoConstraints = false
        spaceLanguageLabel.font = .systemFont(
            ofSize: KeyboardTheme.defaultMetrics.spaceLanguageFontSize,
            weight: .regular
        )
        spaceLanguageLabel.textAlignment = .right
        spaceLanguageLabel.isHidden = key != .space
        spaceLanguageLabel.isUserInteractionEnabled = false
        addSubview(spaceLanguageLabel)

        let trailingConstraint = spaceLanguageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        let bottomConstraint = spaceLanguageLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7)
        spaceLanguageTrailingConstraint = trailingConstraint
        spaceLanguageBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            trailingConstraint,
            bottomConstraint
        ])
    }

    @objc private func accessibilityMaterialDidChange() {
        applyPressedState(animated: false)
    }

    private var isCursorModeDimmed = false

    private var restingAlpha: CGFloat {
        // A disabled Return keeps its key face; only its glyph fades, as native's
        // does (see `disabledReturnOpacity`).
        let normal: CGFloat = key == .spacer ? 0 : 1
        guard isCursorModeDimmed else { return normal }
        // Native space-bar cursor mode drops key faces to 0.5 (light) or 0.6
        // (dark) while their labels fade out (UIKitCore 26.5).
        return min(normal, traitCollection.userInterfaceStyle == .dark ? 0.6 : 0.5)
    }

    /// Dims the key for space-bar cursor mode, or restores it, over native's
    /// 0.2 s ease-in-out.
    func setCursorModeDimmed(_ dimmed: Bool) {
        guard dimmed != isCursorModeDimmed else { return }
        isCursorModeDimmed = dimmed
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            self.alpha = self.restingAlpha
            let contentAlpha: CGFloat = dimmed ? 0 : 1
            for label in [self.titleLabel, self.imageView, self.secondaryLabel, self.spaceLanguageLabel] as [UIView?] {
                label?.alpha = contentAlpha
            }
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            // Native shows and removes the pressed state instantly (UIKBKeyView
            // overlay with implicit animations disabled); the controller holds it
            // 59 ms after lift, as native's delayed deactivation does.
            applyPressedState(animated: false)
            if key == .backspace {
                // Native draws delete.left.fill while the delete key is pressed.
                setImage(UIImage(systemName: isHighlighted ? "delete.left.fill" : "delete.left"), for: .normal)
            }
        }
    }

    private func backgroundColor(for traitCollection: UITraitCollection, highlighted: Bool) -> UIColor {
        switch key {
        case .spacer: .clear
        case .character, .symbol, .space:
            highlighted
                ? KeyboardTheme.highlightedPrimaryKeyColor(for: traitCollection)
                : KeyboardTheme.primaryKeyColor(for: traitCollection)
        case .shift, .backspace, .modeSwitch, .emoji, .globe, .returnKey,
             .tab, .capsLock, .hideKeyboard:
            highlighted
                ? KeyboardTheme.highlightedUtilityKeyColor(for: traitCollection)
                : KeyboardTheme.utilityKeyColor(for: traitCollection)
        }
    }

    /// Native has drawn the Return key as a glyph since iOS 26, and as a word
    /// before that.
    static var returnKeyUsesGlyphs: Bool {
        if #available(iOS 26.0, *) { true } else { false }
    }

    static let disabledReturnOpacity: CGFloat = 0.32

    /// Native's action key: rgb(0,122,255) in light and dark, measured on iOS
    /// 26.5 and 27.2 (UIKBColorKeyBlueKeyBackground), not the adaptive system blue.
    static let nativeActionBlue = UIColor(red: 0, green: 122 / 255, blue: 1, alpha: 1)

    /// Measured over native's backdrop: rgb(192,194,197) on (226,228,232) in
    /// light, 116 on 23 in dark. The same tints native uses for a pressed key.
    static func disabledActionFill(for traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.40)
            : UIColor.black.withAlphaComponent(0.15)
    }

    private func applyPressedState(animated: Bool, traits: UITraitCollection? = nil) {
        let appearance = traits ?? traitCollection
        let updates = {
            let prominent = self.key == .returnKey && self.returnPresentation.action.isProminent
            // A prominent action that is disabled keeps a filled key, dimmed
            // instead of blue (native light: black at 15% over the backdrop).
            let isAction = prominent && (self.isEnabled || self.themePalette == nil)
            let actionColor = self.isEnabled
                ? (self.themePalette?.accent.uiColor ?? Self.nativeActionBlue).withAlphaComponent(self.isHighlighted ? 0.8 : 1)
                : Self.disabledActionFill(for: appearance)
            let opaque = UIAccessibility.isReduceTransparencyEnabled || appearance.accessibilityContrast == .high
            if let palette = self.themePalette {
                self.glassEffectView?.isHidden = opaque
                self.backgroundColor = opaque ? (isAction ? actionColor : palette.opaqueKey.uiColor) : .clear
                if #available(iOS 26.0, *), !opaque,
                   let effectView = self.glassEffectView {
                    let wantsClear = self.keyTransparency >= 0.45
                    if self.themedGlassIsClear != wantsClear {
                        effectView.effect = UIGlassEffect(style: wantsClear ? .clear : .regular)
                        self.themedGlassIsClear = wantsClear
                    }
                    if let effect = effectView.effect as? UIGlassEffect {
                        effect.tintColor = isAction ? actionColor : palette.surface.uiColor.withAlphaComponent(
                            min(1, palette.tintOpacity * (1 - self.keyTransparency)
                                + (self.isHighlighted ? 0.18 : 0)))
                        effectView.effect = effect
                    }
                } else if !opaque {
                    self.backgroundColor = (isAction ? actionColor : palette.opaqueKey.uiColor)
                        .withAlphaComponent(1 - self.keyTransparency)
                }
            } else if #available(iOS 26.0, *), let effectView = self.glassEffectView,
               let effect = effectView.effect as? UIGlassEffect {
                // Glass path (.regular/.clear): the fill is the glass view; tint
                // it (brighter when pressed) instead of swapping a solid color.
                self.backgroundColor = .clear
                effect.tintColor = isAction
                    ? actionColor
                    : KeyboardTheme.glassKeyTint(
                    for: appearance,
                    highlighted: self.isHighlighted
                )
                effectView.effect = effect
            } else if KeyboardGlassStyle.current == .translucent {
                // Flat translucent fill: native-like "simple transparency" with
                // no specular rim / raised edge.
                self.backgroundColor = isAction ? actionColor : KeyboardTheme.glassKeyTint(
                    for: appearance,
                    highlighted: self.isHighlighted
                )
            } else {
                self.backgroundColor = isAction ? actionColor : self.backgroundColor(
                    for: appearance,
                    highlighted: self.isHighlighted
                )
            }
            let themedBorderWidth = 0.25 + self.keyBorderStrength * 0.5
            self.layer.borderWidth = self.keyOutlines
                ? (appearance.accessibilityContrast == .high ? 1 : self.themePalette == nil ? 0.5 : themedBorderWidth)
                : 0
            self.layer.borderColor = (self.themePalette?.ink.uiColor ?? KeyboardTheme.textColor(for: appearance))
                .withAlphaComponent(appearance.accessibilityContrast == .high ? 0.8
                    : self.themePalette == nil ? 0.35 : 0.2 + self.keyBorderStrength * 0.3).cgColor
            let restShadow = self.currentMetrics.keyShadowOpacity
            self.layer.shadowOpacity = self.isHighlighted
                ? max(0, restShadow - 0.12)
                : restShadow
            // Native keys do not shrink when pressed.
            self.transform = .identity
        }

        guard animated && !UIAccessibility.isReduceMotionEnabled else {
            updates()
            return
        }
        UIView.animate(
            withDuration: isHighlighted ? 0.045 : 0.075,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut],
            animations: updates
        )
    }

    /// The emoji key's grinning face. Native uses the private symbol
    /// `emoji.face.grinning`, which third parties cannot load, and no public
    /// symbol grins (`face.smiling` is a closed smile). So Obadh draws its own
    /// line face in native's proportions, measured from native's rendering at
    /// 19pt Regular (iOS 27.2): a ring a sixth of the radius thick, oval eyes,
    /// and an open grin whose upper lip is a band over a gap for the teeth.
    /// The ring spans the control-glyph point size, as native's does. Template
    /// rendering lets `tintColor` (the key's ink) apply.
    ///
    /// On a dark keyboard native shows the same face inverted: a solid disc with
    /// the eyes and mouth cut out and the teeth left in (iOS 27.2, measured on
    /// the dark keyboard; ink within 1.1% of native's at 3x). `inverse` draws
    /// that, from the same features.
    private func nativeEmojiGlyph(pointSize: CGFloat, inverse: Bool) -> UIImage {
        let side = ceil(pointSize) + 2
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let r = pointSize / 2
            let c = CGPoint(x: side / 2, y: side / 2)
            // Coordinates are in units of the radius, y growing downward.
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * r, y: c.y + y * r) }
            func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> UIBezierPath {
                UIBezierPath(ovalIn: CGRect(x: c.x + (x - rx) * r, y: c.y + (y - ry) * r, width: 2 * rx * r, height: 2 * ry * r))
            }
            let features = UIBezierPath()
            for sign in [-1.0, 1.0] as [CGFloat] {
                features.append(oval(sign * 0.29, -0.227, 0.117, 0.139))
            }
            // Grin: the upper edge is the parabola y = 0.148 - 0.28x^2; each
            // corner turns down into a side that curves round to the chin.
            let mouth = UIBezierPath()
            let lipY = 0.148 - 0.28 * 0.575 * 0.575
            mouth.move(to: point(-0.575, lipY))
            mouth.addQuadCurve(to: point(0.575, lipY), controlPoint: point(0, 2 * 0.148 - lipY))
            mouth.addQuadCurve(to: point(0.643, 0.07), controlPoint: point(0.618, 0.0625))
            mouth.addCurve(to: point(0, 0.673), controlPoint1: point(0.643, 0.07 + 0.55 * 0.603), controlPoint2: point(0.545 * 0.643, 0.673))
            mouth.addCurve(to: point(-0.643, 0.07), controlPoint1: point(-0.545 * 0.643, 0.673), controlPoint2: point(-0.643, 0.07 + 0.55 * 0.603))
            mouth.addQuadCurve(to: point(-0.575, lipY), controlPoint: point(-0.618, 0.0625))
            mouth.close()
            features.append(mouth)
            // Teeth: a round-capped band parallel to the lip, inside the mouth.
            let teethY = 0.148 + 0.16 - 0.28 * 0.452 * 0.452
            let teeth = UIBezierPath()
            teeth.move(to: point(-0.452, teethY))
            teeth.addQuadCurve(to: point(0.452, teethY), controlPoint: point(0, 2 * (0.148 + 0.16) - teethY))
            let band = UIBezierPath(cgPath: teeth.cgPath.copy(
                strokingWithWidth: 0.12 * r, lineCap: .round, lineJoin: .round, miterLimit: 10
            ))
            UIColor.black.setFill()
            if inverse {
                // A solid face; the eyes and mouth are cut out, the teeth stay.
                oval(0, 0, 1, 1).fill()
                context.cgContext.setBlendMode(.clear)
                features.fill()
                context.cgContext.setBlendMode(.normal)
                band.fill()
            } else {
                // A ring a sixth of the radius thick; the eyes and mouth are ink,
                // the teeth are cut out of the mouth.
                let face = oval(0, 0, 1, 1)
                face.append(oval(0, 0, 5.0 / 6, 5.0 / 6))
                face.usesEvenOddFillRule = true
                face.fill()
                features.fill()
                context.cgContext.setBlendMode(.clear)
                band.fill()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// Light ink means a dark key, where native's emoji key shows the inverse face.
    private var inkIsLight: Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard let ink = tintColor?.resolvedColor(with: traitCollection),
              ink.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return traitCollection.userInterfaceStyle == .dark
        }
        return ThemeColor(red: Double(red), green: Double(green), blue: Double(blue)).luminance > 0.4
    }
}
