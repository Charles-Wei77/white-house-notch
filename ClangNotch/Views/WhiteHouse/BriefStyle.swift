import AppKit
import SwiftUI

/// The brief window's colours: ivory paper and navy masthead in light, navy paper in dark,
/// gold hairlines and the deep red for what waits on a signature in both.
enum BriefPalette {
    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark, darkAlpha) : rgb(light, lightAlpha)
        })
    }

    static let paper = dynamic(0xf6f1e6, 0x0d1a2e)
    static let card = dynamic(0xfffdf8, 0x14243c)
    static let cardRaised = dynamic(0xfffefb, 0x182a45)
    static let well = dynamic(0xf8f3e8, 0x101f35)
    static let hover = dynamic(0xf3ecdc, 0x1c3150)
    static let ink = dynamic(0x1d2433, 0xf1ebdf)
    static let body = dynamic(0x3b3a36, 0xd4d9e2)
    static let muted = dynamic(0x6f6a5e, 0x98a3b6)
    static let faint = dynamic(0x9a9384, 0x6f7b90)
    static let rule = dynamic(0xe4dccb, 0x263a59)
    static let ruleSoft = dynamic(0xefe8da, 0x1d2f4b)

    static let band = dynamic(0x0e2340, 0x07111f)
    static let navy = Color(nsColor: rgb(0x0e2340))
    static let navyLift = dynamic(0x173356, 0x24406a)
    static let gold = Color(nsColor: rgb(0xb08d4c))
    static let lightGold = Color(nsColor: rgb(0xd9c18f))
    static let ivory = Color(nsColor: rgb(0xf6f1e6))
    static let goldInk = dynamic(0x8e6f36, 0xd9c18f)

    static let red = dynamic(0x9b2335, 0xe4606f)
    static let redFill = dynamic(0x9b2335, 0xa8283c)
    static let redSoft = dynamic(0xf6e5e7, 0x3a1c2a)
    static let redWell = dynamic(0xfbf1f1, 0x24182a)
    static let redRule = dynamic(0xecc9cc, 0x5a2a3a)
    static let green = dynamic(0x2f7a52, 0x5cc08a)
    static let greenSoft = dynamic(0xe3f1e8, 0x163a33)
    static let blue = dynamic(0x34548f, 0x86a6e6)
    static let idleDot = dynamic(0xc9c3b5, 0x4d5b73)
    static let shadow = dynamic(0x0e2340, 0x000000, lightAlpha: 1, darkAlpha: 1)

    /// A department's rule colour; lifted toward white on the dark paper, where the deep
    /// navies and greens would sink.
    static func departmentColor(_ hex: UInt32) -> Color {
        let base = rgb(hex)
        return Color(nsColor: NSColor(name: nil) { appearance in
            guard appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else { return base }
            return base.blended(withFraction: 0.38, of: .white) ?? base
        })
    }
}

/// New York for headings, with Songti SC behind it for the Chinese, so a heading in either
/// script is a serif.
enum BriefFont {
    private static var cache: [String: NSFont] = [:]

    static func serif(_ size: CGFloat, _ weight: NSFont.Weight = .semibold, italic: Bool = false) -> Font {
        let key = "\(size)-\(weight.rawValue)-\(italic)"
        if let font = cache[key] { return Font(font as CTFont) }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        if italic { descriptor = descriptor.withSymbolicTraits(.italic) }
        let w = weight.rawValue
        let songti = w < NSFont.Weight.medium.rawValue ? "STSongti-SC-Regular"
            : w < NSFont.Weight.heavy.rawValue ? "STSongti-SC-Bold" : "STSongti-SC-Black"
        descriptor = descriptor.addingAttributes([.cascadeList: [NSFontDescriptor(name: songti, size: size)]])
        let font = NSFont(descriptor: descriptor, size: size) ?? base
        cache[key] = font
        return Font(font as CTFont)
    }
}

// MARK: - Buttons

enum BriefButtonKind {
    /// 签署：… — navy with a gold edge.
    case sign
    /// The recommended choice — the seal's red.
    case recommended
    /// 前往会话, 批示 — an outlined paper button.
    case secondary
    /// 驳回.
    case quiet
}

struct BriefButtonStyle: ButtonStyle {
    var kind: BriefButtonKind = .secondary
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        BriefButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct BriefButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: BriefButtonKind
    let compact: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 5 : 7)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .shadow(color: kind == .recommended || kind == .sign ? BriefPalette.shadow.opacity(hovering ? 0.22 : 0.12) : .clear,
                    radius: hovering ? 6 : 3, y: hovering ? 3 : 1.5)
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .opacity(isEnabled ? 1 : 0.42)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 && isEnabled }
            .onBriefClosed { hovering = false }
    }

    private var foreground: Color {
        switch kind {
        case .sign: hovering ? BriefPalette.ivory : BriefPalette.lightGold
        case .recommended: .white
        case .secondary: BriefPalette.ink
        case .quiet: BriefPalette.muted
        }
    }

    private var fill: Color {
        switch kind {
        case .sign: hovering ? BriefPalette.navyLift : BriefPalette.navy
        case .recommended: BriefPalette.redFill.opacity(hovering ? 0.9 : 1)
        case .secondary: hovering ? BriefPalette.hover : BriefPalette.cardRaised
        case .quiet: hovering ? BriefPalette.hover : .clear
        }
    }

    private var border: Color {
        switch kind {
        case .sign: BriefPalette.gold.opacity(hovering ? 1 : 0.75)
        case .recommended: BriefPalette.redFill
        case .secondary: hovering ? BriefPalette.gold.opacity(0.8) : BriefPalette.rule
        case .quiet: hovering ? BriefPalette.rule : .clear
        }
    }
}

