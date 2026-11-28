import AppKit
import Combine
// MARK: - Panel

final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Extra room around the ring for its shadow.
private let wheelPad: CGFloat = 30
/// The window never resizes: it is always big enough for the largest wheel.
private let wheelMaxSize: CGFloat = 720
private let wheelCanvas: CGFloat = wheelMaxSize + wheelPad * 2

private func ringCGPath(center c: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
    // Outer circle counter-clockwise, inner clockwise, so the hole stays empty
    // under both the even-odd and the non-zero winding rules.
    let p = CGMutablePath()
    p.addArc(center: c, radius: outer, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    p.closeSubpath()
    p.move(to: CGPoint(x: c.x + inner, y: c.y))
    p.addArc(center: c, radius: inner, startAngle: 0, endAngle: -2 * .pi, clockwise: true)
    p.closeSubpath()
    return p
}

// MARK: - Drawing (Core Animation layers, so motion is composited on the GPU)

private func spring(_ keyPath: String, from: Any?, to: Any?, stiffness: CGFloat = 380, damping: CGFloat = 28) -> CASpringAnimation {
    let a = CASpringAnimation(keyPath: keyPath)
    a.fromValue = from
    a.toValue = to
    a.mass = 1
    a.stiffness = stiffness
    a.damping = damping
    a.duration = a.settlingDuration
    return a
}

/// One segment of the wheel: an app/folder/file, or a conversion format.
struct WheelSlot {
    var name: String
    var iconPath: String?
    var icon: NSImage?
    var opacity: Float = 1
    var dot = false
}

final class WheelView: NSView {
    var slots: [WheelSlot] = []
    /// Shown in the middle while nothing is highlighted (drop hint, progress, result).
    var idleMessage: String?
    /// The drop target in the hole, visible while a file is being dragged.
    var dropZoneVisible = false
    /// Asked while a file is dragged over the wheel; the point is in view coordinates.
    var dragOperation: ((CGPoint) -> NSDragOperation)?
    var onDrop: (([URL], CGPoint) -> Bool)?
    var config = Config()
    var isDark = true
    var onClick: (() -> Void)?
    private(set) var selected: Int?

    private let backdrop = CALayer()
    private let tintLayer = CAShapeLayer()
    private let sheenLayer = CAGradientLayer()
    private let sheenMask = CAShapeLayer()
    private let rimLayer = CAShapeLayer()
    /// Rotates and fades as one; holds either the solid block or the icon-colour glow.
    private let highlightHost = CALayer()
    private let highlight = CAShapeLayer()
    private let glowHalo = CALayer()
    private let glowFill = CAGradientLayer()
    private let glowMask = CAShapeLayer()
    private var glowColors: [NSColor] = []
    private let iconsLayer = CALayer()
    private let dropZone = CAShapeLayer()
    private let label = CALayer()
    private let labelText = CATextLayer()
    private var iconLayers: [CALayer] = []
    private var angle: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        for l in [backdrop, dropZone, highlightHost, iconsLayer, label] { layer?.addSublayer(l) }
        for l in [glowHalo, glowFill, highlight] as [CALayer] { highlightHost.addSublayer(l) }
        glowFill.mask = glowMask
        registerForDraggedTypes([.fileURL])
        for l in [tintLayer, sheenLayer, rimLayer] as [CALayer] { backdrop.addSublayer(l) }
        label.addSublayer(labelText)
        layer?.addSublayer(closeButton)
        closeButton.addSublayer(closeMark)
        closeButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !closeButton.isHidden, closeButton.frame.insetBy(dx: -4, dy: -4).contains(p) {
            onClose?()
            return
        }
        let d = hypot(p.x - bounds.midX, p.y - bounds.midY)
        if canReorder, d >= innerRadius, d <= outerRadius, let i = slotIndex(at: p), i < iconLayers.count {
            dragFrom = i
            dragHome = iconLayers[i].position
            isDraggingIcon = false
            setLifted(i, true)
            return
        }
        onClick?()
    }

    // MARK: Reordering (live preview only)

    /// When true, icons can be dragged to another segment; `onReorder(from, to)` is called on drop.
    var canReorder = false
    /// Close button shown next to the ring in the live preview.
    var showsCloseButton = false
    var onClose: (() -> Void)?
    private let closeButton = CAShapeLayer()
    private let closeMark = CAShapeLayer()

    /// True when `p` (view coordinates) is over the preview's close button.
    func isOverCloseButton(_ p: CGPoint) -> Bool {
        !closeButton.isHidden && closeButton.frame.insetBy(dx: -4, dy: -4).contains(p)
    }

    private func layoutCloseButton(center c: CGPoint, outer R: CGFloat) {
        closeButton.isHidden = !showsCloseButton
        guard showsCloseButton else { return }
        let d: CGFloat = 38
        let dist = R + d / 2 + 10   // clear of the ring, with a small gap
        let p = CGPoint(x: c.x + dist * cos(.pi / 4), y: c.y + dist * sin(.pi / 4))
        closeButton.frame = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        closeButton.path = CGPath(ellipseIn: closeButton.bounds, transform: nil)
        closeButton.fillColor = (isDark ? NSColor(white: 0.18, alpha: 0.92) : NSColor(white: 0.97, alpha: 0.95)).cgColor
        closeButton.strokeColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.18).cgColor
        closeButton.lineWidth = 1
        closeButton.shadowColor = NSColor.black.cgColor
        closeButton.shadowOpacity = 0.3
        closeButton.shadowRadius = 4
        closeButton.shadowOffset = CGSize(width: 0, height: -1)
        closeButton.shadowPath = closeButton.path
        let m = CGMutablePath(), k: CGFloat = 7
        m.move(to: CGPoint(x: d / 2 - k, y: d / 2 - k)); m.addLine(to: CGPoint(x: d / 2 + k, y: d / 2 + k))
        m.move(to: CGPoint(x: d / 2 - k, y: d / 2 + k)); m.addLine(to: CGPoint(x: d / 2 + k, y: d / 2 - k))
        closeMark.frame = closeButton.bounds
        closeMark.path = m
        closeMark.strokeColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.8).cgColor
        closeMark.lineWidth = 2.5
        closeMark.lineCap = .round
    }
    var onReorder: ((Int, Int) -> Void)?
    private(set) var isDraggingIcon = false
    private var dragFrom: Int?
    private var dragHome = CGPoint.zero

    func slotIndex(at p: CGPoint) -> Int? {
        let n = slots.count
        guard n > 0 else { return nil }
        let dx = p.x - bounds.midX, dy = p.y - bounds.midY
        guard hypot(dx, dy) >= innerRadius * 0.5 else { return nil }
        let step = 360.0 / Double(n)
        var t = 90.0 - atan2(Double(dy), Double(dx)) * 180 / .pi
        t = (t.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return Int((t + step / 2) / step) % n
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragFrom, from < iconLayers.count else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !isDraggingIcon, hypot(p.x - dragHome.x, p.y - dragHome.y) < 3 { return }
        isDraggingIcon = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let l = iconLayers[from]
        l.removeAnimation(forKey: "lift")
        l.position = p
        CATransaction.commit()
        if let t = slotIndex(at: p), t != selected {
            setSelected(t, animated: true)
            SoundPlayer.shared.hover(index: t, count: slots.count)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.removeAnimation(forKey: "scale")
        l.setValue(liftScale, forKeyPath: "transform.scale")
        CATransaction.commit()
    }

    private let liftScale: CGFloat = 1.32

    /// Picks an icon up (bigger, stronger shadow, everything else dimmed) or puts it back.
    private func setLifted(_ index: Int, _ up: Bool) {
        guard index < iconLayers.count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let l = iconLayers[index]
        let toScale: CGFloat = up ? liftScale : (index == selected ? 1.16 : 1)
        let from = l.presentation()?.value(forKeyPath: "transform.scale") ?? l.value(forKeyPath: "transform.scale")
        l.removeAnimation(forKey: "scale")
        l.setValue(toScale, forKeyPath: "transform.scale")
        l.add(spring("transform.scale", from: from, to: toScale, stiffness: 420, damping: 22), forKey: "lift")
        l.zPosition = up ? 10 : 0
        l.shadowOpacity = up ? 0.55 : Float(config.iconShadow)
        l.shadowRadius = up ? 12 : 5
        l.shadowOffset = CGSize(width: 0, height: up ? -6 : -2)
        for (i, other) in iconLayers.enumerated() where i != index {
            let base = i < slots.count ? slots[i].opacity : 1
            fade(other, to: up ? base * 0.3 : base, animated: true, duration: 0.18)
        }
        fade(l, to: index < slots.count ? slots[index].opacity : 1, animated: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let from = dragFrom else { return }
        dragFrom = nil
        let moved = isDraggingIcon
        isDraggingIcon = false
        guard from < iconLayers.count else { return }
        let target = selected
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconLayers[from].position = dragHome
        CATransaction.commit()
        // Put everything back to rest: no highlight, normal size, full brightness.
        setSelected(nil, animated: true)
        setLifted(from, false)
        guard moved else { return }
        if let t = target, t != from { onReorder?(from, t) }
    }

    var outerRadius: CGFloat { min(CGFloat(config.size), wheelMaxSize) / 2 }
    var innerRadius: CGFloat { max(outerRadius - CGFloat(config.thickness), 24) }
    private var highlightOpacity: Float {
        // The glow is already soft, so the opacity setting only trims it a little.
        config.highlightStyle == .iconGlow ? Float(0.45 + 0.55 * config.highlightOpacity) : Float(config.highlightOpacity)
    }

    static func ringPath(center c: CGPoint, outer: CGFloat, inner: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        p.appendOval(in: NSRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2))
        p.appendOval(in: NSRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2))
        p.windingRule = .evenOdd
        return p
    }

    // MARK: Build

    /// Lays everything out for the current config. Called whenever the wheel is shown or settings change.
    func rebuild() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let b = bounds
        let c = CGPoint(x: b.midX, y: b.midY)
        let R = outerRadius, r = innerRadius
        let n = slots.count
        selected = nil
        angle = 0

        // Static background as vector layers: nothing to rasterise when the size changes.
        let ring = ringCGPath(center: c, outer: R, inner: r)
        let fgc = isDark ? NSColor.white : NSColor.black
        let depth = CGFloat(config.backgroundDepth)
        backdrop.frame = b
        tintLayer.frame = b
        tintLayer.path = ring
        switch config.style {
        case .glass:   // the glass view carries its own tint
            tintLayer.fillColor = nil
        case .frosted:
            tintLayer.fillColor = (isDark ? NSColor.black : NSColor.white).withAlphaComponent(depth).cgColor
        case .solid:
            tintLayer.fillColor = (isDark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.96, alpha: 1))
                .withAlphaComponent(0.55 + 0.45 * depth).cgColor
        }
        // A soft top-to-bottom sheen so the ring doesn't look flat.
        sheenLayer.frame = CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2)
        sheenLayer.colors = [NSColor.white.withAlphaComponent(isDark ? 0.10 : 0.30).cgColor,
                             NSColor.white.withAlphaComponent(0).cgColor,
                             NSColor.black.withAlphaComponent(isDark ? 0.10 : 0.04).cgColor]
        sheenLayer.locations = [0, 0.5, 1]
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 1)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 0)
        sheenMask.frame = sheenLayer.bounds
        sheenMask.path = ringCGPath(center: CGPoint(x: R, y: R), outer: R, inner: r)
        sheenLayer.mask = sheenMask
        // Rim light on both edges.
        rimLayer.frame = b
        rimLayer.path = ringCGPath(center: c, outer: R - 0.5, inner: r + 0.5)
        rimLayer.fillColor = nil
        rimLayer.strokeColor = fgc.withAlphaComponent(isDark ? 0.08 : 0.10).cgColor   // a hint of an edge, not an outline
        rimLayer.lineWidth = 1

        // Selection segment: drawn once at the top, then only rotated.
        highlightHost.removeAllAnimations()
        highlightHost.transform = CATransform3DIdentity
        highlightHost.frame = b
        highlightHost.opacity = 0
        highlight.frame = b
        let accent = config.highlightColor.cgColor
        let corner: CGFloat = min(12, (R - r) / 5)
        let path = CGMutablePath()
        let glow = CGMutablePath()
        if n <= 1 {
            path.addPath(ringCGPath(center: c, outer: R - 5, inner: r + 5))
            glow.addPath(path)
            highlight.lineWidth = 0
        } else {
            let step = 2 * CGFloat.pi / CGFloat(n)
            func wedge(_ p: CGMutablePath, inset: CGFloat) {
                let ro = R - inset, ri = r + inset
                let da = min(inset / ((ro + ri) / 2), step / 2 - 0.02)
                let a0 = .pi / 2 - step / 2 + da, a1 = .pi / 2 + step / 2 - da
                p.addArc(center: c, radius: ro, startAngle: a0, endAngle: a1, clockwise: false)
                p.addArc(center: c, radius: ri, startAngle: a1, endAngle: a0, clockwise: true)
                p.closeSubpath()
            }
            wedge(path, inset: 5 + corner)
            wedge(glow, inset: 5)
            highlight.lineWidth = corner * 2
        }
        highlight.path = path
        highlight.fillColor = accent
        highlight.strokeColor = accent
        highlight.lineJoin = .round
        highlight.shadowPath = glow
        highlight.shadowColor = accent
        highlight.shadowOpacity = 0.9
        highlight.shadowRadius = 10
        highlight.shadowOffset = .zero

        // Icon-colour glow: a wide, soft radial wash centred on the hovered icon that
        // bleeds across the ring (no hard segment edges), clipped to the ring itself.
        let useGlow = config.highlightStyle == .iconGlow
        highlight.isHidden = useGlow
        glowFill.isHidden = !useGlow
        glowHalo.isHidden = true
        let midR0 = (R + r) / 2
        let top = CGPoint(x: c.x, y: c.y + midR0)
        let reach = n <= 1 ? R * 2 : max(R - r, 50) * 1.15
        glowFill.frame = b
        glowFill.type = .radial
        glowFill.startPoint = CGPoint(x: top.x / b.width, y: top.y / b.height)
        glowFill.endPoint = CGPoint(x: (top.x + reach) / b.width, y: (top.y + reach) / b.height)
        glowFill.locations = [0, 0.18, 0.5, 1]
        glowMask.frame = b
        glowMask.path = ring
        glowMask.fillColor = NSColor.black.cgColor
        glowMask.strokeColor = nil
        glowHalo.frame = b
        glowHalo.shadowPath = glow
        glowHalo.shadowOpacity = isDark ? 0.55 : 0.4
        glowHalo.shadowRadius = 20
        glowHalo.shadowOffset = .zero
        glowColors = slots.map { slot in
            let found = slot.iconPath.flatMap { IconColor.dominant(path: $0) }
                ?? slot.icon.flatMap { IconColor.dominant(of: $0) }
            return found ?? (isDark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.45, alpha: 1))
        }

        // Icons and running dots.
        iconsLayer.frame = b
        iconsLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        iconLayers = []
        let midR = (R + r) / 2
        let base = min(CGFloat(config.iconSize), (R - r) - 14)
        let fg = (isDark ? NSColor.white : NSColor.black)
        for (i, item) in slots.enumerated() {
            let a = CGFloat.pi / 2 - CGFloat(i) * 2 * .pi / CGFloat(max(n, 1))
            let p = CGPoint(x: c.x + midR * cos(a), y: c.y + midR * sin(a))
            let l = CALayer()
            l.bounds = CGRect(x: 0, y: 0, width: base, height: base)
            l.position = p
            if let path = item.iconPath {
                l.contents = IconCache.layerContents(path, points: base * 1.2, scale: scale)
            } else if let icon = item.icon?.copy() as? NSImage {
                icon.size = NSSize(width: base * 1.2, height: base * 1.2)
                l.contents = icon.layerContents(forContentsScale: scale)
            }
            l.contentsScale = scale
            l.opacity = item.opacity
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = Float(config.iconShadow)
            l.shadowRadius = 5
            l.shadowOffset = CGSize(width: 0, height: -2)
            l.shouldRasterize = true          // cache icon + shadow as one bitmap
            l.rasterizationScale = scale * 1.35
            iconsLayer.addSublayer(l)
            iconLayers.append(l)

            if config.showRunningDot, item.dot {
                let d: CGFloat = 5
                let dot = CALayer()
                dot.frame = CGRect(x: p.x - d / 2, y: p.y - base / 2 - d - 3, width: d, height: d)
                dot.cornerRadius = d / 2
                dot.backgroundColor = fg.withAlphaComponent(0.85).cgColor
                iconsLayer.addSublayer(dot)
            }
        }

        // Name label in the middle.
        label.removeAllAnimations()
        label.frame = b
        label.opacity = 0
        labelText.contentsScale = scale
        if let m = idleMessage ?? (n == 0 ? "尚未加入項目" : nil) { setLabel(m); label.opacity = 1 }

        // Drop target in the hole.
        dropZone.frame = b
        let zr = max(r - 10, 10)
        dropZone.path = CGPath(ellipseIn: CGRect(x: c.x - zr, y: c.y - zr, width: zr * 2, height: zr * 2), transform: nil)
        dropZone.lineWidth = 2
        dropZone.lineDashPattern = [7, 6]
        dropZone.isHidden = !dropZoneVisible
        dropHot = false
        styleDropZone()
        layoutCloseButton(center: c, outer: R)
    }

    private var dropHot = false

    private func styleDropZone() {
        let fg = isDark ? NSColor.white : NSColor.black
        let accent = config.highlightColor
        dropZone.fillColor = (dropHot ? accent.withAlphaComponent(0.38) : fg.withAlphaComponent(0.16)).cgColor
        dropZone.strokeColor = (dropHot ? accent : fg.withAlphaComponent(0.45)).cgColor
    }

    /// Lights the drop target up while the dragged file is over it.
    func setDropHot(_ hot: Bool) {
        guard hot != dropHot else { return }
        dropHot = hot
        styleDropZone()
    }

    /// Puts a status line in the middle (progress, result).
    func showMessage(_ text: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        idleMessage = text
        if selected == nil {
            setLabel(text)
            label.removeAnimation(forKey: "fade")
            label.opacity = 1
        }
        CATransaction.commit()
    }

    // MARK: Drag destination

    private func point(_ sender: NSDraggingInfo) -> CGPoint { convert(sender.draggingLocation, from: nil) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation?(point(sender)) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation?(point(sender)) ?? []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        return onDrop?(urls, point(sender)) ?? false
    }

    private func setLabel(_ text: String) {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: isDark ? NSColor.white : NSColor.black,
        ]
        let maxW = innerRadius * 2 - 48
        // CATextLayer draws nothing at all when an attributed string has to be truncated,
        // so long names (e.g. "Adobe Illustrator 2027 (Beta)") are shortened here instead.
        var str = NSAttributedString(string: text, attributes: attrs)
        if str.size().width + 2 > maxW {
            let chars = Array(text)
            var keep = chars.count - 1
            while keep > 1 {
                let head = keep - keep / 2, tail = keep / 2
                let t = String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
                str = NSAttributedString(string: t, attributes: attrs)
                if str.size().width + 2 <= maxW { break }
                keep -= 1
            }
        }
        let textW = max(min(ceil(str.size().width) + 2, maxW), 10)
        let h = ceil(str.size().height)
        labelText.string = str
        labelText.alignmentMode = .center
        labelText.truncationMode = .none
        labelText.frame = CGRect(x: (c.x - textW / 2).rounded(), y: (c.y - h / 2).rounded(), width: textW, height: h)
        // The pill is the label layer's own background, sized through a sublayer-free mask-less frame.
        let pill = labelText.frame.insetBy(dx: -13, dy: -7)
        label.frame = pill
        labelText.frame = CGRect(x: 13, y: 7, width: textW, height: h)
        label.cornerRadius = pill.height / 2
        if config.backdropStyle != .none {
            // The background is already blurred or dimmed: plain text with a soft shadow reads fine.
            label.backgroundColor = nil
            label.borderWidth = 0
            labelText.shadowColor = (isDark ? NSColor.black : NSColor.white).cgColor
            labelText.shadowOpacity = isDark ? 0.75 : 0.9
            labelText.shadowRadius = 4
            labelText.shadowOffset = CGSize(width: 0, height: isDark ? -1 : 0)
        } else {
            label.backgroundColor = (isDark ? NSColor(white: 0.08, alpha: 0.78) : NSColor(white: 1, alpha: 0.82)).cgColor
            label.borderWidth = 1
            label.borderColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.14).cgColor
            labelText.shadowOpacity = 0
        }
    }

    // MARK: Motion

    private func fade(_ l: CALayer, to: Float, animated: Bool, duration: CFTimeInterval = 0.14) {
        let from = l.presentation()?.opacity ?? l.opacity
        l.opacity = to
        l.removeAnimation(forKey: "fade")
        guard animated, from != to else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        l.add(a, forKey: "fade")
    }

    func setSelected(_ new: Int?, animated: Bool) {
        let n = slots.count
        let new = new.flatMap { $0 < n ? $0 : nil }
        guard new != selected else { return }
        let old = selected
        selected = new

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // Icons: the selected one swells, the previous one settles back.
        for (i, l) in iconLayers.enumerated() where i == old || i == new {
            let s: CGFloat = (i == new) ? 1.16 : 1
            let from = l.presentation()?.value(forKeyPath: "transform.scale") ?? l.value(forKeyPath: "transform.scale")
            l.setValue(s, forKeyPath: "transform.scale")
            l.removeAnimation(forKey: "scale")
            if animated { l.add(spring("transform.scale", from: from, to: s, stiffness: 420, damping: 24), forKey: "scale") }
        }

        // Highlight: glide round the ring the short way.
        if let new {
            let step = 2 * CGFloat.pi / CGFloat(max(n, 1))
            let target = -CGFloat(new) * step
            if old == nil || !animated || n <= 1 {
                highlightHost.removeAnimation(forKey: "rot")
                angle = target
                highlightHost.setValue(angle, forKeyPath: "transform.rotation.z")
            } else {
                var d = (target - angle).truncatingRemainder(dividingBy: 2 * .pi)
                if d > .pi { d -= 2 * .pi }
                if d < -.pi { d += 2 * .pi }
                let to = angle + d
                var from = (highlightHost.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? angle
                from += ((angle - from) / (2 * .pi)).rounded() * 2 * .pi   // undo the ±π wrap
                angle = to
                highlightHost.setValue(to, forKeyPath: "transform.rotation.z")
                highlightHost.add(spring("transform.rotation.z", from: from, to: to, stiffness: 340, damping: 27), forKey: "rot")
            }
            if config.highlightStyle == .iconGlow, new < glowColors.count {
                setGlowColor(glowColors[new], animated: animated && old != nil)
            }
            fade(highlightHost, to: highlightOpacity, animated: animated)
        } else {
            fade(highlightHost, to: 0, animated: animated)
        }

        // Label.
        if let new, config.showNames || idleMessage != nil {
            setLabel(slots[new].name)
            if animated, old != nil {
                let t = CATransition()
                t.type = .fade
                t.duration = 0.1
                label.add(t, forKey: "swap")
            }
            fade(label, to: 1, animated: animated)
        } else if let m = idleMessage {
            setLabel(m)
            fade(label, to: 1, animated: animated)
        } else if n > 0 {
            fade(label, to: 0, animated: animated)
        }
    }

    private func setGlowColor(_ color: NSColor, animated: Bool) {
        let core = isDark ? 0.8 : 0.7
        let colors = [color.withAlphaComponent(core).cgColor,
                      color.withAlphaComponent(core * 0.7).cgColor,
                      color.withAlphaComponent(core * 0.25).cgColor,
                      color.withAlphaComponent(0).cgColor]
        let fromColors = glowFill.presentation()?.colors ?? glowFill.colors
        let fromShadow = glowHalo.presentation()?.shadowColor ?? glowHalo.shadowColor
        glowFill.colors = colors
        glowHalo.shadowColor = color.cgColor
        guard animated, fromColors != nil else { return }
        let a = CABasicAnimation(keyPath: "colors")
        a.fromValue = fromColors
        a.toValue = colors
        a.duration = 0.18
        glowFill.add(a, forKey: "colors")
        let b = CABasicAnimation(keyPath: "shadowColor")
        b.fromValue = fromShadow
        b.toValue = color.cgColor
        b.duration = 0.18
        glowHalo.add(b, forKey: "shadowColor")
    }

    /// Icons bloom outwards, slightly staggered, when the wheel appears.
    func playAppear() {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let t0 = CACurrentMediaTime()
        for (i, l) in iconLayers.enumerated() {
            let p = l.position
            let start = CGPoint(x: c.x + (p.x - c.x) * 0.72, y: c.y + (p.y - c.y) * 0.72)
            let move = spring("position", from: NSValue(point: start), to: NSValue(point: p), stiffness: 300, damping: 22)
            let grow = spring("transform.scale", from: 0.55, to: 1, stiffness: 300, damping: 22)
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = l.opacity
            appear.duration = 0.12
            let g = CAAnimationGroup()
            g.animations = [move, grow, appear]
            g.duration = max(move.duration, grow.duration)
            g.beginTime = t0 + Double(i) * 0.014
            g.fillMode = .backwards
            l.add(g, forKey: "appear")
        }
    }
}

