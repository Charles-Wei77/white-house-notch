import SwiftUI

enum NotchPalette {
    // White House: light gold accents on a navy panel.
    static let accent = WhiteHouse.lightGold
    static let background = WhiteHouse.navy
    /// Text and line colour inside the notch: white on a dark notch, black on a light one.
    /// It follows the `colorScheme` the notch sets from 설정 › 노치 › 노치 색.
    static let ink = dynamic(dark: .white, light: .black)
    /// The opposite of `ink`, for text on an ink-filled shape.
    static let inkInverse = dynamic(dark: .black, light: .white)

    /// Antigravity's green, beside Claude's orange and Codex's blue.
    static let antigravity = Color(red: 0.0, green: 0.73, blue: 0.36)
    static let antigravityBright = Color(red: 0.35, green: 0.9, blue: 0.58)

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// What the sessions have for the user: how many wait on them, and how many finished while they
/// looked elsewhere (`UnseenFinishes`).
struct AttentionTally: Equatable {
    var waiting = 0
    var finished = 0

    var isEmpty: Bool { waiting + finished == 0 }
    /// The number beside the message box: those that wait, else those that finished.
    var count: Int { waiting > 0 ? waiting : finished }
    var tint: Color { waiting > 0 ? .red : AttentionSign.quiet }
}

/// That, as one message box everywhere: at the right edge of the closed notch, in the 요약 줄, before
/// a session's name and on the 완료 드롭다운. Red while something waits; a green dot at its corner for
/// what finished (the user, 2026-12-21: 收尾的不弹出, a green dot in the notch instead). The dot never
/// stands by itself: next to the camera it reads as the camera's own light.
struct AttentionSign: View {
    static let quiet = NotchPalette.ink.opacity(0.62)

    /// The type size it is drawn at, by place, and the width that comes to.
    enum Place: CGFloat {
        case row = 9.5, closedNotch = 10.5, overview = 13, card = 20
        var width: CGFloat {
            switch self {
            case .row: 16
            case .closedNotch: 18
            case .overview: 23
            case .card: 35
            }
        }
    }

    let tally: AttentionTally
    var place = Place.row

    var body: some View {
        let dot = place.rawValue * 0.52
        let corner = CGSize(width: dot * 0.18, height: -dot * 0.3)
        Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
            .font(.system(size: place.rawValue, weight: .semibold))
            .foregroundColor(tally.tint)
            .overlay(alignment: .topTrailing) {
                if tally.finished > 0 {
                    // A gap between the box's outline and the dot, whatever is behind them.
                    Circle().inset(by: -1).frame(width: dot, height: dot).offset(corner).blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .overlay(alignment: .topTrailing) {
                if tally.finished > 0 {
                    Circle().fill(.green).frame(width: dot, height: dot).offset(corner)
                }
            }
            .frame(width: place.width)
    }
}

extension View {
    /// The open notch's one card style, the way most notch apps draw it: a dim white
    /// fill and a hairline, no hue. `rail` adds a 3pt bar on the left edge — the only
    /// emphasis (NEEDS YOU), in the waiting agent's colour.
    func notchCard(cornerRadius: CGFloat = 14, rail: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(NotchPalette.ink.opacity(0.05), in: shape)
            .overlay(shape.strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1))
            .overlay(alignment: .leading) {
                if let rail {
                    Capsule()
                        .fill(rail)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 4)
                }
            }
    }
}

extension NotchMode {
    var icon: String {
        switch self {
        case .ai: return "sparkles"
        case .clipboard: return "doc.on.clipboard"
        case .volume: return "slider.horizontal.3"
        case .sidecar: return "ipad.landscape"
        case .keyboardLock: return "keyboard"
        case .battery: return "battery.75percent"
        case .speed: return "network"
        }
    }

    var title: String {
        switch self {
        case .ai: return L("Agent overview", "Agent overview", "Agent 总览")
        case .clipboard: return L("Clipboard", "Clipboard", "剪贴板")
        case .volume: return L("Audio mixer", "Audio mixer", "音量混合器")
        case .sidecar: return L("Extend your screen", "Extend your screen", "扩展屏幕")
        case .keyboardLock: return L("Keyboard lock", "Keyboard lock", "键盘锁")
        case .battery: return L("Device batteries", "Device batteries", "设备电量")
        case .speed: return L("Network speed", "Network speed", "网速")
        }
    }

    var subtitle: String {
        switch self {
        case .ai: return L("실시간 활동, 열린 세션, 응답을 기다리는 결정.", "Live activity, open sessions, and decisions waiting for you.", "实时动态、打开的会话，以及等你决定的事。")
        case .clipboard: return L("최근 복사한 글. 누르면 다시 복사합니다.", "Your recent text. Click an item to copy it again.", "最近复制的文字。点一项可再次复制。")
        case .volume: return L("앱마다 볼륨을 맞춥니다.", "Find the right balance for each app.", "给每个 App 调到合适的音量。")
        case .sidecar: return L("iPad를 보조 화면으로 연결합니다.", "Connect your iPad as a second display.", "把 iPad 连成第二块屏幕。")
        case .keyboardLock: return L("키보드를 닦는 동안 입력을 막습니다.", "A moment to clean your keyboard.", "留一点时间清洁键盘。")
        case .battery: return L("주변 기기의 배터리를 확인합니다.", "A quick check on the devices around you.", "看看身边设备的状态。")
        case .speed: return L("다운로드부터 지연 시간까지 연결 속도를 잽니다.", "Measure your connection, from download to latency.", "测一测网速，从下载到延迟。")
        }
    }
}

/// Plain button that dips to 0.9 while pressed (boring.notch's ScaleButtonStyle).
struct NotchPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Plain button whose background brightens on hover and press, like the tab chips.
/// `base` is the resting fill for rows that already have one.
struct NotchHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    var base: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, cornerRadius: cornerRadius, base: base)
    }

    private struct HoverBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let base: Double
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(NotchPalette.ink.opacity(base + (configuration.isPressed ? 0.07 : hovering ? 0.035 : 0)),
                            in: RoundedRectangle(cornerRadius: cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
                .onHover { hovering = $0 }
        }
    }
}

struct NotchNavigationButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: NotchMode
    let selected: Bool
    /// Shared by all chips so the selected capsule slides from tab to tab.
    let namespace: Namespace.ID
    var matchID = "selectedChip"
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: mode.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .scaleEffect(selected && !reduceMotion ? 1.08 : 1)
                if selected {
                    Text(mode.label)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .foregroundStyle(selected ? NotchPalette.ink : NotchPalette.ink.opacity(hovering ? 0.85 : 0.5))
            .padding(.horizontal, 10)
            .frame(height: 37)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NotchPalette.ink.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1))
                        .matchedGeometryEffect(id: matchID, in: namespace)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NotchPalette.ink.opacity(0.06))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86),
                   value: selected)
        .accessibilityLabel(mode.title)
        .accessibilityValue(selected ? L("선택됨", "Selected", "已选中") : "")
        .help(mode.subtitle)
    }
}
