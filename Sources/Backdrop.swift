import AppKit

/// Full-screen layer shown behind the wheel, so whatever is open recedes while the ring is up.
/// Purely visual: it never takes the mouse.
///
/// The adjustable blur uses Core Animation's backdrop layer (what NSVisualEffectView is built on,
/// and what apps like Monocle use): a live blur of everything behind the window, with a radius we
/// choose and a saturation boost, no screen-recording permission needed. If the class is ever
/// missing, the system frosted view stands in.
final class BackdropBlur {
    private let panel: NSPanel
    private let effect = NSVisualEffectView()
    private let live = NSView()
    private var backdropLayer: CALayer?
    private let tint = NSView()
    private let grain = NSView()
    private var generation = 0

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Just under the wheel's own panel.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        effect.blendingMode = .behindWindow
        effect.material = .fullScreenUI
        effect.state = .active
        let root = NSView()
        for v in [effect, live, tint, grain] {
            v.autoresizingMask = [.width, .height]
            v.wantsLayer = true
            root.addSubview(v)
        }
        if let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type {
            let l = cls.init()
            l.setValue(true, forKey: "windowServerAware")   // sample the windows behind, not just our own
            l.setValue(1.0, forKey: "scale")
            live.layer?.addSublayer(l)
            backdropLayer = l
        }
        grain.layer?.backgroundColor = NSColor(patternImage: Self.noiseTile).cgColor
        panel.contentView = root
    }

    private static func filter(_ type: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let sel = NSSelectorFromString("filterWithType:")
        guard cls.responds(to: sel) else { return nil }
        return cls.perform(sel, with: type)?.takeUnretainedValue() as? NSObject
    }

    struct Look {
        var style: BackdropStyle
        var strength: Double     // system blur thickness / dimming amount, 0…1
        var radius: Double       // live blur radius, points
        var saturation: Double   // 1 = unchanged
        var grain: Double        // 0…1
        var tint: NSColor?       // nil = no colour wash
        var tintOpacity: Double  // 0…1
    }

    /// `below`: put the layer at normal window level just under that window (settings preview)
    /// instead of over everything.
    func show(on screen: NSScreen, look: Look, dark: Bool, animate: Bool, below window: NSWindow? = nil) {
        guard look.style != .none else { hide(animate: false); return }
        generation += 1
        panel.setFrame(screen.frame, display: false)
        let bounds = panel.contentView?.bounds ?? .zero
        for v in [effect, live, tint, grain] { v.frame = bounds }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer?.frame = bounds
        CATransaction.commit()
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        let useLive = look.style == .snapshot && backdropLayer != nil
            && configureLive(radius: look.radius, saturation: look.saturation)
        effect.isHidden = !(look.style == .blur || (look.style == .snapshot && !useLive))
        live.isHidden = !useLive

        let k = CGFloat(min(max(look.strength, 0), 1))
        var target: CGFloat = 1
        var veil: NSColor
        switch look.style {
        case .dim:
            veil = NSColor.black.withAlphaComponent(0.65)   // dimming is always dark, whatever the theme
            target = k
        case .blur:
            veil = (dark ? NSColor.black : NSColor.white).withAlphaComponent(dark ? 0.18 : 0.12)
            target = k
        default:   // live blur: always fully on, the radius sets how strong it is
            veil = (dark ? NSColor.black : NSColor.white).withAlphaComponent(dark ? 0.12 : 0.08)
        }
        // An optional colour wash, like Monocle's tint, over the neutral veil.
        if let t = look.tint, look.tintOpacity > 0.01 {
            veil = t.withAlphaComponent(max(veil.alphaComponent, CGFloat(min(look.tintOpacity, 1)) * 0.55))
        }
        tint.layer?.backgroundColor = veil.cgColor
        grain.isHidden = look.grain < 0.01
        grain.alphaValue = min(1, CGFloat(min(max(look.grain, 0), 1)) / max(target, 0.1))

        if animate {
            panel.alphaValue = 0
            order(below: window)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = target
            }
        } else {
            panel.alphaValue = target
            order(below: window)
        }
    }

    private func order(below window: NSWindow?) {
        if let window {
            panel.level = window.level
            panel.order(.below, relativeTo: window.windowNumber)
        } else {
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
            panel.orderFrontRegardless()
        }
    }

    /// Gaussian blur + saturation on the backdrop layer. False if the private filters aren't there.
    private func configureLive(radius: Double, saturation: Double) -> Bool {
        guard let layer = backdropLayer, let blur = Self.filter("gaussianBlur") else { return false }
        blur.setValue(max(radius, 0.5), forKey: "inputRadius")
        blur.setValue(true, forKey: "inputNormalizeEdges")   // no dark fringe at the screen edges
        var filters: [NSObject] = [blur]
        if abs(saturation - 1) > 0.01, let sat = Self.filter("colorSaturate") {
            sat.setValue(saturation, forKey: "inputAmount")
            filters.append(sat)
        }
        layer.filters = filters
        return true
    }

    /// 256×256 tile of random grey speckles, tiled over the screen.
    private static let noiseTile: NSImage = {
        let side = 256
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 2, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceWhite, bytesPerRow: side * 2, bitsPerPixel: 16)!
        var rng: UInt32 = 0x2545F491
        let p = rep.bitmapData!
        for i in 0..<(side * side) {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
            let light = UInt8(truncatingIfNeeded: rng) > 127   // light or dark speck
            let alpha = UInt8(truncatingIfNeeded: rng >> 8) / 3    // 0…85
            p[i * 2] = light ? alpha : 0                          // premultiplied
            p[i * 2 + 1] = alpha
        }
        let img = NSImage(size: NSSize(width: side / 2, height: side / 2))   // @2x: fine grain on Retina
        img.addRepresentation(rep)
        return img
    }()

    func hide(animate: Bool) {
        guard panel.isVisible else { return }
        generation += 1
        let g = generation
        guard animate else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == g else { return }
            self.panel.orderOut(nil)
        })
    }
}
