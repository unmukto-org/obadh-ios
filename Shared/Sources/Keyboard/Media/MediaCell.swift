import UIKit

/// One tile: KLIPY's blurred placeholder first, then the preview. It animates
/// only while the panel says it may.
final class MediaCell: UICollectionViewCell {
    static let reuseIdentifier = "MediaCell"

    private let placeholderView = UIImageView()
    private let artworkView = UIView()
    private let creditLabel = UILabel()
    private let creditBackdrop = UIView()
    private let unavailableView = UIImageView(image: UIImage(systemName: "photo"))
    private let dimView = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let checkmark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private var loadTask: Task<Void, Never>?
    private(set) var player: MediaFramePlayer?
    private(set) var slug: String?
    /// Called on the main actor when the preview is ready to be animated.
    var onReady: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 10
        contentView.layer.cornerCurve = .continuous
        contentView.layer.masksToBounds = true

        placeholderView.contentMode = .scaleAspectFill
        placeholderView.clipsToBounds = true
        artworkView.isUserInteractionEnabled = false
        artworkView.layer.masksToBounds = true
        creditBackdrop.isHidden = true
        creditLabel.font = .systemFont(ofSize: 10, weight: .medium)
        creditLabel.textColor = .white
        creditLabel.lineBreakMode = .byTruncatingTail
        creditBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        dimView.alpha = 0
        spinner.color = .white
        spinner.hidesWhenStopped = true
        checkmark.tintColor = .white
        checkmark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        checkmark.alpha = 0
        checkmark.contentMode = .center

        unavailableView.contentMode = .center
        unavailableView.isHidden = true
        unavailableView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        for view in [placeholderView, unavailableView, artworkView, creditBackdrop, dimView, spinner, checkmark] {
            contentView.addSubview(view)
        }
        creditBackdrop.addSubview(creditLabel)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        placeholderView.frame = bounds
        unavailableView.frame = bounds
        artworkView.frame = bounds
        dimView.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        checkmark.frame = bounds
        creditBackdrop.frame = CGRect(x: 0, y: bounds.height - 16, width: bounds.width, height: 16)
        creditLabel.frame = creditBackdrop.bounds.insetBy(dx: 5, dy: 0)
    }

    func configure(item: MediaItem, kind: MediaKind, traitCollection: UITraitCollection,
                   load: @escaping @Sendable () async throws -> Data) {
        reset()
        slug = item.slug
        let isSticker = kind == .stickers
        contentView.backgroundColor = KeyboardTheme.emojiSearchBackgroundColor(for: traitCollection)
        unavailableView.tintColor = KeyboardTheme.emojiPlaceholderColor(for: traitCollection)
        artworkView.layer.contentsGravity = isSticker ? .resizeAspect : .resizeAspectFill
        if !isSticker, let blur = item.blurPreview { placeholderView.image = UIImage(data: blur) }
        // A caption bar under a free-floating sticker reads as part of the art;
        // there the credit is spoken and shown on copy instead.
        creditBackdrop.isHidden = item.attribution.isEmpty || isSticker
        creditLabel.text = item.attribution
        accessibilityLabel = [item.title, kind.singular, item.attribution.isEmpty ? nil : "by \(item.attribution)"]
            .compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = "Copies it so you can paste it in your message."

        // Decode at the size on screen, never larger than the artwork itself.
        let scale = traitCollection.displayScale
        let side = max(bounds.width, bounds.height) * scale
        let pixels = Int(min(side.rounded(.up), CGFloat(max(item.preview.width, item.preview.height))))
        let layer = artworkView.layer
        loadTask = Task { [weak self] in
            guard let data = try? await load() else {
                // Nothing usable arrived. Say so quietly; the tile can still be tapped.
                if !Task.isCancelled, let self, self.slug == item.slug { self.unavailableView.isHidden = false }
                return
            }
            guard !Task.isCancelled else { return }
            let source = await Task.detached(priority: .userInitiated) {
                MediaFrameSource(data: data, maxPixelSize: pixels)
            }.value
            guard let self, let source, !Task.isCancelled, self.slug == item.slug else { return }
            let player = MediaFramePlayer(source: source, layer: layer)
            self.player = player
            player.showFirstFrame()
            // A sticker sits on the keyboard itself once it has arrived.
            if isSticker { self.contentView.backgroundColor = .clear }
            self.onReady?()
        }
    }

    /// Skeleton tile shown while the first page loads.
    func configurePlaceholder(traitCollection: UITraitCollection, pulses: Bool) {
        reset()
        isAccessibilityElement = false
        contentView.backgroundColor = KeyboardTheme.emojiSearchBackgroundColor(for: traitCollection)
        guard pulses else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.45
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        contentView.layer.add(pulse, forKey: "pulse")
    }

    func setCopying(_ copying: Bool) {
        copying ? spinner.startAnimating() : spinner.stopAnimating()
        UIView.animate(withDuration: 0.15) { self.dimView.alpha = copying ? 1 : 0 }
    }

    func flashCopied(animated: Bool) {
        spinner.stopAnimating()
        dimView.alpha = 1
        checkmark.alpha = 1
        checkmark.transform = animated ? CGAffineTransform(scaleX: 0.6, y: 0.6) : .identity
        UIView.animate(withDuration: animated ? 0.3 : 0, delay: 0, usingSpringWithDamping: 0.6,
                       initialSpringVelocity: 0, options: []) { self.checkmark.transform = .identity }
        UIView.animate(withDuration: 0.25, delay: 0.9, options: []) {
            self.dimView.alpha = 0
            self.checkmark.alpha = 0
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
                self.contentView.alpha = self.isHighlighted ? 0.8 : 1
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        reset()
    }

    /// Stops the download, the decoder and the animation, and frees the frame.
    func reset() {
        loadTask?.cancel()
        loadTask = nil
        player?.invalidate()
        player = nil
        slug = nil
        onReady = nil
        artworkView.layer.contents = nil
        placeholderView.image = nil
        unavailableView.isHidden = true
        contentView.layer.removeAnimation(forKey: "pulse")
        creditBackdrop.isHidden = true
        spinner.stopAnimating()
        dimView.alpha = 0
        checkmark.alpha = 0
        isAccessibilityElement = true
    }
}

/// The trailing tile: a spinner while the next page loads, or a retry button.
final class MediaStatusCell: UICollectionViewCell {
    static let reuseIdentifier = "MediaStatusCell"
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIImageView(image: UIImage(systemName: "arrow.clockwise.circle.fill"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        retry.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        retry.contentMode = .center
        contentView.addSubview(spinner)
        contentView.addSubview(retry)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        retry.frame = contentView.bounds
    }

    func configure(failed: Bool, traitCollection: UITraitCollection) {
        retry.isHidden = !failed
        retry.tintColor = KeyboardTheme.emojiCategoryTintColor(selected: false, traitCollection: traitCollection)
        spinner.color = retry.tintColor
        failed ? spinner.stopAnimating() : spinner.startAnimating()
        isAccessibilityElement = failed
        accessibilityLabel = "Load more"
        accessibilityTraits = .button
    }
}
