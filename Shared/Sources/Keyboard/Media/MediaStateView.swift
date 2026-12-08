import UIKit

/// The panel's full-area messages: the opt-in question, the Full Access notice,
/// empty results and errors. Text follows Dynamic Type up to a size that still
/// fits a keyboard-height panel.
final class MediaStateView: UIView {
    enum Content {
        case hidden
        case message(icon: String?, title: String, detail: String?, primary: String?, secondary: String?)
    }

    var onPrimary: (() -> Void)?
    var onSecondary: (() -> Void)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let primaryButton = UIButton(type: .system)
    private let secondaryButton = UIButton(type: .system)
    private let buttonRow = UIStackView()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        maximumContentSizeCategory = .extraExtraLarge

        iconView.contentMode = .center
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 26, weight: .regular)
        titleLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8
        detailLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .regular))
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        detailLabel.adjustsFontSizeToFitWidth = true
        detailLabel.minimumScaleFactor = 0.75

        var filled = UIButton.Configuration.filled()
        filled.cornerStyle = .capsule
        filled.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        primaryButton.configuration = filled
        var plain = UIButton.Configuration.gray()
        plain.cornerStyle = .capsule
        plain.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        secondaryButton.configuration = plain
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        secondaryButton.addTarget(self, action: #selector(secondaryTapped), for: .touchUpInside)

        buttonRow.axis = .horizontal
        buttonRow.spacing = 10
        buttonRow.addArrangedSubview(secondaryButton)
        buttonRow.addArrangedSubview(primaryButton)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        for view in [iconView, titleLabel, detailLabel, buttonRow] as [UIView] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(10, after: detailLabel)
        stack.setCustomSpacing(10, after: titleLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ content: Content) {
        guard case let .message(icon, title, detail, primary, secondary) = content else {
            isHidden = true
            return
        }
        isHidden = false
        iconView.image = icon.flatMap { UIImage(systemName: $0) }
        titleLabel.text = title
        detailLabel.text = detail
        detailLabel.isHidden = detail == nil
        primaryButton.configuration?.title = primary
        primaryButton.isHidden = primary == nil
        secondaryButton.configuration?.title = secondary
        secondaryButton.isHidden = secondary == nil
        buttonRow.isHidden = primary == nil && secondary == nil
        setNeedsLayout()
        UIAccessibility.post(notification: .layoutChanged, argument: titleLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // In the single-row search layout there is no room for the icon.
        let compact = bounds.height < 150
        if iconView.isHidden != (compact || iconView.image == nil) {
            iconView.isHidden = compact || iconView.image == nil
        }
        if detailLabel.text != nil, detailLabel.isHidden != (bounds.height < 96) {
            detailLabel.isHidden = bounds.height < 96
        }
    }

    func applyTheme(_ traitCollection: UITraitCollection) {
        iconView.tintColor = KeyboardTheme.emojiPlaceholderColor(for: traitCollection)
        titleLabel.textColor = KeyboardTheme.textColor(for: traitCollection)
        detailLabel.textColor = KeyboardTheme.emojiCategoryTintColor(selected: false, traitCollection: traitCollection)
    }

    @objc private func primaryTapped() { onPrimary?() }
    @objc private func secondaryTapped() { onSecondary?() }
}

/// A short confirmation that floats over the grid and goes away by itself.
/// VoiceOver hears it as an announcement.
final class MediaToastView: UIView {
    private let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let iconView = UIImageView()
    private let label = UILabel()
    private var hideWork: DispatchWorkItem?
    private(set) var isShowing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        isUserInteractionEnabled = false
        maximumContentSizeCategory = .extraExtraLarge
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        let stack = UIStackView(arrangedSubviews: [iconView, label])
        stack.spacing = 7
        stack.alignment = .center
        effectView.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)
        effectView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: effectView.contentView.topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor, constant: -9),
            stack.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor, constant: -16)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.layer.cornerRadius = min(22, bounds.height / 2)
    }

    func applyTheme(_ traitCollection: UITraitCollection) {
        label.textColor = KeyboardTheme.textColor(for: traitCollection)
    }

    func show(_ text: String, symbol: String, in container: UIView) {
        hideWork?.cancel()
        label.text = text
        iconView.image = UIImage(systemName: symbol)
        iconView.tintColor = symbol.hasPrefix("checkmark") ? .systemGreen : .systemOrange
        isShowing = true
        container.bringSubviewToFront(self)
        let reduced = UIAccessibility.isReduceMotionEnabled
        if alpha == 0, !reduced { transform = CGAffineTransform(translationX: 0, y: -8) }
        UIView.animate(withDuration: reduced ? 0.15 : 0.3, delay: 0, usingSpringWithDamping: 0.8,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState]) {
            self.alpha = 1
            self.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: text)
        let work = DispatchWorkItem { [weak self] in self?.hide(animated: true) }
        hideWork = work
        // Long enough to read twice; VoiceOver users hear it instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    func hide(animated: Bool) {
        hideWork?.cancel()
        hideWork = nil
        isShowing = false
        UIView.animate(withDuration: animated ? 0.25 : 0) { self.alpha = 0 }
    }
}
