import AppKit
import QuartzCore
import SwiftUI

/// The outline of the open panel and of the dropdowns comes out and folds away in Core Animation,
/// on the render server, not in SwiftUI frame by frame.
///
/// Coming out, the outline starts growing first (`CATransaction.flush`), and only then does SwiftUI
/// switch to the panel or the dropdown, laid out once at its final size; the outline cuts it out as
/// it grows, so no line of text wraps again on the way and the main thread doesn't draw the motion:
/// a dropdown comes down by itself, whatever the agents keep the main thread busy with. It springs
/// with `notchOpenSpring`, overshoot and all. Going, the outline starts shrinking (`Fold`), a
/// picture of what was out goes over it, and SwiftUI switches to the closed notch at once; the
/// picture fades out inside the outline. A click or a dropdown coming while it folds turns the
/// outline round where it is. A dropdown taking another's place and the open panel's own resizes
/// stay in SwiftUI.
@MainActor
final class NotchShell {
    static let shared = NotchShell()

    /// The notch's outline: a rect hanging from the top of the window, centred, with the radii of
    /// `NotchShape`.
    struct Outline: Equatable {
        var width: CGFloat
        var height: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    /// What colour the CA surface is: the dark look's black-to-navy, or one flat colour.
    var theme: NotchTheme = .dark {
        didSet { if theme != oldValue { applyTheme() } }
    }

    private weak var clipView: NSView?
    private weak var contentView: NSView?
    private let maskLayer = CAShapeLayer()
    private let surfaceLayer = CAGradientLayer()
    private let trimLayer = CAShapeLayer()
    private let shadowLayer = CAShapeLayer()
    private let snapshotLayer = CALayer()
    private var surfaceView: ShellLayerView?
    private var trimView: ShellLayerView?
    private var shadowView: ShellLayerView?
    private var snapshotView: ShellLayerView?

    /// Bumped by every new animation; an ending that finds it changed does nothing.
    private var generation = 0
    /// The move under way: what a new one picks up its speed from (`velocity`: the speed it
    /// started with, as a fraction of its travel per second).
    private var current: (start: CFTimeInterval, from: Outline, to: Outline, motion: Motion, velocity: Double)?
    private(set) var isAnimating = false
    /// The move under way takes the trim and the shadow with it (`Fold.edgeFades`).
    private var edgeFades = false

    // MARK: - Install

    /// Wraps the panel's SwiftUI view: a shadow under it, and a clip view holding the CA surface,
    /// the SwiftUI view, the picture of the panel a collapse fades out and the gold trim. The clip
    /// view takes the outline as its mask only while the outline moves.
    func install(in container: NSView, hosting: NSView) {
        container.wantsLayer = true
        let bounds = container.bounds

        let shadow = ShellLayerView(frame: bounds)
        shadow.autoresizingMask = [.width, .height]
        shadow.stage.addSublayer(shadowLayer)
        shadowLayer.fillColor = nil
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = Self.shadowOpacity
        shadowLayer.shadowRadius = 8
        shadowLayer.shadowOffset = .zero
        shadow.isHidden = true
        container.addSubview(shadow)

        let clip = ShellClipView(frame: bounds)
        clip.autoresizingMask = [.width, .height]
        clip.wantsLayer = true
        clip.outlineOnScreen = { [weak self] in self?.presentedPath }
        container.addSubview(clip)

        let surface = ShellLayerView(frame: bounds)
        surface.autoresizingMask = [.width, .height]
        surface.stage.addSublayer(surfaceLayer)
        surface.isHidden = true
        clip.addSubview(surface)

        let content = FlippedView(frame: bounds)
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        clip.addSubview(content)

        let snapshot = ShellLayerView(frame: bounds)
        snapshot.autoresizingMask = [.width, .height]
        snapshot.stage.addSublayer(snapshotLayer)
        snapshot.isHidden = true
        clip.addSubview(snapshot)

        let trim = ShellLayerView(frame: bounds)
        trim.autoresizingMask = [.width, .height]
        trim.stage.addSublayer(trimLayer)
        trimLayer.fillColor = nil
        trimLayer.strokeColor = NSColor(srgbRed: 0xb0 / 255, green: 0x8d / 255, blue: 0x4c / 255, alpha: 0.55).cgColor
        trimLayer.lineWidth = 1.6
        trim.isHidden = true
        clip.addSubview(trim)

        clipView = clip
        contentView = content
        surfaceView = surface
        trimView = trim
        shadowView = shadow
        snapshotView = snapshot
        applyTheme()
    }

