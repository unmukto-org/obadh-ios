import os
import UIKit

@MainActor
protocol MediaPanelViewDelegate: AnyObject {
    func mediaPanelViewDidRequestSearch(_ view: MediaPanelView)
    func mediaPanelViewDidRequestClearSearch(_ view: MediaPanelView)
    /// The panel left a finished search by itself (the recents tab); the typed
    /// text held by the keyboard must be forgotten too.
    func mediaPanelViewDidDiscardSearch(_ view: MediaPanelView)
    func mediaPanelViewDidRequestKeyboard(_ view: MediaPanelView)
    func mediaPanelViewDidToggleSearchLanguage(_ view: MediaPanelView)
    func mediaPanelViewDidBeginBackspace(_ view: MediaPanelView)
    func mediaPanelViewDidEndBackspace(_ view: MediaPanelView)
    /// A light tap for a control; `success` after something was copied.
    func mediaPanelView(_ view: MediaPanelView, feedbackForSuccess success: Bool)
}

/// The GIF and sticker picker: a search field, a grid, and a bar to switch
/// between recents, GIFs and stickers. It is laid out like the emoji panel and
/// uses the same colors, so the two read as one family.
///
/// A keyboard cannot put an image into the host app. Tapping a tile copies the
/// animation, and the panel tells the user to paste it.
final class MediaPanelView: UIView {
    weak var delegate: MediaPanelViewDelegate?

    /// What search adds above the keys: the field, a gap, and one row of results.
    static var searchChromeHeight: CGFloat {
        Metrics.searchTop + Metrics.searchHeight + Metrics.collectionTopSpacing + Metrics.searchRowHeight + 12
    }

    private enum Metrics {
        static let searchTop: CGFloat = 10
        static let searchHorizontalInset: CGFloat = 14
        static let searchHeight: CGFloat = 44
        static let searchCornerRadius: CGFloat = 22
        static let collectionTopSpacing: CGFloat = 9
        static let collectionBottomSpacing: CGFloat = 4
        static let barHeight: CGFloat = 44
        static let searchRowHeight: CGFloat = 92
        static let markHeight: CGFloat = 13
        static let maxAnimatingCells = 12
        static let placeholderCount = 8
    }

    private enum Gate { case browsing, needsFullAccess, needsConsent }
    private enum Tab: Int { case recents, gifs, stickers }

    private let searchChrome = UIControl()
    private let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let searchLabel = UILabel()
    private let searchCaret = UIView()
    private let searchClearButton = UIButton(type: .system)
    private let searchLanguageButton = UIButton(type: .system)
    private let markView = UIImageView()
    private let layout = MediaGridLayout()
    private let collectionView: UICollectionView
    private let bar = UIView()
    private let keyboardButton = UIButton(type: .system)
    private let backspaceButton = UIButton(type: .system)
    private let tabStack = UIStackView()
    private var tabButtons: [Tab: UIButton] = [:]
    private let stateView = MediaStateView()
    private let toast = MediaToastView()
    private var barHeightConstraint: NSLayoutConstraint?
    private var markWidthConstraint: NSLayoutConstraint?

    private var environment = MediaEnvironment.unavailable
    private var model: MediaBrowserModel?
    private var cache = MediaMemoryCache()
    private var client: KlipyClient?
    private var gate = Gate.browsing
    private var isSearchActive = false
    private var searchQuery = ""
    private var searchLanguage = EmojiSearchLanguage.english
    private var copyTask: Task<Void, Never>?
    private var copyingSlug: String?
    private var lastKind = MediaKind.gifs
    private var isOpen = false
    private var appliedStyle = UIUserInterfaceStyle.unspecified
    /// What the collection view was last told it holds, for incremental paging updates.
    private var shownItems = 0
    private var shownStatus = false