// MARK: - Controller

final class WheelController {
    private let store = Store.shared
    private let panel: WheelPanel
    private let shadowView = NSView()
    private let shadowLayer = CALayer()
    private let shadowMask = CAShapeLayer()
    private let effect = NSVisualEffectView()
    private var glass: NSView?
    private let view = WheelView()
    private(set) var isVisible = false
    /// The live preview from the settings window: icons can be dragged to reorder.
    private(set) var previewing = false
    private var previewTimer: Timer?
    private let backdrop = BackdropBlur()
    private var center = CGPoint.zero
    private var generation = 0

    /// normal: launcher. dragging: shown during a file drag. choosing: a file was dropped,
    /// the ring lists formats and stays open. working: converting.
    enum Mode { case normal, dragging, choosing, working }
    private(set) var mode = Mode.normal
    private var items: [Item] = []
    private var formats: [TargetFormat] = []
    private var pendingURLs: [URL] = []
    /// Everything that was dropped (ZIP takes all of it, even files that can't be converted).
    private var droppedURLs: [URL] = []
    private var origin: CGPoint?
    /// When the wheel last entered a mode that keeps it open by itself.
    private(set) var stickySince: TimeInterval = 0
    var isSticky: Bool { mode == .choosing || mode == .working }

    init() {
        panel = WheelPanel(contentRect: NSRect(x: 0, y: 0, width: wheelCanvas, height: wheelCanvas),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let container = NSView(frame: panel.contentLayoutRect)
        container.wantsLayer = true
        shadowView.wantsLayer = true
        shadowView.frame = container.bounds
        shadowView.autoresizingMask = [.width, .height]
        effect.blendingMode = .behindWindow
        effect.state = .active
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(shadowView)
        container.addSubview(effect)
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.wantsLayer = true
            container.addSubview(g)
            glass = g
        }
        container.addSubview(view)
        panel.contentView = container
        view.onClick = { [weak self] in
            guard let self, !self.previewing else { return }
            self.commit()
        }
        view.onReorder = { [weak self] from, to in self?.moveItem(from: from, to: to) }
        view.onClose = { AppState.shared.previewing = false }
        view.dragOperation = { [weak self] p in self?.dragOperation(at: p) ?? [] }
        view.onDrop = { [weak self] urls, p in self?.handleDrop(urls, at: p) ?? false }
    }

