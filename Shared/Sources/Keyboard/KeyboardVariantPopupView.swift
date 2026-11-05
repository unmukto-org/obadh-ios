import UIKit

/// The long-press popup: a row of Bangla choices above the pressed key, drawn
/// like the key preview (same fill, shadow and corner radius). Behaviour follows
/// UIKitCore 26.5: the first choice sits over the key and starts selected on
/// iPhone (nothing starts selected on a docked iPad), the
/// row grows toward the side with room, the finger selects the nearest choice
/// within 80 pt, and the selected choice is filled in system blue with white text.
final class KeyboardVariantPopupView: UIView {
    /// Native's selection reach (point-to-cell distance).
    static let selectionReach: CGFloat = 80
    private static let padding: CGFloat = 4
    private static let fontSize: CGFloat = 22

    private let backgroundLayer = CAShapeLayer()
    private var cellLabels: [UILabel] = []
    private var cellFrames: [CGRect] = []
    private var textColor: UIColor = .label
    private var cornerRadius: CGFloat = 8

    private(set) var choices: [LongPressChoice] = []
    private(set) var selectedIndex: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.masksToBounds = false
        layer.insertSublayer(backgroundLayer, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Lays the choices out above `keyFrame` (in `container` coordinates),
    /// selecting the first when `preselectsFirst`.
    func present(
        choices: [LongPressChoice],
        preselectsFirst: Bool = true,
        above keyFrame: CGRect,
        in container: CGRect,
        metrics: KeyboardMetrics,
        traitCollection: UITraitCollection,
        themePalette: KeyboardThemePalette?
    ) {
        self.choices = choices
        cornerRadius = metrics.keyPreviewCornerRadius
        textColor = themePalette?.ink.uiColor ?? KeyboardTheme.textColor(for: traitCollection)
        backgroundLayer.fillColor = (themePalette?.opaqueKey.uiColor
            ?? KeyboardTheme.keyPreviewColor(for: traitCollection)).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = metrics.keyPreviewShadowOpacity
        layer.shadowRadius = metrics.keyPreviewShadowRadius
        layer.shadowOffset = metrics.keyPreviewShadowOffset

        let cellWidth = keyFrame.width
        let cellHeight = max(0, metrics.keyPreviewHeight - metrics.keyPreviewStemHeight - Self.padding * 2)
        let width = CGFloat(choices.count) * cellWidth + Self.padding * 2
        let height = cellHeight + Self.padding * 2
        // Grow toward the side with room, keeping the first choice over the key.
        let growsLeft = keyFrame.midX > container.midX
            && keyFrame.maxX + Self.padding - width >= container.minX
        var x = growsLeft ? keyFrame.maxX + Self.padding - width : keyFrame.minX - Self.padding
        x = min(max(container.minX, x), container.maxX - width)
        let y = max(container.minY, keyFrame.minY - height)
        frame = CGRect(x: x, y: y, width: width, height: height)

        cellLabels.forEach { $0.removeFromSuperview() }
        cellLabels = []
        cellFrames = choices.indices.map { index in
            let slot = growsLeft ? choices.count - 1 - index : index
            return CGRect(x: Self.padding + CGFloat(slot) * cellWidth, y: Self.padding, width: cellWidth, height: cellHeight)
        }
        for (index, choice) in choices.enumerated() {
            let label = UILabel()
            label.text = choice.character
            label.font = .systemFont(ofSize: Self.fontSize, weight: .regular)
            label.textAlignment = .center
            label.frame = cellFrames[index]
            label.layer.cornerRadius = cornerRadius
            label.layer.masksToBounds = true
            addSubview(label)
            cellLabels.append(label)
        }
        backgroundLayer.frame = bounds
        backgroundLayer.path = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
        isHidden = false
        select(preselectsFirst && !choices.isEmpty ? 0 : nil)
    }

    /// Selects the choice nearest `point` (in this view's coordinates) within
    /// reach, or none. Returns whether the selection changed.
    @discardableResult
    func track(_ point: CGPoint) -> Bool {
        let nearest = cellFrames.indices.min { distance(point, $0) < distance(point, $1) }
        let next = nearest.flatMap { distance(point, $0) <= Self.selectionReach ? $0 : nil }
        guard next != selectedIndex else { return false }
        select(next)
        return true
    }

    var selectedChoice: LongPressChoice? { selectedIndex.map { choices[$0] } }

    func dismiss() {
        isHidden = true
        choices = []
        selectedIndex = nil
    }

    private func select(_ index: Int?) {
        selectedIndex = index
        for (offset, label) in cellLabels.enumerated() {
            let selected = offset == index
            label.backgroundColor = selected ? .systemBlue : .clear
            label.textColor = selected ? .white : textColor
        }
    }

    private func distance(_ point: CGPoint, _ index: Int) -> CGFloat {
        let rect = cellFrames[index]
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