    /// The surface is a dropdown's: one colour, as SwiftUI draws dropdowns, not the open panel's fade.
    private var dropdownSurface = false

    private func applyTheme() {
        surfaceLayer.colors = surfaceColors
    }

    private var surfaceColors: [CGColor] {
        if let flat = theme.surface {
            let color = NSColor(flat).cgColor
            return [color, color]
        }
        return dropdownSurface
            ? [NSColor.black.cgColor, NSColor.black.cgColor]
            : [NSColor.black.cgColor, NSColor(WhiteHouse.navy).cgColor]
    }

    // MARK: - Geometry

    private var bounds: CGRect { clipView?.bounds ?? .zero }

    /// `NotchShape.path(in:)` with the top edge drawn, as a CGPath with the same elements whatever
    /// the size and radii, so the render server can blend one outline into another.
    func path(_ outline: Outline) -> CGPath {
        let rect = CGRect(x: (bounds.width - outline.width) / 2, y: 0, width: outline.width, height: outline.height)
        let top = outline.top, bottom = outline.bottom
        let left = rect.minX + top, right = rect.maxX - top
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: rect.minY + top), control: CGPoint(x: left, y: rect.minY))
        p.addLine(to: CGPoint(x: left, y: rect.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: left + bottom, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        p.addLine(to: CGPoint(x: right - bottom, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - bottom), control: CGPoint(x: right, y: rect.maxY))
        p.addLine(to: CGPoint(x: right, y: rect.minY + top))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        p.closeSubpath()
        return p
    }

    // MARK: - Curves

    enum Motion {
        /// Coming out: SwiftUI's `spring(response:dampingFraction:)` in CA's terms.
        case spring(response: Double, damping: Double)
        /// Going: a `Fold`'s.
        case curve(duration: Double, c1: CGPoint, c2: CGPoint)
    }

    /// How something out goes away.
    struct Fold {
        let duration: Double
        let motion: Motion
        /// How the picture of it fades out inside the outline; the closed notch shows through as it goes.
        let picture: Motion
        /// Whether the gold trim and the shadow fade along, or stay until the outline is there.
        let edgeFades: Bool

        /// The open panel: `notchCloseAnimation`'s curve over the 0.25 s SwiftUI's 0.3 s collapse
        /// took on screen: it started late and caught up. On the render server the curve runs from
        /// the first frame.
        static let panel = Fold(
            duration: 0.25,
            motion: .curve(duration: 0.25, c1: CGPoint(x: 0.25, y: 0.8), c2: CGPoint(x: 0.35, y: 1)),
            picture: .curve(duration: 0.1, c1: .zero, c2: CGPoint(x: 1, y: 1)),
            edgeFades: false)
        /// A dropdown: slower and eased at both ends, everything on it fading all the way. On the
        /// panel's curve it lost 80% of its height in the first few frames and read as cut off.
        static let dropdown = Fold(
            duration: dropdownFoldDuration,
            motion: .curve(duration: dropdownFoldDuration, c1: CGPoint(x: 0.4, y: 0), c2: CGPoint(x: 0.2, y: 1)),
            picture: .curve(duration: dropdownFoldDuration, c1: CGPoint(x: 0.4, y: 0), c2: CGPoint(x: 0.2, y: 1)),
            edgeFades: true)
    }

    /// `notchOpenSpring`; with Reduce Motion on, the quieter spring `NotchViewModel` resizes
    /// dropdowns with then.
    static var openMotion: Motion {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .spring(response: 0.38, damping: 0.8)
            : .spring(response: 0.5, damping: 0.72)
    }

    private func animation(_ motion: Motion, keyPath: String, velocity: Double = 0) -> CABasicAnimation {
        switch motion {
        case let .spring(response, damping):
            let omega = 2 * Double.pi / response
            let spring = CASpringAnimation(keyPath: keyPath)
            spring.mass = 1
            spring.stiffness = omega * omega
            spring.damping = 2 * damping * omega
            spring.initialVelocity = velocity
            spring.duration = spring.settlingDuration
            return spring
        case let .curve(duration, c1, c2):
            let basic = CABasicAnimation(keyPath: keyPath)
            basic.duration = duration
            basic.timingFunction = CAMediaTimingFunction(controlPoints: Float(c1.x), Float(c1.y), Float(c2.x), Float(c2.y))
            return basic
        }
    }

    /// When the outline is within half a point of where it goes, for `distance` points of travel:
    /// then the CA layers can make way for SwiftUI's own without a visible step.
    private func visualEnd(_ motion: Motion, distance: CGFloat, velocity: Double = 0) -> Double {
        switch motion {
        case let .curve(duration, _, _):
            return duration
        case let .spring(response, damping):
            // The spring CA runs (unit travel, `velocity` to start with), stepped until it stays
            // within half a point of the end.
            let omega = 2 * Double.pi / response
            let d = max(Double(distance), 1)
            var x = 0.0, v = velocity, t = 0.0, lastOutside = 0.0
            let dt = 1.0 / 2400
            while t < 3 {
                v += (-omega * omega * (x - 1) - 2 * damping * omega * v) * dt
                x += v * dt
                t += dt
                if abs(1 - x) * d > 0.5 { lastOutside = t }
            }
            return lastOutside + 1.0 / 120
        }
    }

    /// How far along `motion` is at `t` seconds (0…1, a spring past 1 while it overshoots) and how
    /// fast that changes, per second.
    private func progress(_ motion: Motion, at t: Double, velocity v0: Double) -> (p: Double, v: Double) {
        switch motion {
        case let .curve(duration, c1, c2):
            guard t < duration else { return (1, 0) }
            let x = t / duration, h = 0.002
            let p = cubicBezierY(atX: x, c1: c1, c2: c2)
            let p2 = cubicBezierY(atX: min(1, x + h), c1: c1, c2: c2)
            return (p, (p2 - p) / h / duration)
        case let .spring(response, damping):
            // What is left of the travel, x, from x(0) = 1 and x'(0) = -v0.
            let omega = 2 * Double.pi / response
            if damping >= 1 {
                let e = exp(-omega * t)
                let b = omega - v0
                return (1 - (1 + b * t) * e, e * (v0 + omega * b * t))
            }
            let wd = omega * sqrt(1 - damping * damping)
            let e = exp(-damping * omega * t)
            let b = (damping * omega - v0) / wd
            let x = e * (cos(wd * t) + b * sin(wd * t))
            return (1 - x, e * (v0 * cos(wd * t) + (damping * omega * b + wd) * sin(wd * t)))
        }
    }

    /// The shadow at full strength, as SwiftUI draws it.
    private static let shadowOpacity: Float = 0.6

    /// Where the outline is on screen right now, mid-flight or at rest.
    private var presentedPath: CGPath? {
        maskLayer.presentation()?.path ?? maskLayer.path
    }

    // MARK: - Moving

    /// Moves the outline from `from` (or from wherever it is now, if it is moving) to `to`.
    /// `fadeAtLanding`: the closed notch will be idle, so the surface melts away over its last
    /// `IdleLandingFade.reach` points instead of leaving a black rim around the camera.
    /// `dropdown`: the outline is a dropdown's, whose surface is one colour.
    /// `edgeFades`: the trim and the shadow fade out on the way (`Fold`).
    /// `done` runs once the outline is (visually) there, unless another move came first.
    func move(from: Outline, to: Outline, motion: Motion, fadeAtLanding: Bool = false, dropdown: Bool = false,
              edgeFades: Bool = false, done: @escaping @MainActor () -> Void) {
        guard let clip = clipView else { done(); return }
        generation += 1
        let mine = generation
        let fromPath = isAnimating ? (presentedPath ?? path(from)) : path(from)
        let toPath = path(to)
        // Picking up a move under way keeps its speed, as SwiftUI's springs do: coming back
        // while it folds, the outline turns round instead of stopping dead and starting again.
        var from = from
        var velocity = 0.0
        let now = CACurrentMediaTime()
        if isAnimating, let current {
            let (p, v) = progress(current.motion, at: now - current.start, velocity: current.velocity)
            let height = current.from.height + (current.to.height - current.from.height) * p
            let width = current.from.width + (current.to.width - current.from.width) * p
            from = Outline(width: width, height: height, top: from.top, bottom: from.bottom)
            let speed = v * (current.to.height - current.from.height)
            let span = to.height - height
            // One speed for the whole outline, from its height. Over a short way to go it would
            // be a fling (a fold turned round just short of a dropdown's height threw the outline
            // across the window), so it is held to about what the spring reaches by itself, and
            // less when the outline is moving away from where it now goes.
            if abs(span) > 1 { velocity = min(max(speed / span, -2), 6) }
        }
        // How much of the trim and the shadow is left: all of it at rest.
        let edge = isAnimating ? trimLayer.presentation()?.opacity ?? trimLayer.opacity : 1
        current = (now, from, to, motion, velocity)
        isAnimating = true
        self.edgeFades = edgeFades

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = clip.bounds
        for layer in [maskLayer, trimLayer, shadowLayer] as [CALayer] { layer.frame = b }
        surfaceLayer.frame = b
        // The gradient runs from the top to the bottom of the open panel, as SwiftUI's does,
        // and stays navy below it.
        let span = max(from.height, to.height)
        surfaceLayer.startPoint = CGPoint(x: 0.5, y: 0)
        surfaceLayer.endPoint = CGPoint(x: 0.5, y: span / max(b.height, 1))
        if dropdown != dropdownSurface {
            // Turning from the open panel to a dropdown or back mid-move: the colour changes with
            // the content, at once.
            dropdownSurface = dropdown
            surfaceLayer.colors = surfaceColors
        }
        clip.layer?.mask = maskLayer
        surfaceView?.isHidden = false
        trimView?.isHidden = false
        shadowView?.isHidden = false
        maskLayer.removeAllAnimations()
        trimLayer.removeAllAnimations()
        shadowLayer.removeAllAnimations()
        clip.layer?.removeAnimation(forKey: "landing")
        shadowLayer.removeAnimation(forKey: "landing")
        maskLayer.path = toPath
        trimLayer.path = toPath
        shadowLayer.shadowPath = toPath

        let mask = animation(motion, keyPath: "path", velocity: velocity)
        mask.fromValue = fromPath
        mask.toValue = toPath
        maskLayer.add(mask, forKey: "outline")
        trimLayer.add(mask, forKey: "outline")
        let shadow = animation(motion, keyPath: "shadowPath", velocity: velocity)
        shadow.fromValue = fromPath
        shadow.toValue = toPath
        shadowLayer.add(shadow, forKey: "outline")

        // Turned round, the trim and the shadow come back from where they had got to.
        let edgeEnd: Float = edgeFades ? 0 : 1
        trimLayer.opacity = edgeEnd
        shadowLayer.shadowOpacity = edgeEnd * Self.shadowOpacity
        if edge != edgeEnd {
            for (layer, keyPath, full) in [(trimLayer, "opacity", Float(1)), (shadowLayer, "shadowOpacity", Self.shadowOpacity)] {
                let fade = animation(motion, keyPath: keyPath)
                fade.fromValue = edge * full
                fade.toValue = edgeEnd * full
                layer.add(fade, forKey: "edge")
            }
        }

        if fadeAtLanding, case let .curve(duration, c1, c2) = motion {
            let fade = landingFade(from: from.height, to: to.height, duration: duration, c1: c1, c2: c2)
            clip.layer?.add(fade, forKey: "landing")
            shadowLayer.add(fade, forKey: "landing")
        }
        CATransaction.commit()
        // On its way to the screen now, before SwiftUI starts on whatever comes next.
        CATransaction.flush()

        let travel = max(abs(to.width - from.width), abs(to.height - from.height))
        // From now, not from when the main thread is next free: a collapse takes a picture first.
        let landsAt = CACurrentMediaTime() + visualEnd(motion, distance: travel, velocity: velocity)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, landsAt - CACurrentMediaTime())))
            guard let self, self.generation == mine else { return }
            done()
        }
    }

    /// The CA layers make way: SwiftUI's own surface, trim and shadow are in place by now.
    func finish() {
        generation += 1
        isAnimating = false
        current = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipView?.layer?.mask = nil
        clipView?.layer?.removeAnimation(forKey: "landing")
        shadowLayer.removeAnimation(forKey: "landing")
        surfaceView?.isHidden = true
        trimView?.isHidden = true
        shadowView?.isHidden = true
        hideSnapshot()
        CATransaction.commit()
    }

    /// The fold under way lands on `to` instead, when it was going to and on the rest of its curve:
    /// as a new move it would run the whole curve again.
    func reland(on to: Outline, fadeAtLanding: Bool, done: @escaping @MainActor () -> Void) {
        var motion = Fold.panel.motion
        if isAnimating, let current, case let .curve(duration, c1, c2) = current.motion {
            let elapsed = min(max((CACurrentMediaTime() - current.start) / duration, 0), 1)
            let rest = cubicBezierTail(afterX: elapsed, c1: c1, c2: c2)
            motion = .curve(duration: max(duration * (1 - elapsed), 1.0 / 120), c1: rest.c1, c2: rest.c2)
        }
        move(from: to, to: to, motion: motion, fadeAtLanding: fadeAtLanding, dropdown: dropdownSurface,
             edgeFades: edgeFades, done: done)
    }

    /// The idle landing's fade, following the surface's height the way `IdleLandingFade` does.
    private func landingFade(from: CGFloat, to: CGFloat, duration: Double, c1: CGPoint, c2: CGPoint) -> CAKeyframeAnimation {
        let steps = 40
        var values: [Double] = []
        var times: [NSNumber] = []
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let progress = cubicBezierY(atX: t, c1: c1, c2: c2)
            let height = from + (to - from) * progress
            values.append(IdleLandingFade.opacity(height: height, closedHeight: to))
            times.append(NSNumber(value: t))
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = values
        fade.keyTimes = times
        fade.duration = duration
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        return fade
    }

    // MARK: - The picture of what folds away

    /// A picture of the panel or the dropdown inside `outline`, as it is on screen now, over the
    /// SwiftUI view and fading out: SwiftUI can switch to the closed notch at once without it
    /// blinking out. The main thread draws it, so it leaves out what it can (`leftOut`).
    func freezeContent(_ outline: Outline, fade motion: Motion) {
        guard let content = contentView, let layer = content.layer, let snapshotView else { return }
        let rect = CGRect(x: (content.bounds.width - outline.width) / 2, y: 0,
                          width: outline.width, height: outline.height)
            .integral.intersection(content.bounds)
        let scale = content.window?.backingScaleFactor ?? 2
        let space = content.window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard !rect.isEmpty,
              let context = CGContext(data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        // The view is flipped: its layers draw top-down into a context whose y runs up.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let leftOut = leftOut(of: content).filter { !$0.isHidden }
        for layer in leftOut { layer.isHidden = true }
        layer.render(in: context)
        for layer in leftOut { layer.isHidden = false }
        snapshotLayer.removeAllAnimations()
        snapshotLayer.contents = context.makeImage()
        snapshotLayer.contentsGravity = .resize
        snapshotLayer.frame = rect
        snapshotLayer.opacity = 0
        let fade = animation(motion, keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        snapshotLayer.add(fade, forKey: "fade")
        snapshotView.isHidden = false
        CATransaction.commit()
    }

    /// What the picture leaves out: the glow round the edge, which is off while the outline moves,
    /// and what a list has scrolled out of sight. `render(in:)` draws both all the same, with
    /// every shadow in software: 85 of 110 ms with 31 sessions in the list (2026-12-21).
    private func leftOut(of view: NSView) -> [CALayer] {
        if view is NotchGlowLayerView { return [view.layer].compactMap { $0 } }
        guard let clip = view as? NSClipView, let window = clip.layer, let list = clip.documentView?.layer else {
            return view.subviews.flatMap(leftOut)
        }
        var hidden: [CALayer] = []
        // A shadow reaches in from just outside.
        _ = shows(list, in: list.convert(window.bounds, from: window).insetBy(dx: -16, dy: -16), hidden: &hidden)
        return hidden
    }

    /// Whether anything of `layer` lies in `sight` (in its own coordinates); what under it
    /// doesn't goes to `hidden`.
    private func shows(_ layer: CALayer, in sight: CGRect, hidden: inout [CALayer]) -> Bool {
        var shown = layer.bounds.intersects(sight)
        for sub in layer.sublayers ?? [] {
            let before = hidden.count
            if shows(sub, in: sub.convert(sight, from: layer), hidden: &hidden) {
                shown = true
            } else {
                hidden.removeSubrange(before...)
                hidden.append(sub)
            }
        }
        return shown
    }

    /// Takes the picture away at once: SwiftUI is drawing the panel again.
    func hideSnapshot() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshotLayer.removeAllAnimations()
        snapshotLayer.contents = nil
        snapshotView?.isHidden = true
        CATransaction.commit()
    }
}

