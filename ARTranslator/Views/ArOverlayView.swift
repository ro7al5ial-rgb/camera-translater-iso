import UIKit
import SwiftUI

struct ArCardInput {
    let id: String
    let source: String
    let translation: String
    /// In view points.
    let frame: CGRect
    let angle: CGFloat
    let surface: SurfaceStyle
}

/// Port of ArOverlayView.kt: smoothly tracked, fading translation cards drawn over the camera.
final class ArOverlayView: UIView {
    private final class TrackedCard {
        let id: String
        var source: String
        var translation: String
        var target: CGRect
        var targetAngle: CGFloat
        var surface: SurfaceStyle
        var lastSeen: CFTimeInterval
        var cur: CGRect
        var curAngle: CGFloat
        var curAlpha: CGFloat = 0.05
        var targetAlpha: CGFloat = 1
        var dying = false
        var dirty = true
        var remove = false

        init(_ inp: ArCardInput, frame: CGRect, now: CFTimeInterval) {
            id = inp.id
            source = inp.source
            translation = inp.translation
            target = frame
            targetAngle = inp.angle
            surface = inp.surface
            lastSeen = now
            cur = frame
            curAngle = inp.angle
        }
    }

    private var cards: [TrackedCard] = []
    private var displayLink: CADisplayLink?
    private var lastTick = CACurrentMediaTime()
    private let grace: CFTimeInterval = 0.9
    private(set) var paused = false

    var blendMode = true { didSet { setNeedsDisplay() } }
    var onCardTapped: ((String, String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setPaused(_ p: Bool) {
        paused = p
        if !p {
            let now = CACurrentMediaTime()
            cards.forEach { $0.lastSeen = now }
            startLink()
        }
    }

    func clearAll() {
        cards.removeAll()
        setNeedsDisplay()
    }

    func shiftBy(_ dx: CGFloat, _ dy: CGFloat) {
        guard !cards.isEmpty, !paused else { return }
        var moved = false
        for c in cards where !c.dying {
            c.target = c.target.offsetBy(dx: dx, dy: dy)
            c.dirty = true
            moved = true
        }
        if moved { startLink() }
    }

    func updateBlocks(_ inputs: [ArCardInput]) {
        if paused { return }
        let now = CACurrentMediaTime()
        var active = Set<String>()
        for inp in inputs {
            active.insert(inp.id)
            let f = CGRect(x: inp.frame.minX, y: inp.frame.minY,
                           width: max(56, inp.frame.width), height: max(24, inp.frame.height))
            if let c = cards.first(where: { $0.id == inp.id }) {
                c.source = inp.source
                c.translation = inp.translation
                c.target = f
                c.targetAngle = inp.angle
                c.surface = inp.surface
                c.lastSeen = now
                c.dying = false
                c.targetAlpha = 1
                c.dirty = true
            } else {
                cards.append(TrackedCard(inp, frame: f, now: now))
            }
        }
        for c in cards where !active.contains(c.id) && !c.dying && now - c.lastSeen > grace {
            c.dying = true
            c.targetAlpha = 0
            c.dirty = true
        }
        startLink()
    }

    // MARK: Animation

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopLink() }
    }

