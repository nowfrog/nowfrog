import UIKit

/// Full-size pages side by side, computed arithmetically.
final class PhotoPagerLayout: UICollectionViewLayout {
    private var count = 0
    private var size: CGSize = .zero

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        size = cv.bounds.size
        count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: CGFloat(count) * size.width, height: size.height)
    }

    private func attributes(_ i: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
        a.frame = CGRect(x: CGFloat(i) * size.width, y: 0, width: size.width, height: size.height)
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0, size.width > 0 else { return [] }
        let first = max(0, Int(floor(rect.minX / size.width)))
        let last = min(count - 1, Int(floor(max(rect.maxX - 0.5, 0) / size.width)))
        guard first <= last else { return [] }
        return (first...last).map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != size
    }

    /// A new page size (the screen turned), staying on `page`. The offset moves before the cells are laid out: at the
    /// old offset another page would be on screen for a moment, and the one showing would go, stopping its video.
    func resize(_ cv: UICollectionView, to frame: CGRect, page: Int) {
        let offset = CGPoint(x: CGFloat(page) * frame.width, y: 0)
        cv.frame = frame
        cv.contentOffset = offset
        invalidateLayout()
        cv.layoutIfNeeded()
        if cv.contentOffset != offset { cv.contentOffset = offset }
    }
}