/// y of a CSS-style cubic Bézier easing (0,0)-c1-c2-(1,1) at time x.
func cubicBezierY(atX x: Double, c1: CGPoint, c2: CGPoint) -> Double {
    func bez(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
    var lo = 0.0, hi = 1.0
    for _ in 0..<40 {
        let mid = (lo + hi) / 2
        if bez(mid, Double(c1.x), Double(c2.x)) < x { lo = mid } else { hi = mid }
    }
    return bez((lo + hi) / 2, Double(c1.y), Double(c2.y))
}

/// The control points of what is left of a CSS-style cubic Bézier easing after time `x`, scaled to
/// the unit square again: run over the time left, it carries on the way the whole curve would have.
func cubicBezierTail(afterX x: Double, c1: CGPoint, c2: CGPoint) -> (c1: CGPoint, c2: CGPoint) {
    func bez(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
    var lo = 0.0, hi = 1.0
    for _ in 0..<40 {
        let mid = (lo + hi) / 2
        if bez(mid, Double(c1.x), Double(c2.x)) < x { lo = mid } else { hi = mid }
    }
    let t = (lo + hi) / 2
    func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
    // de Casteljau: the right half of the curve split at t.
    let p0 = CGPoint.zero, p3 = CGPoint(x: 1, y: 1)
    let p12 = lerp(c1, c2), p23 = lerp(c2, p3)
    let p012 = lerp(lerp(p0, c1), p12), p123 = lerp(p12, p23)
    let start = lerp(p012, p123)
    let w = 1 - start.x, h = 1 - start.y
    guard w > 1e-6, h > 1e-6 else { return (c1, c2) }
    func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - start.x) / w, y: (p.y - start.y) / h) }
    return (unit(p123), unit(p23))
}

/// The clip view. While the outline moves, a click lands only inside the outline on screen: the
/// panel is laid out at its final size from the start, and a button still cut away (Allow on a
/// dropdown springing out) would otherwise take a click nobody saw it for.
final class ShellClipView: NSView {
    var outlineOnScreen: () -> CGPath? = { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if layer?.mask != nil, let outline = outlineOnScreen(),
           !outline.contains(convert(point, from: superview)) {
            return nil
        }
        return super.hitTest(point)
    }
}

/// A flipped, layer-backed view for the shell's wrappers.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Holds CA layers in flipped (top-left) coordinates and lets every click through.
final class ShellLayerView: NSView {
    let stage = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(stage)
        stage.frame = bounds
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = bounds
        CATransaction.commit()
    }
}