    private func startLink() {
        setNeedsDisplay()
        guard displayLink == nil, window != nil else { return }
        lastTick = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastTick, 0.004), 0.05))
        lastTick = now
        let posLerp = 1 - exp(-dt * 15)
        let sizeLerp = 1 - exp(-dt * 12)
        let fadeLerp = 1 - exp(-dt * 10)
        var needsNext = false

        for c in cards {
            if !paused && !c.dying && now - c.lastSeen > grace {
                c.dying = true
                c.targetAlpha = 0
                c.dirty = true
            }
            guard c.dirty else { continue }
            c.cur = CGRect(
                x: c.cur.minX + (c.target.minX - c.cur.minX) * posLerp,
                y: c.cur.minY + (c.target.minY - c.cur.minY) * posLerp,
                width: c.cur.width + (c.target.width - c.cur.width) * sizeLerp,
                height: c.cur.height + (c.target.height - c.cur.height) * sizeLerp
            )
            c.curAngle += (c.targetAngle - c.curAngle) * sizeLerp
            c.curAlpha += (c.targetAlpha - c.curAlpha) * fadeLerp

            if c.dying && c.curAlpha < 0.03 {
                c.remove = true
                continue
            }
            let settled = !c.dying
                && abs(c.target.minX - c.cur.minX) < 0.5 && abs(c.target.minY - c.cur.minY) < 0.5
                && abs(c.target.width - c.cur.width) < 0.8 && abs(c.target.height - c.cur.height) < 0.8
                && abs(c.targetAlpha - c.curAlpha) < 0.02
            if settled {
                c.cur = c.target
                c.curAngle = c.targetAngle
                c.curAlpha = c.targetAlpha
                c.dirty = false
            } else {
                needsNext = true
            }
        }
        cards.removeAll { $0.remove }
        setNeedsDisplay()
        if !(needsNext || (!paused && cards.contains { !$0.dying })) {
            stopLink()
        }
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for c in cards { drawCard(ctx, c) }
    }

    private func attributed(_ text: String, size: CGFloat, color: UIColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineHeightMultiple = 1.05
        p.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: color,
            .paragraphStyle: p
        ])
    }

    private func measure(_ s: NSAttributedString, width: CGFloat) -> CGSize {
        let r = s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    private func drawCard(_ ctx: CGContext, _ c: TrackedCard) {
        let alpha = c.curAlpha
        if alpha < 0.025 { return }

        let padH: CGFloat = 8, padV: CGFloat = 4
        let maxTextW = max(24, c.cur.width - padH * 2)
        var fontSize = min(22, max(12, c.cur.height * 0.52))
        let color = (blendMode ? c.surface.textColor : UIColor.white).withAlphaComponent(alpha)

        var text = attributed(c.translation, size: fontSize, color: color)
        var size = measure(text, width: maxTextW)
        if size.height > c.cur.height * 1.4 && fontSize > 11 {
            fontSize = max(11, fontSize * 0.78)
            text = attributed(c.translation, size: fontSize, color: color)
            size = measure(text, width: maxTextW)
        }

        let cardW = max(c.cur.width, size.width + padH * 2)
        let cardH = max(c.cur.height, size.height + padV * 2)
        let card = CGRect(x: c.cur.minX, y: c.cur.minY, width: cardW, height: cardH)

        ctx.saveGState()
        ctx.translateBy(x: card.midX, y: card.midY)
        ctx.rotate(by: c.curAngle * .pi / 180)
        ctx.translateBy(x: -card.midX, y: -card.midY)

        let path = UIBezierPath(roundedRect: card, cornerRadius: 8)
        if blendMode {
            c.surface.bgColor.withAlphaComponent(c.surface.bgAlpha * alpha).setFill()
            path.fill()
        } else {
            UIColor(red: 14 / 255, green: 23 / 255, blue: 42 / 255, alpha: 215 / 255 * alpha).setFill()
            path.fill()
            UIColor.white.withAlphaComponent(95 / 255 * alpha).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let textRect = CGRect(x: card.minX + padH, y: card.minY + (cardH - size.height) / 2,
                              width: cardW - padH * 2, height: size.height)
        text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        ctx.restoreGState()
    }

    // MARK: Touch (only cards are touchable; everything else falls through)

    private func card(at p: CGPoint) -> TrackedCard? {
        cards.reversed().first { !$0.dying && $0.cur.contains(p) }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        card(at: point) != nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = touches.first?.location(in: self), let c = card(at: p) {
            onCardTapped?(c.source, c.translation)
        }
    }
}

/// Port of RoiOverlayView.kt: draggable / resizable scan frame.
final class RoiOverlayView: UIView {
    var roiMode = false { didSet { setNeedsDisplay() } }
    /// Normalized to this view.
    private(set) var roiNorm = CGRect(x: 0.14, y: 0.28, width: 0.72, height: 0.34)
    var onRoiChanged: (() -> Void)?

    private enum Handle { case idle, move, nw, ne, sw, se }
    private var active = Handle.idle
    private var start = CGPoint.zero
    private var orig = CGRect.zero
    private let accent = UIColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let vw = bounds.width, vh = bounds.height
        guard vw > 0, vh > 0 else { return }

        if !roiMode {
            drawBrackets(l: vw * 0.07, t: vh * 0.14, r: vw * 0.93, b: vh * 0.82, len: 24)
            return
        }

        let l = roiNorm.minX * vw, t = roiNorm.minY * vh
        let r = roiNorm.maxX * vw, b = roiNorm.maxY * vh

        UIColor(red: 4 / 255, green: 8 / 255, blue: 18 / 255, alpha: 115 / 255).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: vw, height: t))
        UIRectFill(CGRect(x: 0, y: b, width: vw, height: vh - b))
        UIRectFill(CGRect(x: 0, y: t, width: l, height: b - t))
        UIRectFill(CGRect(x: r, y: t, width: vw - r, height: b - t))

        let border = UIBezierPath(roundedRect: CGRect(x: l, y: t, width: r - l, height: b - t), cornerRadius: 12)
        border.lineWidth = 2
        accent.setStroke()
        border.stroke()

        UIColor.white.setFill()
        for p in [CGPoint(x: l, y: t), CGPoint(x: r, y: t), CGPoint(x: l, y: b), CGPoint(x: r, y: b)] {
            UIBezierPath(arcCenter: p, radius: 7, startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
        }
    }

    private func drawBrackets(l: CGFloat, t: CGFloat, r: CGFloat, b: CGFloat, len: CGFloat) {
        let path = UIBezierPath()
        let segments: [(CGPoint, CGPoint)] = [
            (CGPoint(x: l, y: t), CGPoint(x: l + len, y: t)), (CGPoint(x: l, y: t), CGPoint(x: l, y: t + len)),
            (CGPoint(x: r - len, y: t), CGPoint(x: r, y: t)), (CGPoint(x: r, y: t), CGPoint(x: r, y: t + len)),
            (CGPoint(x: l, y: b - len), CGPoint(x: l, y: b)), (CGPoint(x: l, y: b), CGPoint(x: l + len, y: b)),
            (CGPoint(x: r - len, y: b), CGPoint(x: r, y: b)), (CGPoint(x: r, y: b - len), CGPoint(x: r, y: b))
        ]
        for (a, z) in segments {
            path.move(to: a)
            path.addLine(to: z)
        }
        path.lineWidth = 2.5
        path.lineCapStyle = .round
        accent.withAlphaComponent(140 / 255).setStroke()
        path.stroke()
    }

    private func handle(at p: CGPoint) -> Handle {
        let vw = max(bounds.width, 1), vh = max(bounds.height, 1)
        let l = roiNorm.minX * vw, t = roiNorm.minY * vh
        let r = roiNorm.maxX * vw, b = roiNorm.maxY * vh
        let hit: CGFloat = 28
        if abs(p.x - l) < hit && abs(p.y - t) < hit { return .nw }
        if abs(p.x - r) < hit && abs(p.y - t) < hit { return .ne }
        if abs(p.x - l) < hit && abs(p.y - b) < hit { return .sw }
        if abs(p.x - r) < hit && abs(p.y - b) < hit { return .se }
        if p.x >= l && p.x <= r && p.y >= t && p.y <= b { return .move }
        return .idle
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        roiMode && handle(at: point) != .idle
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard roiMode, let p = touches.first?.location(in: self) else { return }
        active = handle(at: p)
        start = p
        orig = roiNorm
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard active != .idle, let p = touches.first?.location(in: self) else { return }
        let dx = (p.x - start.x) / max(bounds.width, 1)
        let dy = (p.y - start.y) / max(bounds.height, 1)
        let minW: CGFloat = 0.16, minH: CGFloat = 0.10
        let padX: CGFloat = 0.03, padTop: CGFloat = 0.10, padBot: CGFloat = 0.16
        func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(v, lo), max(lo, hi)) }

        var l = orig.minX, t = orig.minY, r = orig.maxX, b = orig.maxY
        switch active {
        case .move:
            let w = orig.width, h = orig.height
            l = clamp(orig.minX + dx, padX, 1 - padX - w)
            t = clamp(orig.minY + dy, padTop, 1 - padBot - h)
            r = l + w
            b = t + h
        case .nw:
            l = clamp(orig.minX + dx, padX, orig.maxX - minW)
            t = clamp(orig.minY + dy, padTop, orig.maxY - minH)
        case .ne:
            r = clamp(orig.maxX + dx, orig.minX + minW, 1 - padX)
            t = clamp(orig.minY + dy, padTop, orig.maxY - minH)
        case .sw:
            l = clamp(orig.minX + dx, padX, orig.maxX - minW)
            b = clamp(orig.maxY + dy, orig.minY + minH, 1 - padBot)
        case .se:
            r = clamp(orig.maxX + dx, orig.minX + minW, 1 - padX)
            b = clamp(orig.maxY + dy, orig.minY + minH, 1 - padBot)
        case .idle:
            return
        }
        roiNorm = CGRect(x: l, y: t, width: r - l, height: b - t)
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finishDrag() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finishDrag() }

    private func finishDrag() {
        guard active != .idle else { return }
        active = .idle
        onRoiChanged?()
    }
}