    private func currentItems() -> [Item] {
        let c = store.config
        switch c.mode {
        case .items:
            return c.items
        case .running:
            let me = Bundle.main.bundleIdentifier
            return NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != me }
                .compactMap { $0.bundleURL?.path }
                .map { Item(path: $0) }
        }
    }

    private func applyConfig(reposition: Bool = false) {
        var c = store.config
        if c.style != .solid { c.style = glass != nil ? .glass : .frosted }
        let size = min(CGFloat(c.size), wheelMaxSize)
        let full = wheelCanvas
        let off = (full - size) / 2
        let appearance: NSAppearance?
        switch c.theme {
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .light: appearance = NSAppearance(named: .aqua)
        case .system: appearance = nil
        }
        panel.appearance = appearance
        let effective = appearance ?? NSApp.effectiveAppearance
        let dark = effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        view.isDark = dark
        view.config = c
        switch mode {
        case .normal, .dragging:
            items = currentItems()
            let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
            view.slots = items.map { item in
                WheelSlot(name: item.name, iconPath: item.path, opacity: item.exists ? 1 : 0.45,
                          dot: IconCache.bundleID(item.path).map(running.contains) ?? false)
            }
        case .choosing:
            view.slots = formats.map { WheelSlot(name: $0.title, icon: Converter.icon(for: $0.ext)) }
        case .working:
            view.slots = []
        }
        view.dropZoneVisible = mode == .dragging
        view.canReorder = previewing && mode == .normal && c.mode == .items
        view.showsCloseButton = previewing

        // Where to put it.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        var origin: CGPoint
        if !reposition, let kept = self.origin {
            origin = kept   // stay put while the wheel is on screen
        } else {
        switch c.position {
        case .screenCenter:
            origin = CGPoint(x: screen.frame.midX - size / 2, y: screen.frame.midY - size / 2)
        case .atCursor:
            let vf = screen.visibleFrame
            origin = CGPoint(x: min(max(mouse.x - size / 2, vf.minX), vf.maxX - size),
                             y: min(max(mouse.y - size / 2, vf.minY), vf.maxY - size))
        }
        origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        }
        self.origin = origin
        let frame = NSRect(x: origin.x - off, y: origin.y - off, width: full, height: full)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        center = CGPoint(x: origin.x + size / 2, y: origin.y + size / 2)

        let R = size / 2, r = max(R - CGFloat(c.thickness), 24)
        let ringFrame = NSRect(x: off, y: off, width: size, height: size)
        let local = CGPoint(x: R, y: R)

        // Drop shadow under the ring.
        // It is cut out where the ring itself is, so it never darkens the see-through material.
        if let host = shadowView.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let mid = CGPoint(x: full / 2, y: full / 2)
            let canvas = CGRect(x: 0, y: 0, width: full, height: full)
            if shadowLayer.superlayer == nil { host.addSublayer(shadowLayer) }
            shadowLayer.frame = canvas
            shadowLayer.shadowPath = ringCGPath(center: mid, outer: R, inner: r)
            shadowLayer.shadowColor = NSColor.black.cgColor
            shadowLayer.shadowOpacity = Float(c.ringShadow) * (dark ? 1 : 0.6)
            shadowLayer.shadowRadius = 14
            shadowLayer.shadowOffset = CGSize(width: 0, height: -5)
            let cut = CGMutablePath()
            cut.addRect(canvas)
            cut.addPath(ringCGPath(center: mid, outer: R - 0.5, inner: r + 0.5))
            shadowMask.frame = canvas
            shadowMask.path = cut
            shadowMask.fillRule = .evenOdd
            host.mask = shadowMask
            CATransaction.commit()
        }

        // Frosted blur, masked to the ring.
        effect.isHidden = c.style != .frosted
        effect.frame = ringFrame
        effect.material = .popover
        if c.style == .frosted { effect.maskImage = NSImage(size: ringFrame.size, flipped: false) { _ in
            NSColor.black.setFill()
            WheelView.ringPath(center: local, outer: R, inner: r).fill()
            return true
        } }

        if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView {
            g.isHidden = c.style != .glass
            if c.style == .glass {
                g.frame = ringFrame
                g.cornerRadius = R
                g.style = .clear
                g.tintColor = c.backgroundDepth < 0.005 ? nil
                    : (dark ? NSColor.black : NSColor.white).withAlphaComponent(CGFloat(c.backgroundDepth))
                let mask = CAShapeLayer()
                mask.frame = CGRect(origin: .zero, size: ringFrame.size)
                mask.path = ringCGPath(center: local, outer: R, inner: r)
                g.layer?.mask = mask
            }
        }

        view.rebuild()
    }

    func show(preview: Bool = false, dragging: Bool = false) {
        mode = dragging ? .dragging : .normal
        previewing = preview
        Log.write("show dragging=\(dragging)")
        view.idleMessage = dragging ? "放到中間轉換格式" : nil
        applyConfig(reposition: true)
        isVisible = true
        generation += 1
        // The window is larger than the ring and mostly transparent, so it must not
        // swallow clicks meant for whatever is underneath. trackMouse() turns clicks
        // back on only while the pointer is over the ring; the preview never takes clicks.
        // During a file drag the whole wheel has to accept the drop instead.
        panel.ignoresMouseEvents = !dragging
        previewTimer?.invalidate()
        previewTimer = nil
        if preview {
            // The panel is mostly transparent: take the mouse only while it is over the ring,
            // so the settings window underneath stays clickable.
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.previewMouseTick() }
            RunLoop.main.add(t, forMode: .common)
            previewTimer = t
        }
        let c = store.config
        // Not in the settings preview: it would hide the settings window being edited.
        showBackdrop(animate: c.animate)
        if !preview, !dragging, c.position == .screenCenter, c.moveCursorToCenter {
            let primaryH = NSScreen.screens[0].frame.height
            CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primaryH - center.y))
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        if c.animate {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            view.playAppear()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private var refreshPending = false

    /// Coalesces bursts of setting changes (slider drags) into one update per run-loop turn.
    func setNeedsRefresh() {
        guard isVisible, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    /// Re-reads settings while the wheel is on screen (used by the live preview).
    func refresh() {
        guard isVisible else { return }
        let sel = view.selected
        applyConfig()
        view.setSelected(sel, animated: false)
        if previewing { showBackdrop(animate: false) }   // background sliders update live
    }

    /// The settings window, if it is open (the live preview keeps it sharp, above the blur).
    private var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) && $0.title != "" }
    }

    private func showBackdrop(animate: Bool) {
        let c = store.config
        guard c.backdropStyle != .none else { backdrop.hide(animate: false); return }
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main ?? NSScreen.screens[0]
        let look = BackdropBlur.Look(style: c.backdropStyle, strength: c.backdropStrength, radius: c.backdropRadius,
                                     saturation: c.backdropSaturation, grain: c.backdropGrain,
                                     tint: c.backdropTintHex.flatMap { NSColor(hex: $0) },
                                     tintOpacity: c.backdropTintOpacity)
        // In the settings preview the background goes *under* the settings window, so you can
        // tune it by eye while the controls stay readable.
        backdrop.show(on: screen, look: look, dark: view.isDark, animate: animate,
                      below: previewing ? settingsWindow : nil)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        previewing = false
        previewTimer?.invalidate()
        previewTimer = nil
        Log.write("hide (was \(mode))")
        mode = .normal
        view.idleMessage = nil
        pendingURLs = []
        droppedURLs = []
        generation += 1
        let g = generation
        backdrop.hide(animate: store.config.animate)
        guard store.config.animate else {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g, !self.isVisible else { return }
            self.panel.orderOut(nil)
        })
    }

    func select(_ index: Int?) { view.setSelected(index, animated: false) }

    private func previewMouseTick() {
        guard isVisible, previewing else { return }
        let m = NSEvent.mouseLocation
        let d = hypot(m.x - center.x, m.y - center.y)
        let local = view.convert(panel.convertPoint(fromScreen: m), from: nil)
        let over = view.isDraggingIcon || (d <= view.outerRadius && d >= view.innerRadius)
            || view.isOverCloseButton(local)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
    }

    /// Drag-to-reorder in the preview: moves the item and saves the new order.
    private func moveItem(from: Int, to: Int) {
        var list = store.config.items
        guard store.config.mode == .items, from < list.count, to < list.count, from != to else { return }
        let item = list.remove(at: from)
        list.insert(item, at: to)
        store.config.items = list
        refresh()
        view.setSelected(nil, animated: false)
    }

    /// Called on every tick while visible.
    func trackMouse() {
        let n = view.slots.count
        guard isVisible else { return }
        let m = NSEvent.mouseLocation
        let dx = m.x - center.x, dy = m.y - center.y
        let dist = hypot(dx, dy)
        if mode == .dragging {
            view.setDropHot(dist < view.innerRadius)
        } else {
            let overRing = mode != .working && dist <= view.outerRadius && dist >= view.innerRadius
            if panel.ignoresMouseEvents == overRing { panel.ignoresMouseEvents = !overRing }
        }
        guard n > 0 else { return }
        var new: Int?
        // While dragging, the whole hole is the drop target, so nothing is highlighted there.
        let cfg = store.config
        let nearEdge = mode == .dragging ? view.innerRadius : max(view.innerRadius * CGFloat(cfg.deadZone), 10)
        let farEdge = cfg.cancelOutside ? view.outerRadius + CGFloat(cfg.outerTolerance) : .greatestFiniteMagnitude
        if dist >= nearEdge, dist <= farEdge {
            let step = 360.0 / Double(n)
            var t = 90.0 - atan2(Double(dy), Double(dx)) * 180 / .pi
            t = (t.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            new = Int((t + step / 2) / step) % n
        }
        if new != view.selected {
            view.setSelected(new, animated: store.config.animate)
            if let new { SoundPlayer.shared.hover(index: new, count: n) }
            if new != nil, store.config.haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    /// Opens the highlighted item (if any) and closes the wheel.
    func commit() {
        switch mode {
        case .choosing:
            if let i = view.selected, i < formats.count { startConversion(formats[i]) }
            return
        case .working:
            return
        case .normal, .dragging:
            break
        }
        let item = view.selected.flatMap { $0 < items.count ? items[$0] : nil }
        hide()
        guard let item, item.exists else { return }
        if item.isApp {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: item.url, configuration: cfg)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    // MARK: Drag & drop / conversion

    private func distance(_ p: CGPoint) -> CGFloat {
        hypot(p.x - view.bounds.midX, p.y - view.bounds.midY)
    }

    private func dragOperation(at p: CGPoint) -> NSDragOperation {
        guard isVisible, mode == .dragging else { return [] }
        let d = distance(p)
        if d < view.innerRadius { return .copy }                       // convert
        if d <= view.outerRadius, let i = view.selected, i < items.count, items[i].isApp { return .generic }  // open with
        return []
    }

    private func handleDrop(_ urls: [URL], at p: CGPoint) -> Bool {
        Log.write("drop \(urls.map { $0.lastPathComponent }) mode=\(mode) dist=\(Int(distance(p))) inner=\(Int(view.innerRadius))")
        guard isVisible, mode == .dragging else { return false }
        let d = distance(p)
        if d < view.innerRadius { return beginChoosing(urls) }
        if d <= view.outerRadius, let i = view.selected, i < items.count, items[i].isApp, items[i].exists {
            let app = items[i].url
            hide()
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return false
    }

    /// Turns the launcher into a drop target when a file drag starts while it is up.
    func enterDragging() {
        guard isVisible, mode == .normal else { return }
        mode = .dragging
        Log.write("launcher -> drop target")
        view.idleMessage = "放到中間轉換格式"
        panel.ignoresMouseEvents = false
        applyConfig()
    }

    /// Switches the ring to the formats the dropped files can be converted to.
    @discardableResult
    func beginChoosing(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        droppedURLs = urls
        if urls.allSatisfy(Archiver.isArchive) {
            // Archives: offer to extract them.
            pendingURLs = urls
            // One archive can also be looked into first.
            formats = urls.count == 1 ? [Archiver.extractFormat, Archiver.previewFormat] : [Archiver.extractFormat]
        } else if let kind = urls.lazy.compactMap({ Converter.kind(of: $0) }).first {
            // Mixed drops: keep the files of the same kind as the first convertible one.
            pendingURLs = urls.filter { Converter.kind(of: $0) == kind }
            formats = Converter.targets(for: kind, sources: pendingURLs) + [Archiver.compressFormat]
        } else {
            // Folders and anything else can still be zipped.
            pendingURLs = urls
            formats = [Archiver.compressFormat]
        }
        mode = .choosing
        stickySince = ProcessInfo.processInfo.systemUptime
        let count = pendingURLs.count
        view.idleMessage = count > 1 ? "\(count) 個檔案 · 選格式" : "選擇格式 · Esc 取消"
        panel.ignoresMouseEvents = true
        applyConfig()
        if store.config.animate { view.playAppear() }
        return true
    }

    private func startConversion(_ format: TargetFormat) {
        if format.ext == Archiver.compressKey { return chooseArchiveFormat() }
        if Archiver.isArchiveFormat(format.ext) { return startArchiving(compressAs: format.ext) }
        if format.ext == Archiver.extractKey { return startArchiving(compressAs: nil) }
        if format.ext == Archiver.previewKey, let url = pendingURLs.first {
            hide()
            ArchivePreviewWindows.shared.show(url)
            return
        }
        let urls = pendingURLs
        Log.write("convert \(urls.count) file(s) -> \(format.ext)")
        mode = .working
        view.idleMessage = "轉換中…"
        panel.ignoresMouseEvents = true
        applyConfig()
        let g = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var done = 0
            var failure: String?
            for (i, url) in urls.enumerated() {
                if urls.count > 1 {
                    DispatchQueue.main.async {
                        guard let self, self.generation == g else { return }
                        self.view.showMessage("轉換中 \(i + 1)/\(urls.count)…")
                    }
                }
                do {
                    _ = try Converter.convert(url, to: format.ext)
                    done += 1
                } catch {
                    failure = error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                if let failure, done == 0 {
                    self.finish("失敗：\(failure)", after: 3.5)
                } else if failure != nil {
                    self.finish("完成 \(done)/\(urls.count)，其餘失敗", after: 3.5)
                } else {
                    self.finish(urls.count > 1 ? "完成 \(done) 個 → \(format.ext.uppercased())" : "完成 → \(format.ext.uppercased())", after: 1.4)
                }
            }
        }
    }

    /// Zips everything that was dropped into one archive, or extracts each dropped archive.
    /// Second level of "壓縮…": the ring switches to the archive formats.
    private func chooseArchiveFormat() {
        formats = Archiver.archiveFormats
        stickySince = ProcessInfo.processInfo.systemUptime
        view.idleMessage = "選擇壓縮格式 · Esc 取消"
        applyConfig()
        if store.config.animate { view.playAppear() }
    }

    private func startArchiving(compressAs ext: String?) {
        let zip = ext != nil
        let urls = zip ? droppedURLs : pendingURLs
        Log.write("\(ext ?? "extract") \(urls.count) item(s)")
        mode = .working
        view.idleMessage = zip ? "壓縮中…" : "解壓縮中…"
        panel.ignoresMouseEvents = true
        applyConfig()
        let g = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var done = 0
            var failure: String?
            if zip {
                do { _ = try Archiver.compress(urls, as: ext ?? "zip"); done = 1 } catch { failure = error.localizedDescription }
            } else {
                for (i, url) in urls.enumerated() {
                    if urls.count > 1 {
                        DispatchQueue.main.async {
                            guard let self, self.generation == g else { return }
                            self.view.showMessage("解壓縮中 \(i + 1)/\(urls.count)…")
                        }
                    }
                    do { _ = try Archiver.extract(url); done += 1 } catch { failure = error.localizedDescription }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                if let failure, done == 0 {
                    self.finish("失敗：\(failure)", after: 3.5)
                } else if failure != nil {
                    self.finish("完成 \(done)/\(urls.count)，其餘失敗", after: 3.5)
                } else if zip {
                    let name = (ext ?? "zip").uppercased()
                    self.finish(urls.count > 1 ? "已壓縮 \(urls.count) 個項目 → \(name)" : "已壓縮 → \(name)", after: 1.4)
                } else {
                    self.finish(urls.count > 1 ? "已解壓縮 \(done) 個檔案" : "已解壓縮", after: 1.4)
                }
            }
        }
    }

    /// Shows a final message in the middle, then closes the wheel.
    private func finish(_ message: String, after delay: TimeInterval) {
        Log.write("finish: \(message)")
        mode = .working
        view.idleMessage = message
        panel.ignoresMouseEvents = true
        applyConfig()
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == g else { return }
            self.hide()
        }
    }
}

// MARK: - Trigger

/// Shows the wheel either while a set of modifier keys is held (watched by
/// polling) or from a modifiers + key hotkey. Neither needs Accessibility or
/// Input Monitoring permission.
final class TriggerMonitor {
    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command, .function]
    private static let hotKeyMods: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    private let wheel: WheelController
    private let store = Store.shared
    private var timer: Timer?
    private var heldSince: TimeInterval?
    private var blocked = false
    private var shownAt: TimeInterval = 0
    var suspended = false { didSet { syncHotKey() } }
    /// Replaceable so the hold/release flow can be exercised without real key presses.
    var flagsProvider: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    private var activity: NSObjectProtocol?
    private let hotKey = HotKey()
    private var hotKeyDown = false
    private var registered: String?
    private var bag: AnyCancellable?
    private var fast = false
    // File-drag detection: the drag pasteboard changes when a drag starts.
    private let dragBoard = NSPasteboard(name: .drag)
    private var buttonWasDown = false
    private var dragCountAtDown = 0
    private var dragEndedAt: TimeInterval?

    /// True while the user is dragging files (from Finder or anywhere else).
    private var fileDragActive: Bool {
        guard store.config.dragToConvert, buttonWasDown,
              dragBoard.types?.contains(.fileURL) ?? false else { return false }
        // Either the drag pasteboard was rewritten since the button went down, or the pointer
        // has clearly travelled with the button held (covers a drag we noticed late).
        let m = NSEvent.mouseLocation
        return dragBoard.changeCount != dragCountAtDown || hypot(m.x - downAt.x, m.y - downAt.y) > 6
    }
    private var downAt = CGPoint.zero
    private var sawMouseDown = false

    init(wheel: WheelController) {
        self.wheel = wheel
        // Keep the polling timer responsive: without this, App Nap throttles a
        // windowless background app and the wheel shows up late or not at all.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Watching the trigger keys")
        // Where the system delivers modifier changes, react immediately as well.
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] _ in self?.tick() }
        hotKey.onPress = { [weak self] in self?.hotKeyPressed() }
        hotKey.onRelease = { [weak self] in self?.hotKeyReleased() }
        bag = store.$config.receive(on: RunLoop.main).sink { [weak self] _ in self?.syncHotKey() }
        syncHotKey()
        setRate(30)
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func setRate(_ hz: Double) {
        timer?.invalidate()
        fast = hz > 30
        let t = Timer(timeInterval: 1 / hz, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.2 / hz
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func secondsSinceKeyDown() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    // MARK: Hotkey (modifiers + key)

    private func syncHotKey() {
        let c = store.config
        var want: String?
        if !suspended, let k = c.keyCode { want = "\(k)/\(c.modifiers)" }
        if want == registered { return }
        hotKey.unregister()
        registered = nil
        var failed = false
        if want != nil, let k = c.keyCode {
            let mods = NSEvent.ModifierFlags(rawValue: c.modifiers).intersection(Self.hotKeyMods)
            if hotKey.register(keyCode: k, modifiers: mods) {
                registered = want
            } else {
                failed = true
            }
        }
        if !suspended, AppState.shared.hotKeyFailed != failed { AppState.shared.hotKeyFailed = failed }
    }

    private func hotKeyPressed() {
        guard !suspended, !wheel.isVisible, !store.config.frontmostIsIgnored else { return }
        hotKeyDown = true
        shownAt = now
        wheel.show(dragging: fileDragActive)
        setRate(60)
    }

    private func hotKeyReleased() {
        guard hotKeyDown else { return }
        hotKeyDown = false
        shownAt = now
        guard wheel.isVisible, wheel.mode == .normal else { return }
        let target = NSEvent.ModifierFlags(rawValue: store.config.modifiers).intersection(Self.hotKeyMods)
        // No modifiers to keep holding (or they are already up): the key release picks.
        if target.isEmpty || !flagsProvider().isSuperset(of: target) {
            wheel.commit()
            reset()
        }
    }

    // MARK: Polling

    private func tick() {
        if suspended { return }
        let c = store.config
        let flags = flagsProvider().intersection(Self.relevant)

        let down = NSEvent.pressedMouseButtons & 1 != 0
        if down && !buttonWasDown {
            dragCountAtDown = dragBoard.changeCount
            downAt = NSEvent.mouseLocation
        }
        buttonWasDown = down

        // Converting: the wheel stays up on its own; any key press cancels the format choice.
        if wheel.isVisible, wheel.isSticky {
            if wheel.mode == .choosing, secondsSinceKeyDown() < now - wheel.stickySince {
                wheel.hide()
                reset()
            } else {
                wheel.trackMouse()
            }
            return
        }
        // Shown during a file drag: stays for as long as the drag lasts, keys held or not.
        if wheel.isVisible, wheel.mode == .dragging {
            if down {
                dragEndedAt = nil
                wheel.trackMouse()
            } else if let t = dragEndedAt {
                // Give the drop a moment to arrive before deciding it went elsewhere.
                if now - t > 0.4 { wheel.hide(); reset() }
            } else {
                dragEndedAt = now
            }
            return
        }
        if !wheel.isVisible, fast { reset() }

        // Wheel already up as a launcher and the user starts dragging a file: become a drop target.
        if wheel.isVisible, wheel.mode == .normal, fileDragActive {
            dragEndedAt = nil
            wheel.enterDragging()
            return
        }

        if wheel.isVisible {
            let target = NSEvent.ModifierFlags(rawValue: c.modifiers)
                .intersection(c.keyCode == nil ? Self.relevant : Self.hotKeyMods)
            if hotKeyDown || (c.keyCode != nil && target.isEmpty) {
                wheel.trackMouse()   // the key release decides
            } else if !flags.isSuperset(of: target) {
                wheel.commit()
                reset()
            } else if secondsSinceKeyDown() < now - shownAt {
                // Any key press while the wheel is up cancels it.
                wheel.hide()
                reset()
                blocked = true
            } else {
                wheel.trackMouse()
            }
            return
        }

        guard c.keyCode == nil else { return }
        let target = NSEvent.ModifierFlags(rawValue: c.modifiers).intersection(Self.relevant)
        guard !target.isEmpty, flags == target else {
            heldSince = nil
            blocked = false
            sawMouseDown = false
            return
        }
        if blocked { return }
        guard let start = heldSince else {
            heldSince = now
            return
        }
        // Part of an ordinary shortcut: stay out of the way.
        if secondsSinceKeyDown() < now - start {
            blocked = true
            return
        }
        let dragging = fileDragActive
        // Button held but no file drag (yet): wait. It may still turn into one once the
        // pointer moves; if the button comes up without one, it was a modified click.
        if NSEvent.pressedMouseButtons != 0 && !dragging {
            if !sawMouseDown {
                Log.write("keys held with button down, no file drag yet: types=\(dragBoard.types?.map { $0.rawValue } ?? []) count=\(dragBoard.changeCount) atDown=\(dragCountAtDown)")
            }
            sawMouseDown = true
            return
        }
        if sawMouseDown && !dragging {
            blocked = true
            return
        }
        if now - start >= c.holdDelay {
            if c.frontmostIsIgnored {
                blocked = true
                return
            }
            shownAt = now
            dragEndedAt = nil
            wheel.show(dragging: dragging)
            setRate(60)
        }
    }

    private func reset() {
        heldSince = nil
        blocked = false
        hotKeyDown = false
        dragEndedAt = nil
        setRate(30)
    }
}
