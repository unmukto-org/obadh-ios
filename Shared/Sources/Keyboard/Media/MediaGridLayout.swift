import UIKit

/// A horizontally scrolling grid of fixed-height rows. Each tile keeps its
/// artwork's aspect ratio and goes into whichever row is currently shortest, so
/// the rows stay even and items stay close to the order KLIPY returned.
/// It scrolls the same way the emoji panel does.
final class MediaGridLayout: UICollectionViewLayout {
    var aspectRatios: [CGFloat] = [] { didSet { invalidateLayout() } }
    /// Height a row aims for; the real height divides the space evenly.
    var targetRowHeight: CGFloat = 96 { didSet { invalidateLayout() } }
    /// A trailing tile for the paging spinner or retry button.
    var showsTrailingStatus = false { didSet { invalidateLayout() } }
    var spacing: CGFloat = 6
    var inset = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)

    private(set) var rowHeight: CGFloat = 0
    private(set) var rowCount = 1
    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var contentWidth: CGFloat = 0

    static let statusWidth: CGFloat = 64

    override func prepare() {
        guard let collectionView else { return }
        let height = collectionView.bounds.height - inset.top - inset.bottom
        guard height > 8 else {
            attributes = []
            contentWidth = 0
            return
        }
        rowCount = max(1, Int((height + spacing) / (targetRowHeight + spacing)))
        rowHeight = floor((height - CGFloat(rowCount - 1) * spacing) / CGFloat(rowCount))
        var edges = [CGFloat](repeating: inset.left, count: rowCount)
        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(aspectRatios.count + 1)
        for (index, ratio) in aspectRatios.enumerated() {
            let row = edges.indices.min { edges[$0] < edges[$1] } ?? 0
            let width = max(rowHeight * 0.5, floor(rowHeight * ratio))
            let item = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            item.frame = CGRect(x: edges[row], y: inset.top + CGFloat(row) * (rowHeight + spacing),
                                width: width, height: rowHeight)
            edges[row] += width + spacing
            result.append(item)
        }
        var end = (edges.max() ?? inset.left) - (aspectRatios.isEmpty ? 0 : spacing)
        if showsTrailingStatus {
            let status = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: aspectRatios.count, section: 0))
            status.frame = CGRect(x: end + (aspectRatios.isEmpty ? 0 : spacing), y: inset.top,
                                  width: Self.statusWidth, height: height)
            end = status.frame.maxX
            result.append(status)
        }
        attributes = result
        contentWidth = end + inset.right
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth, height: collectionView?.bounds.height ?? 0)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        attributes.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }
}