/// Hosts both overlays in one UIKit view so touches fall through correctly.
/// Taps on empty camera area (not on a card or the scan frame) are reported for tap-to-focus.
final class OverlayContainerView: UIView, UIGestureRecognizerDelegate {
    /// Point in this view's coordinates.
    var onBackgroundTap: ((CGPoint) -> Void)?
    private let focusRing = UIView()

    init(roi: RoiOverlayView, ar: ArOverlayView) {
        super.init(frame: .zero)
        backgroundColor = .clear
        for v in [roi, ar] as [UIView] {
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }

        focusRing.frame = CGRect(x: 0, y: 0, width: 76, height: 76)
        focusRing.backgroundColor = .clear
        focusRing.layer.borderColor = UIColor(red: 1, green: 0.84, blue: 0.2, alpha: 1).cgColor
        focusRing.layer.borderWidth = 1.5
        focusRing.layer.cornerRadius = 10
        focusRing.isUserInteractionEnabled = false
        focusRing.alpha = 0
        addSubview(focusRing)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, self.point(inside: point, with: event) else { return nil }
        // Cards / scan frame win; empty area is ours (for tap-to-focus).
        return super.hitTest(point, with: event) ?? self
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view === self
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        onBackgroundTap?(g.location(in: self))
    }

    func showFocusIndicator(at p: CGPoint) {
        bringSubviewToFront(focusRing)
        focusRing.layer.removeAllAnimations()
        focusRing.center = p
        focusRing.alpha = 1
        focusRing.transform = CGAffineTransform(scaleX: 1.45, y: 1.45)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
            self.focusRing.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.35, delay: 0.7, options: [.curveEaseIn]) {
                self.focusRing.alpha = 0
            }
        }
    }
}

