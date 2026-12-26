import Photos
import SwiftUI

/// Small pictures of everything in the large view, to get around quickly. UIKit reuses its cells,
/// so the number of photos doesn't matter.
struct FilmStrip: UIViewRepresentable {
    static let height: CGFloat = 48

    let ids: [String]
    let index: Int
    let item: (String) -> Item?
    let isDimmed: (String) -> Bool
    let onPick: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 36, height: Self.height)
        layout.minimumLineSpacing = 3
        let view = Strip(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsHorizontalScrollIndicator = false
        view.register(Cell.self, forCellWithReuseIdentifier: "cell")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "filmStrip"
        view.onLayout = { [weak view, weak coordinator = context.coordinator] in
            if let view { coordinator?.centre(view, animated: false) }
        }
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        let old = context.coordinator.strip.index
        context.coordinator.strip = self
        for path in view.indexPathsForVisibleItems { context.coordinator.mark(view.cellForItem(at: path) as? Cell, path) }
        if old != index { context.coordinator.centre(view, animated: !UIAccessibility.isReduceMotionEnabled) }
    }

    /// Has a size only after it was laid out, and the first and last picture can be in the middle too.
    private final class Strip: UICollectionView {
        var onLayout: () -> Void = {}
        private var width: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width != width else { return }
            width = bounds.width
            contentInset = UIEdgeInsets(top: 0, left: width / 2 - 18, bottom: 0, right: width / 2 - 18)
            onLayout()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var strip: FilmStrip
        init(_ strip: FilmStrip) { self.strip = strip }

        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { strip.ids.count }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "cell", for: path)
            if let cell = cell as? Cell, let item = strip.item(strip.ids[path.item]) {
                cell.load(item)
                mark(cell, path)
            }
            return cell
        }

        func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) { strip.onPick(path.item) }

        fileprivate func mark(_ cell: Cell?, _ path: IndexPath) {
            cell?.contentView.alpha = strip.isDimmed(strip.ids[path.item]) ? 0.35 : 1
            cell?.contentView.layer.borderWidth = path.item == strip.index ? 2 : 0
        }

        fileprivate func centre(_ view: UICollectionView, animated: Bool) {
            guard view.bounds.width > 0, strip.index < strip.ids.count else { return }
            // Worked out here, because scrolling to an item needs its layout to be there already.
            let x = CGFloat(strip.index) * 39 - view.contentInset.left
            view.setContentOffset(CGPoint(x: x, y: 0), animated: animated && abs(view.contentOffset.x - x) < 2000)
        }
    }

    fileprivate final class Cell: UICollectionViewCell {
        private let picture = UIImageView()
        private var request: PHImageRequestID?
        private var id: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.backgroundColor = UIColor(white: 0.2, alpha: 1)
            contentView.layer.cornerRadius = 5
            contentView.layer.borderColor = UIColor.white.cgColor
            contentView.clipsToBounds = true
            picture.contentMode = .scaleAspectFill
            picture.frame = contentView.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(picture)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityIdentifier = "filmStripItem"
        }

        required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

        func load(_ item: Item) {
            cancel()
            id = item.id
            accessibilityLabel = item.spoken
            request = Thumbnails.manager.requestImage(
                for: item.asset, targetSize: CGSize(width: 150, height: 150), contentMode: .aspectFill, options: Thumbnails.options
            ) { [weak self] image, _ in
                if let self, self.id == item.id, let image { self.picture.image = image }
            }
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            cancel()
            picture.image = nil
        }

        private func cancel() {
            if let request { Thumbnails.manager.cancelImageRequest(request) }
            request = nil
            id = nil
        }
    }
}