    override init(frame: CGRect) {
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Lifecycle driven by the keyboard controller

    /// Shows the panel's first screen. Nothing is requested unless the user has
    /// turned the feature on and Full Access is granted.
    func open(environment: MediaEnvironment) {
        self.environment = environment
        isOpen = true
        isSearchActive = false
        searchQuery = ""
        applyThemeIfAppearanceChanged()
        refreshGate()
    }

    /// Cancels every request and animation and frees all media. Called when the
    /// panel is hidden, the keyboard goes away, or the system asks for memory.
    func close() {
        isOpen = false
        copyTask?.cancel()
        copyTask = nil
        copyingSlug = nil
        model?.reset()
        model = nil
        client = nil
        cache.removeAll()
        MediaAnimationClock.shared.stop()
        toast.hide(animated: false)
        isSearchActive = false
        searchQuery = ""
        shownItems = 0
        shownStatus = false
        layout.aspectRatios = []
        layout.showsTrailingStatus = false
        collectionView.reloadData()
        applyState()
    }

    /// Drops cached thumbnails and stops animation, keeping what is on screen.
    func handleMemoryPressure() {
        cache.removeAll()
        KlipyMark.purge()
        MediaAnimationClock.shared.stop()
    }

    /// `keepingQuery` leaves a finished search on screen after the keys are put
    /// away, so its results fill the whole grid.
    func setSearchActive(_ active: Bool, keepingQuery: Bool = false) {
        let clears = !active && !keepingQuery && !searchQuery.isEmpty
        guard isSearchActive != active || clears else { return }
        isSearchActive = active
        if clears {
            searchQuery = ""
            model?.setQuery("")
        }
        applyState()
    }

    func setSearchQuery(_ query: String, language: EmojiSearchLanguage) {
        searchQuery = query
        if language != searchLanguage {
            searchLanguage = language
            searchLanguageButton.setTitle(language.shortLabel, for: .normal)
        }
        model?.setQuery(query)
        updateSearchChrome()
    }

    /// Search is only offered once results can actually be shown.
    var canSearch: Bool { gate == .browsing && model != nil }

    // MARK: - Construction

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false
        // Not quite clear: a keyboard extension never receives touches that land
        // on fully transparent pixels, and a sticker tile is mostly transparent.
        backgroundColor = UIColor.white.withAlphaComponent(0.004)
        isHidden = true

        searchChrome.layer.cornerCurve = .continuous
        searchChrome.layer.cornerRadius = Metrics.searchCornerRadius
        searchChrome.addTarget(self, action: #selector(handleSearchTap), for: .touchUpInside)
        searchChrome.isAccessibilityElement = true
        searchChrome.accessibilityLabel = "Search KLIPY"
        searchChrome.accessibilityTraits = .searchField

        searchIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        searchIcon.contentMode = .center
        // KLIPY requires this exact placeholder.
        searchLabel.text = "Search KLIPY"
        searchLabel.font = .systemFont(ofSize: 22, weight: .regular)
        searchLabel.lineBreakMode = .byTruncatingHead
        searchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchCaret.layer.cornerRadius = 1

        searchClearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        searchClearButton.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 18, weight: .regular), forImageIn: .normal)
        searchClearButton.accessibilityLabel = "Clear search"
        searchClearButton.addTarget(self, action: #selector(handleClearTap), for: .touchUpInside)

        searchLanguageButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        searchLanguageButton.setTitle(searchLanguage.shortLabel, for: .normal)
        searchLanguageButton.layer.cornerRadius = 11
        searchLanguageButton.layer.cornerCurve = .continuous
        searchLanguageButton.accessibilityLabel = "Search language"
        searchLanguageButton.addTarget(self, action: #selector(handleLanguageTap), for: .touchUpInside)

        markView.contentMode = .scaleAspectFit
        markView.isAccessibilityElement = true
        markView.accessibilityLabel = "Powered by KLIPY"
        markView.accessibilityTraits = .image

        let textStack = UIStackView(arrangedSubviews: [searchLabel, searchCaret])
        textStack.axis = .horizontal
        textStack.alignment = .center
        textStack.spacing = 2
        textStack.isUserInteractionEnabled = false

        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceHorizontal = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        // A tile loads when it is about to be seen, not earlier.
        collectionView.isPrefetchingEnabled = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(MediaCell.self, forCellWithReuseIdentifier: MediaCell.reuseIdentifier)
        collectionView.register(MediaStatusCell.self, forCellWithReuseIdentifier: MediaStatusCell.reuseIdentifier)

        keyboardButton.setTitle("ABC", for: .normal)
        keyboardButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .regular)
        keyboardButton.accessibilityLabel = "Keyboard"
        keyboardButton.addTarget(self, action: #selector(handleKeyboardTap), for: .touchUpInside)

        backspaceButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        backspaceButton.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 20, weight: .regular), forImageIn: .normal)
        backspaceButton.accessibilityLabel = "Delete"
        backspaceButton.addTarget(self, action: #selector(handleBackspaceDown), for: [.touchDown, .touchDragEnter])
        backspaceButton.addTarget(self, action: #selector(handleBackspaceUp),
                                  for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])