struct OverlayHost: UIViewRepresentable {
    let view: OverlayContainerView
    func makeUIView(context: Context) -> OverlayContainerView { view }
    func updateUIView(_ uiView: OverlayContainerView, context: Context) {}
}

/// Aspect-fill mapping between the upright camera image and the screen.
struct FrameGeometry {
    var imageSize: CGSize
    var viewSize: CGSize

    var scale: CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
    }
    var displayedSize: CGSize { CGSize(width: imageSize.width * scale, height: imageSize.height * scale) }
    var offset: CGPoint {
        CGPoint(x: (viewSize.width - displayedSize.width) / 2, y: (viewSize.height - displayedSize.height) / 2)
    }

    func imageNormToView(_ r: CGRect) -> CGRect {
        let d = displayedSize, o = offset
        return CGRect(x: o.x + r.minX * d.width, y: o.y + r.minY * d.height,
                      width: r.width * d.width, height: r.height * d.height)
    }

    func viewNormToImageNorm(_ r: CGRect) -> CGRect {
        let d = displayedSize, o = offset
        guard d.width > 0, d.height > 0 else { return r }
        let x0 = (r.minX * viewSize.width - o.x) / d.width
        let y0 = (r.minY * viewSize.height - o.y) / d.height
        let x1 = (r.maxX * viewSize.width - o.x) / d.width
        let y1 = (r.maxY * viewSize.height - o.y) / d.height
        let c = { (v: CGFloat) in min(max(v, 0), 1) }
        return CGRect(x: c(x0), y: c(y0), width: c(x1) - c(x0), height: c(y1) - c(y0))
    }
}