/// Buttons that wrap onto further lines when the card is narrow.
struct BriefFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let width = min(size.width, maxWidth)
            if x > 0, x + width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let width = min(size.width, maxWidth)
            if x > 0, x + width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(width: width, height: size.height))
            x += width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Marks

/// The masthead seal: navy disc, gold rings, thirteen stars and the gold star.
struct BriefSeal: View {
    var size: CGFloat = 64

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width
            let rect = CGRect(origin: .zero, size: canvas)
            context.fill(Path(ellipseIn: rect.insetBy(dx: s * 0.02, dy: s * 0.02)), with: .color(BriefPalette.navy))
            context.stroke(Path(ellipseIn: rect.insetBy(dx: s * 0.03, dy: s * 0.03)),
                           with: .color(BriefPalette.gold), lineWidth: s * 0.035)
            context.stroke(Path(ellipseIn: rect.insetBy(dx: s * 0.1, dy: s * 0.1)),
                           with: .color(BriefPalette.lightGold.opacity(0.7)), lineWidth: s * 0.012)
            let center = CGPoint(x: s / 2, y: s / 2)
            for i in 0..<13 {
                let a = Double(i) / 13 * 2 * .pi - .pi / 2
                let p = CGPoint(x: center.x + s * 0.33 * cos(a), y: center.y + s * 0.33 * sin(a))
                let r = s * 0.019
                context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(BriefPalette.lightGold))
            }
            var star = Path()
            for i in 0..<10 {
                let a = Double(i) / 10 * 2 * .pi - .pi / 2
                let radius = i % 2 == 0 ? s * 0.21 : s * 0.085
                let p = CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
                if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
            }
            star.closeSubpath()
            context.fill(star, with: .linearGradient(Gradient(colors: [BriefPalette.lightGold, BriefPalette.gold]),
                                                     startPoint: CGPoint(x: s / 2, y: s * 0.28),
                                                     endPoint: CGPoint(x: s / 2, y: s * 0.7)))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: size * 0.08, y: size * 0.03)
    }
}

struct DepartmentBadge: View {
    let department: BriefDepartment

    var body: some View {
        Text(department.chinese)
            .font(.system(size: 10.5, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(department.color))
    }
}

/// 在办 green and breathing, 待签 red, 已汇报 grey.
struct BriefStatusDot: View {
    let status: BriefStatus

    var body: some View {
        ZStack {
            if status == .working {
                // Drawn by Core Animation: grown by SwiftUI, the ring laid the whole brief out
                // again on every frame for as long as a session worked, half the main thread.
                BriefPulseRing().frame(width: BriefPulseRingView.side, height: BriefPulseRingView.side)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 12, height: 12)
    }

    private var color: Color {
        switch status {
        case .working: BriefPalette.green
        case .waiting: BriefPalette.red
        case .idle: BriefPalette.idleDot
        }
    }
}

private struct BriefPulseRing: NSViewRepresentable {
    func makeNSView(context: Context) -> BriefPulseRingView { BriefPulseRingView() }
    func updateNSView(_ view: BriefPulseRingView, context: Context) {}
}

/// 在办's ring: 2 pt of green at 55 %, from 8 pt across to 18 and gone, every 1.6 s, easing out.
final class BriefPulseRingView: NSView {
    /// Room for the ring at its largest with its stroke.
    static let side: CGFloat = 22
    private static let from: CGFloat = 8
    private static let to: CGFloat = 18
    private static let cycle = 1.6

    private let ring = CAShapeLayer()
    private var occlusion: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.opacity = 0
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard ring.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        CATransaction.commit()
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        // Still while the brief is closed or covered.
        occlusion = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                   object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.shows { self.ring.removeAllAnimations() }
                    else if self.ring.animation(forKey: "pulse") == nil { self.restart() }
                }
            }
        }
        restart()
    }

    private var shows: Bool { window?.occlusionState.contains(.visible) == true && !bounds.isEmpty }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restart()
    }

    private func circle(_ diameter: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                                 width: diameter, height: diameter), transform: nil)
    }

    private func restart() {
        ring.removeAllAnimations()
        guard shows else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.strokeColor = NSColor(BriefPalette.green).withAlphaComponent(0.55).cgColor
        }
        let grow = CABasicAnimation(keyPath: "path")
        grow.fromValue = circle(Self.from)
        grow.toValue = circle(Self.to)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        // Each part the length of the whole: one left at the 0.25 s default would end early.
        grow.duration = Self.cycle
        fade.duration = Self.cycle
        let pulse = CAAnimationGroup()
        pulse.animations = [grow, fade]
        pulse.duration = Self.cycle
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulse.isRemovedOnCompletion = false
        ring.add(pulse, forKey: "pulse")
    }
}

/// A gold hairline that fades out to the right.
struct GoldRule: View {
    var body: some View {
        LinearGradient(colors: [BriefPalette.gold.opacity(0.85), BriefPalette.gold.opacity(0)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
    }
}

/// Draws its content in a native view of its own. SwiftUI drawn over a native view (a scroll
/// view, a text field, a drag area) loses its clicks to it, though it is drawn on top; in its own
/// native view, nothing beneath can take them. For anything that floats over the brief with
/// buttons in it.
struct IsolatedHost<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: content)
        // The size comes from the outside, as for any view.
        view.sizingOptions = []
        // No title-bar safe area inside: a scroll view in the content would reach up under the
        // title bar to scroll beneath it, and take the clicks of the buttons there.
        view.safeAreaRegions = []
        return view
    }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }
}

/// The title bar strip: drags the window and zooms it on a double click, as a title bar does.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
