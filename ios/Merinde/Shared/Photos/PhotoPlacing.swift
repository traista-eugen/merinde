import SwiftUI

/// Moves and zooms a photo until the right part is in the frame.
@MainActor
final class PhotoFrame {
    /// Width by height of a recipe's cover.
    static let cover: CGFloat = 4 / 3

    fileprivate weak var view: CropView?
    /// What is in the frame, in shares of the picture from its top left corner.
    var crop: CGRect { view?.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1) }
}

/// The picture under a frame with thirds: drag it, pinch to zoom.
struct PhotoPlacing: View {
    let picture: CGImage
    let frame: PhotoFrame
    var aspect = PhotoFrame.cover

    var body: some View {
        CropArea(picture: picture, frame: frame, aspect: aspect)
            .overlay { FrameLines(aspect: aspect).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

/// Everything around the frame is darker, and lines divide it in thirds.
private struct FrameLines: View {
    let aspect: CGFloat

    var body: some View {
        Canvas { context, size in
            let frame = CropView.frame(in: size, aspect: aspect)
            var around = Path(CGRect(origin: .zero, size: size))
            around.addRect(frame)
            context.fill(around, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
            var lines = Path()
            for third in [1.0 / 3, 2.0 / 3] {
                lines.move(to: CGPoint(x: frame.minX + frame.width * third, y: frame.minY))
                lines.addLine(to: CGPoint(x: frame.minX + frame.width * third, y: frame.maxY))
                lines.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * third))
                lines.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * third))
            }
            context.stroke(lines, with: .color(.white.opacity(0.45)), lineWidth: 1)
            context.stroke(Path(frame), with: .color(.white), lineWidth: 1.5)
        }
    }
}

private struct CropArea: UIViewRepresentable {
    let picture: CGImage
    let frame: PhotoFrame
    let aspect: CGFloat

    func makeUIView(context: Context) -> CropView {
        let view = CropView(aspect: aspect)
        view.show(picture)
        frame.view = view
        return view
    }

    func updateUIView(_ view: CropView, context: Context) {
        view.show(picture)
        frame.view = view
    }
}

/// A scroll view whose picture always covers the frame.
final class CropView: UIScrollView, UIScrollViewDelegate {
    private let image = UIImageView()
    private let aspect: CGFloat
    private var picture: CGImage?
    private var placed = CGSize.zero

    init(aspect: CGFloat) {
        self.aspect = aspect
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        decelerationRate = .fast
        backgroundColor = .black
        addSubview(image)
        isAccessibilityElement = true
        accessibilityTraits = [.adjustable, .image]
        accessibilityLabel = String(localized: "Your photo")
        accessibilityHint = String(localized: "Swipe up or down to zoom. Use the actions to move it.")
        accessibilityCustomActions = [
            action(String(localized: "Move up"), 0, 1), action(String(localized: "Move down"), 0, -1),
            action(String(localized: "Move left"), 1, 0), action(String(localized: "Move right"), -1, 0),
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func frame(in size: CGSize, aspect: CGFloat) -> CGRect {
        let width = max(1, min(size.width - 32, (size.height - 32) * aspect)), height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    func show(_ new: CGImage) {
        guard picture !== new else { return }
        picture = new
        zoomScale = 1
        image.image = UIImage(cgImage: new)
        image.frame = CGRect(x: 0, y: 0, width: new.width, height: new.height)
        contentSize = image.frame.size
        placed = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let picture, bounds.width > 0, bounds.height > 0, placed != bounds.size else { return }
        // A call or a turned phone changes the room: the same part stays in the frame.
        let before = placed == .zero ? nil : (part: crop(in: placed), zoom: zoomScale / minimumZoomScale)
        placed = bounds.size
        let frame = Self.frame(in: bounds.size, aspect: aspect)
        contentInset = UIEdgeInsets(top: frame.minY, left: frame.minX, bottom: bounds.height - frame.maxY, right: bounds.width - frame.maxX)
        // The smallest is the one that just covers the frame.
        let fill = max(frame.width / CGFloat(picture.width), frame.height / CGFloat(picture.height))
        minimumZoomScale = fill
        maximumZoomScale = fill * 5
        zoomScale = fill * (before?.zoom ?? 1)
        contentOffset = if let part = before?.part {
            CGPoint(x: part.minX * contentSize.width - frame.minX, y: part.minY * contentSize.height - frame.minY)
        } else {
            CGPoint(x: contentSize.width / 2 - bounds.width / 2, y: contentSize.height / 2 - bounds.height / 2)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }

    var crop: CGRect { crop(in: bounds.size) }

    private func crop(in size: CGSize) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let frame = Self.frame(in: size, aspect: aspect)
        let share = CGRect(
            x: (contentOffset.x + frame.minX) / contentSize.width, y: (contentOffset.y + frame.minY) / contentSize.height,
            width: frame.width / contentSize.width, height: frame.height / contentSize.height)
        // It can still be bouncing back.
        return CGRect(
            x: min(max(0, share.minX), max(0, 1 - share.width)), y: min(max(0, share.minY), max(0, 1 - share.height)),
            width: min(1, share.width), height: min(1, share.height))
    }

    // MARK: VoiceOver

    override var accessibilityValue: String? {
        get {
            let zoom = Double(zoomScale / max(minimumZoomScale, .leastNonzeroMagnitude))
            return zoom.formatted(.percent.precision(.fractionLength(0)))
        }
        set {}
    }

    override func accessibilityIncrement() { setZoomScale(min(maximumZoomScale, zoomScale * 1.25), animated: false) }
    override func accessibilityDecrement() { setZoomScale(max(minimumZoomScale, zoomScale / 1.25), animated: false) }

    /// By a quarter of the frame, as far as the picture goes.
    private func action(_ name: String, _ x: CGFloat, _ y: CGFloat) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let self else { return false }
            let frame = Self.frame(in: bounds.size, aspect: aspect)
            let wanted = CGPoint(x: contentOffset.x + x * frame.width / 4, y: contentOffset.y + y * frame.height / 4)
            let new = CGPoint(
                x: min(max(wanted.x, -contentInset.left), contentSize.width - frame.maxX),
                y: min(max(wanted.y, -contentInset.top), contentSize.height - frame.maxY))
            guard new != contentOffset else { return false }
            contentOffset = new
            return true
        }
    }
}
