import CoreImage.CIFilterBuiltins
import Photos
import PhotosUI
import SwiftUI

private func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
private func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }

/// One photo on a rounded card. A soft blur of the photo itself fills the space around it.
final class CardView: UIView {
    enum Role { case top, under, away }

    let item: Item
    /// Videos and Live Photos play in here, on top of the still image.
    let mediaHost = UIView()
    var role: Role?
    var isLeaving = false

    private let backdrop = UIImageView()
    private var hasBackdrop = false
    private let imageView = UIImageView()
    private let badge = BadgeView()
    private let message = UILabel()
    private var motion: UIViewPropertyAnimator?
    private var look: UIViewPropertyAnimator?
    private var request: PHImageRequestID?
    private var hasRequested = false
    private var hasFull = false
    private var isDiscarded = false
    private var pixels = CGSize.zero
    /// Made only when needed, since almost no card ever shows it.
    private lazy var retry: UIButton = {
        let button = UIButton(configuration: .filled())
        button.configuration?.title = "Couldn't load. Try again"
        button.configuration?.image = UIImage(systemName: "arrow.clockwise")
        button.configuration?.imagePadding = 8
        button.configuration?.cornerStyle = .capsule
        button.configuration?.baseBackgroundColor = UIColor(white: 0, alpha: 0.75)
        button.configuration?.baseForegroundColor = .white
        button.addAction(UIAction { [weak self] _ in self?.tryAgain() }, for: .touchUpInside)
        addSubview(button)
        return button
    }()
    private var hasFailed = false {
        didSet {
            guard hasFailed != oldValue else { return }
            retry.isHidden = !hasFailed
            setNeedsLayout()
        }
    }

    init(item: Item) {
        self.item = item
        super.init(frame: .zero)
        layer.cornerRadius = 28
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / UIScreen.main.scale
        layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
        clipsToBounds = true
        backgroundColor = UIColor(white: 0.11, alpha: 1)
        backdrop.contentMode = .scaleAspectFill
        backdrop.alpha = 0.55
        imageView.contentMode = .scaleAspectFit
        for view in [backdrop, imageView, mediaHost] {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        message.textColor = .white
        message.font = .preferredFont(forTextStyle: .footnote)
        message.numberOfLines = 0
        message.textAlignment = .center
        addSubview(message)
        addSubview(badge)
        badge.alpha = 0
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = badge.intrinsicContentSize
        badge.bounds.size = size
        badge.center = CGPoint(x: bounds.midX, y: bounds.midY)
        message.frame = CGRect(x: 20, y: bounds.maxY - 70, width: max(0, bounds.width - 40), height: 60)
        guard hasFailed else { return }
        retry.bounds.size = CGSize(width: min(260, max(0, bounds.width - 40)), height: 44)
        retry.center = CGPoint(x: bounds.midX, y: bounds.maxY - 42)
    }

    // MARK: Images

    private func tryAgain() {
        hasRequested = false
        hasFailed = false
        load(pixels: pixels)
    }

    /// Asking PhotoKit and unpacking the image both take a few milliseconds, enough to miss a frame.
    private static let loader = DispatchQueue(label: "card-images", qos: .userInitiated)

    func load(pixels: CGSize) {
        guard !hasRequested else { return }
        hasRequested = true
        self.pixels = pixels
        let asset = item.asset
        Self.loader.async { [weak self] in
            let full = PHImageRequestOptions()
            full.isNetworkAccessAllowed = true
            // Called more than once: a quick preview first, then the full image.
            let request = PHImageManager.default().requestImage(
                for: asset, targetSize: pixels, contentMode: .aspectFit, options: full
            ) { image, info in
                guard info?[PHImageCancelledKey] as? Bool != true else { return }
                let isDraft = info?[PHImageResultIsDegradedKey] as? Bool == true
                let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool == true
                let ready = image?.preparingForDisplay() ?? image
                DispatchQueue.main.async { self?.show(ready, isDraft: isDraft, isInCloud: isInCloud) }
            }
            DispatchQueue.main.async {
                if let self, !self.isDiscarded {
                    self.request = request
                } else {
                    PHImageManager.default().cancelImageRequest(request)
                }
            }
        }
    }

    private func show(_ image: UIImage?, isDraft: Bool, isInCloud: Bool) {
        guard !hasFull else { return }
        if let image {
            imageView.image = image
            fillBackdrop(from: image)
            hasFull = !isDraft
        }
        // Without this, a sharp photo that is still loading could be judged as blurry.
        message.text = isDraft && isInCloud ? "Loading the full photo from iCloud…" : nil
        // A failure leaves the preview on screen, which could pass for a blurry photo.
        hasFailed = !isDraft && image == nil
    }

    /// The first preview is enough for a blur, so it isn't made again for the full image.
    private func fillBackdrop(from image: UIImage) {
        guard !hasBackdrop else { return }
        hasBackdrop = true
        DispatchQueue.global(qos: .userInitiated).async {
            let soft = Self.blur(image)
            DispatchQueue.main.async { [weak self] in self?.backdrop.image = soft }
        }
    }

    /// Runs on the CPU. For an image this small that is quick, and it leaves the GPU to the animation.
    private static let blurContext = CIContext(options: [.useSoftwareRenderer: true])

    /// Blurred once from a tiny image. A live blur would have to be redrawn on every frame.
    private static func blur(_ image: UIImage) -> UIImage? {
        // Redrawn first, because video frames can arrive in formats Core Image doesn't take directly.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 60, height: 60 * image.size.height / max(1, image.size.width))
        let plain = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let bitmap = plain.cgImage else { return nil }
        let source = CIImage(cgImage: bitmap)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = source.clampedToExtent()
        filter.radius = 5
        guard let output = filter.outputImage?.cropped(to: source.extent),
              let result = blurContext.createCGImage(output, from: source.extent) else { return nil }
        return UIImage(cgImage: result)
    }

    // MARK: Movement

    var isMoving: Bool { motion?.isRunning == true }

    /// Leaves the card exactly where it is on screen.
    func freeze() {
        motion?.stopAnimation(true)
        motion = nil
        look?.stopAnimation(true)
        look = nil
    }

    func move(to target: CGPoint, velocity: CGPoint, damping: CGFloat, duration: TimeInterval,
              done: (() -> Void)? = nil) {
        motion?.stopAnimation(true)
        let way = target - center
        // UIKit wants the speed as a share of the remaining distance.
        func relative(_ speed: CGFloat, _ distance: CGFloat) -> CGFloat {
            abs(distance) < 1 ? 0 : max(-30, min(30, speed / distance))
        }
        let spring = UISpringTimingParameters(
            dampingRatio: damping,
            initialVelocity: CGVector(dx: relative(velocity.x, way.x), dy: relative(velocity.y, way.y)))
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: spring)
        animator.addAnimations { self.center = target }
        animator.addCompletion { _ in done?() }
        motion = animator
        animator.startAnimation()
    }