        tabStack.axis = .horizontal
        tabStack.spacing = 4
        tabStack.alignment = .center
        for tab in [Tab.recents, .gifs, .stickers] {
            let button = UIButton(type: .system)
            button.tag = tab.rawValue
            switch tab {
            case .recents:
                button.setImage(UIImage(systemName: "clock"), for: .normal)
                button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 18, weight: .regular), forImageIn: .normal)
                button.accessibilityLabel = "Recently copied"
            case .gifs:
                button.setTitle("GIFs", for: .normal)
            case .stickers:
                button.setTitle("Stickers", for: .normal)
            }
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            button.layer.cornerRadius = 16
            button.layer.cornerCurve = .continuous
            button.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: tab == .recents ? 40 : 58).isActive = true
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = .systemFont(ofSize: 15, weight: .medium)
                return outgoing
            }
            button.configuration = configuration
            tabButtons[tab] = button
            tabStack.addArrangedSubview(button)
        }

        stateView.onPrimary = { [weak self] in self?.handleStatePrimary() }
        stateView.onSecondary = { [weak self] in self?.handleKeyboardTap() }

        for view in [searchChrome, collectionView, stateView, bar, toast] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [searchIcon, textStack, searchLanguageButton, searchClearButton, markView] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            searchChrome.addSubview(view)
        }
        for view in [keyboardButton, tabStack, backspaceButton] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }

        let barHeight = bar.heightAnchor.constraint(equalToConstant: Metrics.barHeight)
        let markWidth = markView.widthAnchor.constraint(equalToConstant: Metrics.markHeight * KlipyMark.aspectRatio)
        barHeightConstraint = barHeight
        markWidthConstraint = markWidth
        let tabCenter = tabStack.centerXAnchor.constraint(equalTo: bar.centerXAnchor)
        tabCenter.priority = .defaultHigh

        NSLayoutConstraint.activate([
            searchChrome.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.searchHorizontalInset),
            searchChrome.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.searchHorizontalInset),
            searchChrome.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.searchTop),
            searchChrome.heightAnchor.constraint(equalToConstant: Metrics.searchHeight),

            searchIcon.leadingAnchor.constraint(equalTo: searchChrome.leadingAnchor, constant: 16),
            searchIcon.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 22),

            textStack.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: searchLanguageButton.leadingAnchor, constant: -6),
            textStack.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchCaret.widthAnchor.constraint(equalToConstant: 2),
            searchCaret.heightAnchor.constraint(equalToConstant: 24),

            searchLanguageButton.trailingAnchor.constraint(equalTo: searchClearButton.leadingAnchor, constant: -6),
            searchLanguageButton.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchLanguageButton.heightAnchor.constraint(equalToConstant: 22),
            searchLanguageButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),

            searchClearButton.trailingAnchor.constraint(equalTo: markView.leadingAnchor, constant: -8),
            searchClearButton.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchClearButton.widthAnchor.constraint(equalToConstant: 22),
            searchClearButton.heightAnchor.constraint(equalToConstant: 22),

            markView.trailingAnchor.constraint(equalTo: searchChrome.trailingAnchor, constant: -16),
            markView.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            markView.heightAnchor.constraint(equalToConstant: Metrics.markHeight),
            markWidth,

            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: searchChrome.bottomAnchor, constant: Metrics.collectionTopSpacing),
            collectionView.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -Metrics.collectionBottomSpacing),

            stateView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stateView.topAnchor.constraint(equalTo: collectionView.topAnchor),
            stateView.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor),

            toast.centerXAnchor.constraint(equalTo: centerXAnchor),
            toast.topAnchor.constraint(equalTo: collectionView.topAnchor, constant: 8),
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            toast.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
            barHeight,

            keyboardButton.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
            keyboardButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            keyboardButton.widthAnchor.constraint(equalToConstant: 56),
            keyboardButton.heightAnchor.constraint(equalTo: bar.heightAnchor),

            backspaceButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -4),
            backspaceButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            backspaceButton.widthAnchor.constraint(equalToConstant: 56),
            backspaceButton.heightAnchor.constraint(equalTo: bar.heightAnchor),

            tabCenter,
            tabStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            tabStack.leadingAnchor.constraint(greaterThanOrEqualTo: keyboardButton.trailingAnchor, constant: 2),
            tabStack.trailingAnchor.constraint(lessThanOrEqualTo: backspaceButton.leadingAnchor, constant: -2)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (view: MediaPanelView, _) in
            view.applyTheme()
            view.collectionView.reloadData()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged),
                                               name: UIAccessibility.videoAutoplayStatusDidChangeNotification, object: nil)
        applyTheme()
        applyState()
    }

    // MARK: - State

    private func refreshGate() {
        if !environment.hasFullAccess() {
            gate = .needsFullAccess
        } else if !environment.isEnabled() {
            gate = .needsConsent
        } else {
            gate = .browsing
        }
        if gate == .browsing, model == nil { startBrowsing() }
        applyState()
    }

    private func startBrowsing() {
        guard let client = environment.makeClient() else {
            gate = .browsing
            stateView.show(.message(icon: "exclamationmark.triangle", title: MediaFailure.unauthorized.message,
                                    detail: nil, primary: nil, secondary: nil))
            return
        }
        self.client = client
        let recents = environment.recents
        let model = MediaBrowserModel(browse: { kind, query, page in
            try await client.browse(kind: kind, query: query, page: page)
        }, recents: { recents.load($0) })
        model.onChange = { [weak self] change in self?.modelDidChange(change) }
        self.model = model
        model.open(kind: lastKind)
    }

    private func modelDidChange(_ change: MediaBrowserModel.Change) {
        guard let model else { return }
        let items = model.phase == .loaded ? model.items.count : 0
        let status = model.phase == .loaded && (model.isLoadingMore || model.pagingFailure != nil)
        if change == .replaced || collectionView.isHidden || model.phase != .loaded || items < shownItems {
            layout.aspectRatios = aspectRatios()
            layout.showsTrailingStatus = status
            collectionView.reloadData()
            collectionView.setContentOffset(.zero, animated: false)
        } else {
            // Paging: tiles already on screen are left alone and keep playing.
            let oldItems = shownItems, oldStatus = shownStatus
            UIView.performWithoutAnimation {
                collectionView.performBatchUpdates {
                    layout.aspectRatios = aspectRatios()
                    layout.showsTrailingStatus = status
                    if oldStatus { collectionView.deleteItems(at: [IndexPath(item: oldItems, section: 0)]) }
                    var inserted = (oldItems..<items).map { IndexPath(item: $0, section: 0) }
                    if status { inserted.append(IndexPath(item: items, section: 0)) }
                    collectionView.insertItems(at: inserted)
                }
            }
        }
        shownItems = items
        shownStatus = status
        applyState()
        updateAnimations()
    }

    private func aspectRatios() -> [CGFloat] {
        guard let model else { return [] }
        if model.phase == .loading {
            let pattern: [CGFloat] = model.kind == .stickers ? [1] : [1.33, 1, 1.6, 0.8, 1.2, 1.5, 1, 1.33]
            return (0..<Metrics.placeholderCount).map { pattern[$0 % pattern.count] }
        }
        return model.items.map { model.kind == .stickers ? 1 : CGFloat($0.aspectRatio) }
    }

    private func applyState() {
        let browsing = gate == .browsing
        bar.isHidden = isSearchActive
        barHeightConstraint?.constant = isSearchActive ? 0 : Metrics.barHeight
        layout.targetRowHeight = isSearchActive ? Metrics.searchRowHeight : 80
        searchChrome.isEnabled = browsing && model != nil
        searchChrome.alpha = searchChrome.isEnabled ? 1 : 0.5
        for (tab, button) in tabButtons {
            button.isEnabled = browsing && model != nil
            let selected = browsing && tab == currentTab
            button.backgroundColor = selected
                ? KeyboardTheme.emojiCategorySelectedBackgroundColor(for: traitCollection) : .clear
            button.tintColor = KeyboardTheme.emojiCategoryTintColor(selected: selected, traitCollection: traitCollection)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        updateSearchChrome()

        switch gate {
        case .needsFullAccess:
            collectionView.isHidden = true
            stateView.show(.message(
                icon: "lock",
                title: "Full Access is off",
                detail: "GIFs and stickers need the internet and the clipboard. In Settings, open General, Keyboard, Keyboards, Obadh, then turn on Allow Full Access.",
                primary: nil, secondary: nil))
        case .needsConsent:
            collectionView.isHidden = true
            stateView.show(.message(
                icon: nil,
                title: "Search GIFs and stickers online?",
                detail: "Results come from KLIPY. Your search words and a random ID for this keyboard are sent to KLIPY. Nothing else you type is sent.",
                primary: "Turn On", secondary: "Not Now"))
        case .browsing:
            guard let model else {
                collectionView.isHidden = true
                return
            }
            switch model.phase {
            case .idle, .loading, .loaded:
                collectionView.isHidden = false
                stateView.show(.hidden)
            case .empty:
                collectionView.isHidden = true
                let recents = model.source == .recents
                stateView.show(.message(
                    icon: recents ? "clock" : "magnifyingglass",
                    title: recents ? "Nothing copied yet" : "No results",
                    detail: recents ? "\(model.kind.title) you copy will show up here." : "Try a different search.",
                    primary: nil, secondary: nil))
            case let .failed(failure):
                collectionView.isHidden = true
                stateView.show(.message(
                    icon: failure == .offline ? "wifi.slash" : "exclamationmark.triangle",
                    title: failure.message, detail: nil,
                    primary: failure.canRetry ? "Try Again" : nil, secondary: nil))
            }
        }
    }

    private var currentTab: Tab {
        guard let model else { return lastKind == .gifs ? .gifs : .stickers }
        if model.source == .recents { return .recents }
        return model.kind == .gifs ? .gifs : .stickers
    }

    private func updateSearchChrome() {
        let typed = !searchQuery.isEmpty
        searchLabel.text = typed ? searchQuery : "Search KLIPY"
        searchLabel.textColor = typed ? KeyboardTheme.textColor(for: traitCollection)
            : KeyboardTheme.emojiPlaceholderColor(for: traitCollection)
        searchChrome.accessibilityValue = typed ? searchQuery : nil
        searchClearButton.isHidden = !typed
        searchLanguageButton.isHidden = !isSearchActive
        searchCaret.isHidden = !isSearchActive
        if isSearchActive {
            guard searchCaret.layer.animation(forKey: "blink") == nil else { return }
            let blink = CABasicAnimation(keyPath: "opacity")
            blink.fromValue = 1
            blink.toValue = 0
            blink.duration = 0.55
            blink.autoreverses = true
            blink.repeatCount = .infinity
            blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            searchCaret.layer.add(blink, forKey: "blink")
        } else {
            searchCaret.layer.removeAllAnimations()
        }
    }

    private func applyTheme() {
        let dark = traitCollection.userInterfaceStyle == .dark
        appliedStyle = traitCollection.userInterfaceStyle
        searchChrome.backgroundColor = KeyboardTheme.emojiSearchBackgroundColor(for: traitCollection)
        searchIcon.tintColor = KeyboardTheme.emojiPlaceholderColor(for: traitCollection)
        searchCaret.backgroundColor = KeyboardTheme.textColor(for: traitCollection)
        searchClearButton.tintColor = KeyboardTheme.emojiPlaceholderColor(for: traitCollection)
        searchLanguageButton.setTitleColor(KeyboardTheme.textColor(for: traitCollection), for: .normal)
        searchLanguageButton.backgroundColor = KeyboardTheme.emojiCategorySelectedBackgroundColor(for: traitCollection)
        let inactive = KeyboardTheme.emojiCategoryTintColor(selected: false, traitCollection: traitCollection)
        keyboardButton.setTitleColor(inactive, for: .normal)
        backspaceButton.tintColor = inactive
        // The official mark, light or dark variant by contrast. Never redrawn or tinted.
        markView.image = KlipyMark.image(dark: dark, height: Metrics.markHeight,
                                         scale: max(1, traitCollection.displayScale),
                                         bundle: Bundle(for: MediaPanelView.self))
        markView.alpha = dark ? 0.9 : 0.8
        stateView.applyTheme(traitCollection)
        toast.applyTheme(traitCollection)
        applyState()
    }

    // MARK: - Animation budget

    /// Only tiles on screen animate, at most a fixed number, and none when the
    /// user has asked for reduced motion or turned off auto-play.
    private func updateAnimations() {
        // Short of memory, the grid falls back to stills rather than risk the process.
        let headroom = Self.availableMemory()
        let hasMemory = headroom.map { $0 >= MediaSafety.animationHeadroomBytes } ?? true
        let allowed = isOpen && !isHidden && window != nil && hasMemory && !environment.reduceMotion()
        let cells = collectionView.visibleCells.compactMap { $0 as? MediaCell }
            .sorted { $0.frame.minX < $1.frame.minX }
        let visible = collectionView.bounds
        var budget = allowed ? Metrics.maxAnimatingCells : 0
        for cell in cells {
            guard let player = cell.player else { continue }
            if budget > 0, cell.frame.intersects(visible) {
                player.start()
                budget -= 1
            } else {
                player.stop()
            }
        }
    }

    /// What the process may still allocate before the system ends it. The
    /// simulator reports nothing, which is treated as "unknown".
    private nonisolated static func availableMemory() -> Int? {
        let available = os_proc_available_memory()
        return available > 0 ? available : nil
    }

    /// The panel is created the first time it is opened and is reused after
    /// that, so it can be shown again under a different appearance than the one
    /// it last drew. Its colors are checked against the current appearance
    /// whenever it is opened or laid out, not only when a trait change arrives.
    private func applyThemeIfAppearanceChanged() {
        guard appliedStyle != traitCollection.userInterfaceStyle else { return }
        applyTheme()
        collectionView.reloadData()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyThemeIfAppearanceChanged()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyThemeIfAppearanceChanged()
        if window == nil { MediaAnimationClock.shared.stop() } else { updateAnimations() }
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateAnimations() } }
    }

    @objc private func motionPreferenceChanged() { updateAnimations() }

    // MARK: - Actions

    @objc private func handleSearchTap() {
        guard !isSearchActive, canSearch else { return }
        delegate?.mediaPanelViewDidRequestSearch(self)
    }

    @objc private func handleClearTap() { delegate?.mediaPanelViewDidRequestClearSearch(self) }
    @objc private func handleLanguageTap() { delegate?.mediaPanelViewDidToggleSearchLanguage(self) }
    @objc private func handleKeyboardTap() { delegate?.mediaPanelViewDidRequestKeyboard(self) }
    @objc private func handleBackspaceDown() { delegate?.mediaPanelViewDidBeginBackspace(self) }
    @objc private func handleBackspaceUp() { delegate?.mediaPanelViewDidEndBackspace(self) }

    @objc private func handleTabTap(_ sender: UIButton) {
        guard let tab = Tab(rawValue: sender.tag), let model else { return }
        delegate?.mediaPanelView(self, feedbackForSuccess: false)
        switch tab {
        case .recents:
            // Recents are not search results: a finished search does not stay in the field.
            if !searchQuery.isEmpty {
                searchQuery = ""
                delegate?.mediaPanelViewDidDiscardSearch(self)
            }
            model.source == .recents ? model.showTrending() : model.showRecents()
        case .gifs, .stickers:
            let kind: MediaKind = tab == .gifs ? .gifs : .stickers
            lastKind = kind
            if model.kind == kind {
                if model.source == .recents { model.showTrending() }
            } else {
                model.select(kind: kind)
                if model.source == .recents { model.showTrending() }
            }
        }
        applyState()
    }

    private func handleStatePrimary() {
        delegate?.mediaPanelView(self, feedbackForSuccess: false)
        switch gate {
        case .needsConsent:
            environment.enable()
            refreshGate()
        case .browsing:
            model?.retry()
        case .needsFullAccess:
            break
        }
    }

    private func copy(_ item: MediaItem, from cell: MediaCell?) {
        guard let client, let model, environment.hasFullAccess() else {
            refreshGate()
            return
        }
        copyTask?.cancel()
        if let previous = copyingSlug, previous != item.slug {
            visibleCell(for: previous)?.setCopying(false)
        }
        copyingSlug = item.slug
        cell?.setCopying(true)
        let recents = environment.recents
        var pipeline = MediaCopyPipeline(client: client, pasteboard: environment.pasteboard) { item, kind in
            recents.record(item, kind: kind)
        }
        pipeline.availableMemory = { Self.availableMemory() }
        let kind = model.kind, query = model.activeQuery
        copyTask = Task { [weak self] in
            var failure: MediaFailure?
            do {
                try await pipeline.copy(item, kind: kind, query: query)
            } catch let error as MediaFailure {
                failure = error
            } catch {
                failure = Task.isCancelled ? .cancelled : .offline
            }
            guard let self, self.copyingSlug == item.slug else { return }
            self.copyingSlug = nil
            let cell = self.visibleCell(for: item.slug)
            if let failure {
                cell?.setCopying(false)
                guard failure != .cancelled else { return }
                self.toast.show(failure.message, symbol: "exclamationmark.circle.fill", in: self)
            } else {
                let motion = !UIAccessibility.isReduceMotionEnabled
                cell?.flashCopied(animated: motion)
                self.delegate?.mediaPanelView(self, feedbackForSuccess: true)
                // The credit KLIPY supplied is shown with the confirmation.
                let credit = item.attribution.isEmpty ? "" : "\nBy \(item.attribution)"
                self.toast.show("Copied. Tap the message box, then Paste." + credit,
                                symbol: "checkmark.circle.fill", in: self)
            }
        }
    }

    private func visibleCell(for slug: String) -> MediaCell? {
        collectionView.visibleCells.compactMap { $0 as? MediaCell }.first { $0.slug == slug }
    }

    #if DEBUG
    func debugDescribeItem(_ index: Int) -> String {
        guard let model, model.items.indices.contains(index) else { return "none" }
        let item = model.items[index]
        let files = item.files.map { "\($0.format.rawValue) \($0.width)x\($0.height) \($0.bytes / 1024)KB" }.joined(separator: ", ")
        let copy = MediaSafety.copyRendition(from: item.files).map { "\($0.width)x\($0.height) \($0.bytes / 1024)KB" } ?? "none"
        return "preview=\(item.preview.format.rawValue) \(item.preview.width)x\(item.preview.height) \(item.preview.bytes / 1024)KB copy=\(copy) credit=\(item.attribution.count)ch blur=\(item.blurPreview?.count ?? 0)B files=[\(files)]"
    }

    /// Panel state for the DEBUG-only control channel. Never compiled into Release.
    var debugStateSummary: String {
        let phase = model.map { "\($0.phase)" } ?? "none"
        return "gate=\(gate) kind=\(model?.kind.rawValue ?? "-") source=\(model.map { "\($0.source)" } ?? "-")"
            + " phase=\(phase) items=\(model?.items.count ?? 0) search=\(isSearchActive) query=\(searchQuery.count)ch"
            + " rows=\(layout.rowCount) rowHeight=\(Int(layout.rowHeight)) offset=\(Int(collectionView.contentOffset.x))"
            + "/\(Int(collectionView.contentSize.width)) visible=\(collectionView.visibleCells.count)"
            + " animating=\(MediaAnimationClock.shared.activeCount) cache=\(cache.count)/\(cache.totalBytes / 1024)KB"
            + " toast=\(toast.isShowing)"
    }

    func debugScroll(toFraction fraction: CGFloat, animated: Bool) {
        let maxOffset = max(0, collectionView.contentSize.width - collectionView.bounds.width)
        collectionView.setContentOffset(CGPoint(x: maxOffset * min(1, max(0, fraction)), y: 0), animated: animated)
    }

    func debugSelectTab(_ name: String) {
        let tab: Tab = name == "recents" ? .recents : name == "stickers" ? .stickers : .gifs
        if let button = tabButtons[tab] { handleTabTap(button) }
    }

    func debugCopy(index: Int) {
        guard let model, model.items.indices.contains(index) else { return }
        copy(model.items[index], from: collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? MediaCell)
    }

    func debugAcceptConsent() { if gate == .needsConsent { handleStatePrimary() } }
    #endif
}