    /// Separate from `move`, so the speed of the finger never makes the size bounce.
    func restyle(_ transform: CGAffineTransform, alpha: CGFloat = 1, duration: TimeInterval = 0.3) {
        look?.stopAnimation(true)
        let animator = UIViewPropertyAnimator(duration: duration, dampingRatio: 1) {
            self.transform = transform
            self.alpha = alpha
        }
        look = animator
        animator.startAnimation()
    }

    /// Only the chute gets a sign. Keeping is what happens to nearly every photo.
    func showBadge(_ decision: Decision?, progress: CGFloat, isArmed: Bool) {
        badge.alpha = decision == .chute ? min(1, progress * 1.8) : 0
        if decision == .chute, badge.set(isArmed: isArmed) { setNeedsLayout() }
    }

    func hideBadge() { UIView.animate(withDuration: 0.15) { self.badge.alpha = 0 } }

    func discard() {
        freeze()
        isDiscarded = true
        if let request { PHImageManager.default().cancelImageRequest(request) }
        removeFromSuperview()
    }
}

/// Says that letting go would put the photo in the chute. Turns solid once it would.
private final class BadgeView: UIView {
    private let label = UILabel()
    private var shown: Bool?

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 22, weight: .bold)
        addSubview(label)
        layer.borderWidth = 2
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    /// Returns true if the size may have changed.
    func set(isArmed: Bool) -> Bool {
        guard shown != isArmed else { return false }
        shown = isArmed
        let color = UIColor.queued
        let ink = isArmed ? UIColor.black : color
        let symbol = NSTextAttachment()
        symbol.image = UIImage(
            systemName: "tray.and.arrow.down.fill",
            withConfiguration: UIImage.SymbolConfiguration(font: label.font)
        )?.withTintColor(ink, renderingMode: .alwaysOriginal)
        let text = NSMutableAttributedString(attachment: symbol)
        text.append(NSAttributedString(string: "  Chute", attributes: [
            .foregroundColor: ink, .font: label.font as Any,
        ]))
        label.attributedText = text
        backgroundColor = isArmed ? color : UIColor(white: 0, alpha: 0.7)
        layer.borderColor = color.cgColor
        transform = isArmed && !UIAccessibility.isReduceMotionEnabled ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
        return true
    }

    override var intrinsicContentSize: CGSize {
        let size = label.intrinsicContentSize
        return CGSize(width: size.width + 40, height: size.height + 24)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        label.sizeToFit()
        label.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// Holds the cards and follows the finger. UIKit moves the cards directly, so nothing in SwiftUI
/// is recalculated during a swipe, and a card can be caught while it is still moving.
final class CardStageView: UIView, UIGestureRecognizerDelegate {
    private enum Mode { case card, back }

    /// Returns false to refuse.
    var onDecide: (Decision, Item) -> Bool = { _, _ in true }
    /// Returns the item before the one that came back.
    var onBack: () -> Item? = { nil }
    var onUndo: () -> Void = {}
    var onTap: (Item) -> Void = { _ in }
    /// Runs while SwiftUI updates its views, so it must not publish anything directly.
    var onTopChange: (CardView?) -> Void = { _ in }

    private var front: [Item] = []
    private var previous: Item?
    private var cards: [String: CardView] = [:]
    private var mode: Mode?
    private var startTranslation = CGPoint.zero
    private var base = CGPoint.zero
    private var armed: Decision?
    private var laidOut = CGSize.zero
    private let pan = UIPanGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityIdentifier = "photo"
        accessibilityHint = "Opens full screen"
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Keep") { [weak self] _ in self?.decide(.keep); return true },
            UIAccessibilityCustomAction(name: "Put in the chute") { [weak self] _ in self?.decide(.chute); return true },
            UIAccessibilityCustomAction(name: "Go back") { [weak self] _ in self?.goBack(); return true },
            UIAccessibilityCustomAction(name: "Undo") { [weak self] _ in self?.onUndo(); return true },
        ]
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }

    // MARK: Contents

    /// Safe to call repeatedly with the same values.
    func show(_ items: [Item], previous: Item?) {
        let oldTop = front.first?.id
        // The library changed under the finger. A drag must never carry over to another item.
        if mode != nil, oldTop != items.first?.id || self.previous?.id != previous?.id { cancelDrag() }
        front = items
        self.previous = previous
        let wanted = front + [previous].compactMap { $0 }
        for item in wanted where cards[item.id] == nil {
            let card = CardView(item: item)
            card.isUserInteractionEnabled = false
            cards[item.id] = card
            addSubview(card)
            size(card)
        }
        for (index, item) in front.enumerated() {
            guard let card = cards[item.id] else { continue }
            let wasLeaving = card.isLeaving
            card.isLeaving = false
            card.layer.zPosition = CGFloat(10 - index)
            card.isUserInteractionEnabled = index == 0
            let role: CardView.Role = index == 0 ? .top : .under
            guard card.role != role else { continue }
            let isNew = card.role == nil
            card.role = role
            // A card put back while leaving must turn round. An undone card is already on its way home.
            if wasLeaving || !card.isMoving {
                card.freeze()
                card.center = home
            }
            let look = role == .top ? CGAffineTransform.identity : small
            if isNew { card.transform = look } else { card.restyle(look) }
        }
        if let previous, let card = cards[previous.id], card.role != .away {
            card.role = .away
            card.isUserInteractionEnabled = false
            if !card.isLeaving { park(card) }
        }
        let ids = Set(wanted.map(\.id))
        for (id, card) in cards where !ids.contains(id) && !card.isLeaving {
            card.discard()
            cards[id] = nil
        }
        accessibilityLabel = front.first?.spoken
        if front.first?.id != oldTop { onTopChange(top) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0 else { return }
        laidOut = bounds.size
        for card in cards.values {
            size(card)
            if card.role != .away {
                card.center = home
            } else if !card.isLeaving {
                park(card)
            }
        }
    }

    private var home: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var top: CardView? { front.first.flatMap { cards[$0.id] } }
    private var small: CGAffineTransform { CGAffineTransform(scaleX: 0.93, y: 0.93) }
    private var parkedX: CGFloat { -bounds.width - 24 }

    private func size(_ card: CardView) {
        guard bounds.width > 24, bounds.height > 0 else { return }
        // Bounds and centre, never the frame, which is undefined under a transform.
        card.bounds.size = CGSize(width: bounds.width - 24, height: bounds.height)
        let scale = traitCollection.displayScale
        card.load(pixels: CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }

    /// Waits just outside the left edge, ready to be pulled back in.
    private func park(_ card: CardView) {
        card.freeze()
        card.layer.zPosition = 20
        card.transform = .identity
        card.alpha = 1
        card.showBadge(nil, progress: 0, isArmed: false)
        card.center = home + CGPoint(x: parkedX, y: 0)
    }

    // MARK: Frame rate

    private var link: CADisplayLink?
    private var lastMove = 0.0

    /// While something moves, asks ProMotion screens for their full 120 frames per second.
    /// Left alone, iOS often settles for fewer.
    private func keepFast() {
        lastMove = CACurrentMediaTime()
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(stepped(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func stepped(_ link: CADisplayLink) {
        guard mode == nil, CACurrentMediaTime() - lastMove > 0.6 else { return }
        link.invalidate()
        self.link = nil
    }

    // MARK: Finger

    /// A swipe may take over while a Live Photo is being held.
    func gestureRecognizer(
        _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gesture === pan && other.view is PHLivePhotoView
    }

    @objc private func tapped() {
        if let item = front.first { onTap(item) }
    }

    @objc private func panned() {
        let translation = pan.translation(in: self)
        switch pan.state {
        case .began: begin(translation, velocity: pan.velocity(in: self))
        case .changed: track(translation - startTranslation)
        case .ended: release(velocity: pan.velocity(in: self))
        case .cancelled, .failed: if mode != nil { settle(velocity: .zero) }
        default: break
        }
    }

    private func begin(_ translation: CGPoint, velocity: CGPoint) {
        guard let top else {
            mode = nil
            return
        }
        Haptics.prepare()
        keepFast()
        // Measured from here, so the card doesn't jump by the distance needed to recognise the drag.
        startTranslation = translation
        let direction = translation == .zero ? velocity : translation
        let isHome = abs(top.center.x - home.x) < 1 && abs(top.center.y - home.y) < 1
        if isHome, SwipeRule.startsGoingBack(direction), let previous, let card = cards[previous.id] {
            mode = .back
            card.freeze()
            card.isLeaving = false
            card.layer.zPosition = 20
            card.restyle(.identity, duration: 0.15)
            base = card.center - home
        } else {
            mode = .card
            top.freeze()
            base = top.center - home
        }
    }

    private func track(_ delta: CGPoint) {
        switch mode {
        case .card:
            guard let top else { return }
            var offset = base + delta
            // Nothing to go back to: the card resists instead of pretending.
            if previous == nil, offset.x > 0 { offset.x /= 3 }
            top.center = home + offset
            if !UIAccessibility.isReduceMotionEnabled {
                top.transform = CGAffineTransform(rotationAngle: max(-10, min(10, offset.x / 22)) * .pi / 180)
            }
            let lean = SwipeRule.lean(of: offset)
            let progress: CGFloat
            switch lean {
            case .keep: progress = -offset.x / SwipeRule.keepDistance
            case .chute: progress = -offset.y / SwipeRule.chuteDistance
            case nil: progress = 0
            }
            if front.count > 1, let next = cards[front[1].id] {
                next.freeze()
                let scale = 0.93 + 0.07 * min(1, progress)
                next.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
            let new = SwipeRule.decision(at: offset)
            if new != armed {
                armed = new
                if new != nil { Haptics.tick() } else { Haptics.release() }
            }
            top.showBadge(progress > 0.12 ? lean : nil, progress: progress, isArmed: new != nil)
        case .back:
            guard let previous, let card = cards[previous.id] else { return }
            let offset = base + delta
            // Past the middle it resists, so it can't be dragged out on the other side.
            card.center = home + CGPoint(x: offset.x > 0 ? offset.x / 4 : offset.x, y: offset.y / 3)
        case nil: break
        }
    }

    private func release(velocity: CGPoint) {
        switch mode {
        case .card:
            guard let top, let choice = SwipeRule.decision(offset: top.center - home, velocity: velocity) else {
                return settle(velocity: velocity)
            }
            decide(choice, velocity: velocity)
        case .back:
            guard let previous, let card = cards[previous.id] else { return settle(velocity: velocity) }
            let travel = card.center.x - home.x - parkedX
            if SwipeRule.goesBack(travel: travel, velocity: velocity.x, width: bounds.width) {
                goBack(velocity: velocity)
            } else {
                settle(velocity: velocity)
            }
        case nil: break
        }
    }

    private func settle(velocity: CGPoint) {
        keepFast()
        if mode == .back, let previous, let card = cards[previous.id] {
            card.move(to: home + CGPoint(x: parkedX, y: 0), velocity: velocity, damping: 1, duration: 0.3)
        } else if let top {
            top.move(to: home, velocity: velocity, damping: 0.75, duration: 0.45)
            top.restyle(.identity)
            top.hideBadge()
            if front.count > 1 { cards[front[1].id]?.restyle(small) }
        }
        mode = nil
        armed = nil
    }

    private func cancelDrag() {
        settle(velocity: .zero)
        pan.isEnabled = false
        pan.isEnabled = true
    }

    // MARK: Outcomes. The buttons call these too, so they teach the gesture.

    func decide(_ choice: Decision, velocity: CGPoint = .zero) {
        guard let item = front.first, let card = cards[item.id] else { return }
        guard onDecide(choice, item) else { return settle(velocity: velocity) }
        keepFast()
        if armed == nil { Haptics.tick() }
        mode = nil
        armed = nil
        card.role = .away
        card.isLeaving = true
        card.isUserInteractionEnabled = false
        card.layer.zPosition = 30
        card.showBadge(choice, progress: 1, isArmed: true)
        let offset = card.center - home
        var speed = velocity
        let target: CGPoint
        if UIAccessibility.isReduceMotionEnabled {
            target = offset
            card.restyle(card.transform, alpha: 0, duration: 0.18)
        } else if choice == .keep {
            // Keeps the finger's direction and speed.
            target = CGPoint(x: parkedX * 1.15, y: offset.y + max(-240, min(240, velocity.y * 0.2)))
            speed.x = min(speed.x, -900)
            card.restyle(CGAffineTransform(rotationAngle: -10 * .pi / 180), duration: 0.32)
        } else {
            // Shrinks into the chute button, top right.
            target = CGPoint(x: bounds.width * 0.38, y: -bounds.height / 2 - 60)
            speed.y = min(speed.y, -900)
            card.restyle(CGAffineTransform(scaleX: 0.08, y: 0.08), alpha: 0.3, duration: 0.38)
        }
        card.move(to: home + target, velocity: speed, damping: 1, duration: choice == .keep ? 0.32 : 0.38) {
            [weak self, weak card] in
            guard let self, let card, card.isLeaving else { return }
            card.isLeaving = false
            if self.previous?.id == item.id {
                self.park(card)
            } else {
                card.discard()
                self.cards[item.id] = nil
            }
        }
        // Doesn't wait for SwiftUI: the next card can be swiped now.
        show(Array(front.dropFirst()), previous: item)
    }

    /// `step` replaces the usual step back, for undoing with the same movement.
    func goBack(velocity: CGPoint = .zero, by step: (() -> Item?)? = nil) {
        guard let item = previous, let card = cards[item.id] else { return }
        keepFast()
        mode = nil
        armed = nil
        card.freeze()
        card.isLeaving = false
        card.showBadge(nil, progress: 0, isArmed: false)
        card.restyle(.identity, duration: 0.15)
        card.move(to: home, velocity: velocity, damping: 0.85, duration: 0.4)
        Haptics.tick()
        let before = (step ?? onBack)()
        show([item] + front.prefix(3), previous: before)
    }
}

/// Lets the SwiftUI buttons reach the cards.
@MainActor
final class StageHandle {
    weak var view: CardStageView?
}

struct CardStage: UIViewRepresentable {
    let front: [Item]
    let previous: Item?
    let handle: StageHandle
    let onDecide: (Decision, Item) -> Bool
    let onBack: () -> Item?
    let onUndo: () -> Void
    let onTap: (Item) -> Void
    let onTopChange: (CardView?) -> Void

    func makeUIView(context: Context) -> CardStageView {
        let view = CardStageView()
        handle.view = view
        return view
    }

    func updateUIView(_ view: CardStageView, context: Context) {
        view.onDecide = onDecide
        view.onBack = onBack
        view.onUndo = onUndo
        view.onTap = onTap
        view.onTopChange = onTopChange
        view.show(front, previous: previous)
    }
}