extension MediaPanelView: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guard gate == .browsing, let model else { return 0 }
        if model.phase == .loading { return Metrics.placeholderCount }
        return model.items.count + (layout.showsTrailingStatus ? 1 : 0)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let model else { return UICollectionViewCell() }
        if model.phase != .loading, indexPath.item >= model.items.count {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MediaStatusCell.reuseIdentifier, for: indexPath)
            (cell as? MediaStatusCell)?.configure(failed: model.pagingFailure != nil, traitCollection: traitCollection)
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MediaCell.reuseIdentifier, for: indexPath)
        guard let cell = cell as? MediaCell else { return cell }
        guard model.phase != .loading, model.items.indices.contains(indexPath.item) else {
            cell.configurePlaceholder(traitCollection: traitCollection, pulses: !UIAccessibility.isReduceMotionEnabled)
            return cell
        }
        let item = model.items[indexPath.item]
        // The chosen preview, then one fallback if it cannot be used.
        let cache = cache, client = client
        let candidates = Array(MediaSafety.previewCandidates(from: item.files).prefix(2))
        cell.configure(item: item, kind: model.kind, traitCollection: traitCollection) {
            guard let client else { throw MediaFailure.unauthorized }
            var failure: Error = MediaFailure.invalid
            for file in candidates {
                if let cached = cache.data(for: file.url) { return cached }
                do {
                    let data = try await client.media(file, thumbnail: true)
                    cache.insert(data, for: file.url)
                    return data
                } catch {
                    #if DEBUG
                    await MediaDebugLog.thumbnailFailed(item: item, file: file, error: error, client: client)
                    #endif
                    failure = error
                    // Only a bad file is worth a second try; offline is offline.
                    guard (error as? MediaFailure) == .invalid || (error as? MediaFailure) == .tooLarge else { break }
                }
            }
            throw failure
        }
        cell.onReady = { [weak self] in self?.updateAnimations() }
        if copyingSlug == item.slug { cell.setCopying(true) }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        // Off screen means no download, no decoder and no frame held.
        (cell as? MediaCell)?.reset()
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // A tile is a button, not a selection: VoiceOver must not keep calling it "selected".
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let model, model.phase != .loading else { return }
        if indexPath.item >= model.items.count {
            if model.pagingFailure != nil { model.retry() }
            return
        }
        copy(model.items[indexPath.item], from: collectionView.cellForItem(at: indexPath) as? MediaCell)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateAnimations()
        guard let model, model.canLoadMore, model.pagingFailure == nil else { return }
        let remaining = scrollView.contentSize.width - scrollView.contentOffset.x - scrollView.bounds.width
        if remaining < scrollView.bounds.width * 1.5 { model.loadMore() }
    }
}

#if DEBUG
import OSLog

/// DEBUG-only diagnosis of a thumbnail that could not be shown. Logs sizes and
/// the container header, never a URL: request URLs can carry the app key.
enum MediaDebugLog {
    private static let log = Logger(subsystem: "org.unmukto.obadh.keyboard", category: "media")

    static func thumbnailFailed(item: MediaItem, file: MediaFile, error: Error, client: KlipyClient) async {
        // Scrolling a tile away cancels its load; that is not a failure.
        if (error as? MediaFailure) == .cancelled || error is CancellationError { return }
        var detail = "error=\(error)"
        if let failure = error as? MediaFailure, failure == .invalid,
           let request = KlipyAPI.mediaRequest(for: file, version: client.version),
           let raw = try? await client.transport.send(request, maxBytes: MediaSafety.maxMediaBytes) {
            let bytes = [UInt8](raw.data.prefix(16))
            let header = String(decoding: bytes.prefix(6), as: UTF8.self).filter { $0.isASCII && $0.isLetter || $0.isNumber }
            var actual = ""
            if bytes.count >= 10, header.hasPrefix("GIF") {
                actual = " actual=\(Int(bytes[6]) | Int(bytes[7]) << 8)x\(Int(bytes[8]) | Int(bytes[9]) << 8)"
            }
            let frames = CGImageSourceCreateWithData(raw.data as CFData, nil).map { CGImageSourceGetCount($0) } ?? -1
            detail += " status=\(raw.status) got=\(raw.data.count)B header=\(header)\(actual) frames=\(frames) lastByte=\(raw.data.last.map { String($0, radix: 16) } ?? "-")"
        }
        log.notice("OBADH-MEDIA thumbnail failed: slug=\(item.slug.prefix(40), privacy: .public) declared=\(file.format.rawValue, privacy: .public) \(file.width)x\(file.height) \(file.bytes)B \(detail, privacy: .public)")
    }
}
#endif
