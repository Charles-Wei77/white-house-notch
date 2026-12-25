import AppKit
import Combine
import SwiftUI

/// Height of the window's unified toolbar, which the sidebar and the page title sit under
/// so the traffic lights, the back/forward control and the title share one line.
private let settingsTitleBarHeight: CGFloat = 52
private let settingsSidebarWidth: CGFloat = 220
/// Where the first toolbar item starts (past the traffic lights) and how wide the
/// back/forward control is, both measured on macOS 26.
private let toolbarItemsStart: CGFloat = 96
private let navControlWidth: CGFloat = 73

enum SettingsPage: String, CaseIterable, Identifiable {
    case about, general, notch, features, network, agents, security, experimental

    var id: String { rawValue }

    /// Sidebar groups, top to bottom; 정보 is the card above them.
    static let groups: [[SettingsPage]] = [[.general, .notch], [.features, .network], [.agents, .security], [.experimental]]

    var title: String {
        switch self {
        case .about:    return L("정보", "About", "关于")
        case .general:  return L("일반", "General", "通用")
        case .notch:    return L("노치", "Notch", "刘海")
        case .features: return L("기능", "Features", "功能")
        case .network:  return L("네트워크", "Network", "网络")
        case .agents:   return L("에이전트", "Agents", "Agent")
        case .security: return L("보안", "Security", "安全")
        case .experimental: return L("실험 기능", "Experimental", "实验功能")
        }
    }

    var symbol: String {
        switch self {
        case .about:    return "info"
        case .general:  return "gearshape.fill"
        case .notch:    return "macbook"
        case .features: return "square.grid.2x2.fill"
        case .network:  return "wifi"
        case .agents:   return "sparkles"
        case .security: return "lock.shield.fill"
        case .experimental: return "flask.fill"
        }
    }

    var tint: Color {
        switch self {
        case .about:    return .gray
        case .general:  return .gray
        case .notch:    return Color(white: 0.22)
        case .features: return .blue
        case .network:  return .teal
        case .agents:   return .orange
        case .security: return .red
        case .experimental: return .purple
        }
    }

    /// Words the search field finds a page by besides its title, in all three languages: what stands on
    /// the page, and what else it may be called. `SettingsSearchChecks` looks up every name there is.
    var keywords: [String] {
        switch self {
        case .about:    return ["버전", "version", "版本", "开发者"]
        case .general:  return ["언어", "한국어", "시작", "로그인", "메뉴 막대", "성능", "배터리 절약",
                                "language", "english", "startup", "login", "menu bar", "performance", "battery saver",
                                "follow system", "跟随系统", "语言", "中文", "登录时启动", "登录项", "开机", "菜单栏图标", "省电模式", "电池", "性能"]
        case .notch:    return ["노치 색", "색 가져오기", "색 찍기", "스포이드", "라이트", "다크", "배경", "탭", "순서", "열기", "펼치는 방법",
                                "클릭", "기다리는 시간", "햅틱", "전체 화면", "표시", "간결한 날개", "메뉴바", "툴팁", "드롭다운 머무는 시간",
                                "응답 대기", "재생 중", "에어팟", "배터리 부족", "테더링", "속도", "복사",
                                "waiting for you", "now playing", "airpods", "low battery", "tethering", "speed test", "copy",
                                "等你回应", "正在播放", "耳塞", "电量低", "网络共享", "测速", "复制",
                                "notch color", "colour", "eyedropper", "light", "dark", "wallpaper", "tabs", "order", "opening", "opens", "click", "hover", "delay",
                                "haptic", "full screen", "visibility", "compact wings", "tooltip", "how long dropdowns stay",
                                "디스플레이", "모니터", "화면", "display", "monitor",
                                "刘海颜色", "颜色来源", "浅色", "深色", "壁纸", "取色", "标签页", "顺序", "打开方式", "点击展开", "碰到展开", "悬停", "延迟",
                                "震动", "反馈", "全屏", "显示器", "菜单栏图标", "紧凑侧翼", "显示提示", "下拉提示停留多久", "自动收起"]
        case .features: return ["클립보드", "볼륨", "믹서", "sidecar", "ipad", "배터리", "속도", "키보드", "밝기", "제외할 앱",
                                "노치 탭", "조절창", "에어팟", "드롭다운", "자동으로 접기", "헤드셋", "맥 배터리", "알림센터", "에너지 모드",
                                "clipboard", "volume", "mixer", "battery", "speed", "keyboard", "brightness", "apps left out",
                                "notch tabs", "hud", "airpods", "headset", "dropdown", "notification center", "energy mode",
                                "low battery", "배터리 부족", "电量低", "copy", "복사",
                                "speed test", "미디어", "음악", "재생", "재생 중", "음파", "영상", "media", "music", "now playing", "what's playing", "playback", "move the bars", "small bars",
                                "剪贴板", "复制提示", "音量", "随航", "电量", "电池", "能耗模式", "网速测试", "测速", "键盘锁", "亮度", "提示框", "显示器", "排除的 app",
                                "耳机", "通知中心", "自动收起", "刘海标签页", "媒体", "音乐", "正在播放", "停止播放", "音柱", "视频"]
        case .network:  return ["wi-fi", "wifi", "와이파이", "网络共享", "위치", "장소 이름", "반경", "skt", "t world", "t id", "비밀번호", "테더링", "핫스팟",
                                "location", "place name", "radius", "password", "tethering", "hotspot",
                                "定位服务", "位置", "地点", "半径", "网络名称", "无线", "热点", "共享流量", "密码"]
        case .agents:   return ["claude code", "codex", "효과음", "소리 끄기", "알림", "쉬는 세션", "사용량", "새로고침", "간격", "컨텍스트", "권한 대기", "할 일 목록",
                                "ssh", "원격", "sounds", "sound volume", "mute", "remind", "quiet session", "usage", "refresh", "interval", "context", "waiting permissions", "todo list", "remote",
                                "antigravity", "声音", "音量", "提示音", "铃声", "提醒", "锁屏时静音", "空闲会话保留多久", "用量", "额度", "套餐", "刷新方式", "间隔", "上下文",
                                "权限等待", "待办列表", "远程会话"]
        case .security: return ["보안", "권한", "허용", "위험", "승인", "security", "permission", "permissions", "allow", "danger", "approve",
                                "权限", "允许", "危险", "批准", "命令"]
        case .experimental: return ["실험", "codex", "claude code", "질문", "답하기", "다음 단계", "모자", "효과음", "입력", "소리", "크기", "헤드폰", "이어폰", "블루투스", "단축키",
                                     "experimental", "question", "answer", "next step", "hats", "typing", "sound", "volume", "sound volume",
                                     "headphones", "bluetooth", "shortcut",
                                     "回答", "提问", "问题", "下一步", "戴帽子", "打字音效", "声音", "按键音量", "点击音量", "耳机", "蓝牙", "快捷键"]
        }
    }

    /// The pages a search finds: those with the typed words on them, else those one of whose words is in
    /// what was typed (开机启动).
    static func found(_ query: String) -> [SettingsPage] {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        let pages = allCases.map { page in (page: page, words: ([page.title] + page.keywords).map { $0.lowercased() }) }
        let named = pages.filter { $0.words.contains { $0.contains(typed) } }
        return (named.isEmpty ? pages.filter { $0.words.contains { $0.count > 1 && typed.contains($0) } } : named).map(\.page)
    }
}

/// Which page is shown and the back/forward history, shared by the SwiftUI view and the
/// window's toolbar. Lives outside the language `.id`, so switching language keeps the page.
@MainActor
final class SettingsNavigator: ObservableObject {
    @Published private(set) var history: [SettingsPage] = [.general]
    @Published private(set) var index = 0

    var page: SettingsPage { history[index] }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }

    func open(_ target: SettingsPage) {
        guard target != page else { return }
        history = Array(history[...index]) + [target]
        index = history.count - 1
    }

    func back() { if canGoBack { index -= 1 } }
    func forward() { if canGoForward { index += 1 } }
}

/// The settings window's toolbar: an invisible spacer that pushes the back/forward control
/// to where the page column starts. A real toolbar item, because SwiftUI buttons drawn
/// under the title bar never get the click: WindowServer takes it as a window drag.
@MainActor
final class SettingsToolbarController: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "SettingsToolbar")
    private let navigator: SettingsNavigator
    private let navControl: NSSegmentedControl
    private var cancellable: AnyCancellable?

    private static let spacerID = NSToolbarItem.Identifier("settings.spacer")
    private static let navID = NSToolbarItem.Identifier("settings.nav")

    init(navigator: SettingsNavigator) {
        self.navigator = navigator
        navControl = NSSegmentedControl(
            images: [NSImage(systemSymbolName: "chevron.left", accessibilityDescription: L("뒤로", "Back", "后退"))!,
                     NSImage(systemSymbolName: "chevron.right", accessibilityDescription: L("앞으로", "Forward", "前进"))!],
            trackingMode: .momentary, target: nil, action: nil)
        super.init()
        navControl.target = self
        navControl.action = #selector(navigate(_:))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        cancellable = navigator.objectWillChange.sink { [weak self] _ in
            // Fires before the change lands.
            DispatchQueue.main.async { self?.refresh() }
        }
        refresh()
    }

    @objc private func navigate(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { navigator.back() } else { navigator.forward() }
    }

    private func refresh() {
        navControl.setEnabled(navigator.canGoBack, forSegment: 0)
        navControl.setEnabled(navigator.canGoForward, forSegment: 1)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.spacerID, Self.navID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.spacerID, Self.navID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        if itemIdentifier == Self.spacerID {
            let spacer = NSView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            spacer.widthAnchor.constraint(equalToConstant: settingsSidebarWidth + 12 - toolbarItemsStart).isActive = true
            spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
            item.view = spacer
            // Bordered, it got an empty glass capsule next to the traffic lights (macOS 26+).
            item.isBordered = false
        } else {
            item.view = navControl
            item.label = L("뒤로/앞으로", "Back/Forward", "后退/前进")
        }
        return item
    }
}

public struct AgentSettingsView: View {
    @StateObject private var settings = AppSettings.shared
    @ObservedObject var navigator: SettingsNavigator
    @State private var query = ""

    init(navigator: SettingsNavigator) {
        self.navigator = navigator
    }

    private var page: SettingsPage { navigator.page }

    public var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: page, query: $query, open: navigator.open)
            Divider()
            VStack(spacing: 0) {
                // The back/forward control is a toolbar item to the left of this.
                Text(page.title)
                    .font(.system(size: 15, weight: .bold))
                    .padding(.leading, 12 + navControlWidth + 12)
                    .frame(maxWidth: .infinity, minHeight: settingsTitleBarHeight,
                           maxHeight: settingsTitleBarHeight, alignment: .leading)
                // Said once for every page: a form's own ground lies over the title above it (安全, 2026-12-25).
                pageContent
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Rebuilds every page when the language changes; the picker lives on 일반.
        .id(settings.settingsLanguage)
        .background {
            Group {
                Button("", action: navigator.back).keyboardShortcut("[", modifiers: .command)
                Button("", action: navigator.forward).keyboardShortcut("]", modifiers: .command)
            }
            .opacity(0)
        }
        // The window's height (600, set where it is made), not a fixed one: a fixed 600 asked for
        // 600 below the toolbar, so the window grew 52pt and that strip stayed empty (2026-11-11).
        .frame(width: 780)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .about:    AboutSettingsTab(settings: settings)
        case .general:  AppGeneralSettingsTab(settings: settings)
        case .notch:    NotchSettingsTab(settings: settings)
        case .features: FeaturesSettingsTab(settings: settings)
        case .network:  NetworkSettingsTab(settings: settings)
        case .agents:   AgentsSettingsTab(settings: settings)
        case .security: SecuritySettingsTab(settings: settings)
        case .experimental: ExperimentalSettingsTab(settings: settings)
        }
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    let selection: SettingsPage
    @Binding var query: String
    let open: (SettingsPage) -> Void
    @ObservedObject private var updates = UpdateChecker.shared

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: settingsTitleBarHeight)
            searchField
                .padding(.bottom, 10)
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                aboutCard
                    .padding(.bottom, 12)
                ForEach(SettingsPage.groups.indices, id: \.self) { index in
                    VStack(spacing: 2) {
                        ForEach(SettingsPage.groups[index]) { row($0) }
                    }
                    .padding(.bottom, 12)
                }
            } else {
                let found = SettingsPage.found(query)
                VStack(spacing: 2) {
                    ForEach(found) { row($0) }
                }
                if found.isEmpty {
                    Text(L("결과 없음", "No results", "没有结果"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            Spacer(minLength: 0)
            if let version = updates.readyVersion {
                updateButton(version)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: settingsSidebarWidth)
        .background(Color.primary.opacity(0.025))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField(L("설정 검색", "Search Settings", "搜索设置"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    /// The 정보 page's entry: app icon, name and version, like a status card.
    private var aboutCard: some View {
        Button { open(.about) } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("白宫刘海")
                        .font(.system(size: 13, weight: .semibold))
                    Text(L("버전 \(version)", "Version \(version)", "版本 \(version)"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 46)
            .background(selectionBackground(selection == .about))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 사이드바 업데이트 버튼: at the foot of the sidebar while a newer version is downloaded and
    /// waiting, on every page, for whoever doesn't find 설정 -> 정보 (user, 2026-11-16).
    private func updateButton(_ version: String) -> some View {
        Button { updates.install() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 17))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("재시작해서 업데이트", "Restart to Update", "重启以更新"))
                        .font(.system(size: 12, weight: .semibold))
                    Text(L("새 버전 \(version) 준비됨", "Version \(version) is ready", "版本 \(version) 已就绪"))
                        .font(.system(size: 10))
                        .opacity(0.8)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(updates.isInstalling)
    }

    private func row(_ page: SettingsPage) -> some View {
        Button { open(page) } label: {
            HStack(spacing: 10) {
                SettingsPageIcon(page: page)
                Text(page.title)
                    .font(.system(size: 13, weight: selection == page ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(selectionBackground(selection == page))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectionBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.08) : .clear)
    }
}

/// A white symbol on a coloured rounded square, like System Settings' sidebar.
private struct SettingsPageIcon: View {
    let page: SettingsPage

    var body: some View {
        if page == .about {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(page.tint.gradient)
                .frame(width: 22, height: 22)
                .overlay(
                    Image(systemName: page.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                )
        }
    }
}

/// 설정 -> 노치 › 노치 색: four picture tiles, each a small notch over a desktop.
/// 설정 -> 기능 -> 지금 재생 -> 미디어 드롭다운: 끔, 떨어지는 카드 (the default) or 노치에 붙음,
/// picked from pictures like the 노치 색.
/// A row of small pictures to pick one from, the picked one ringed in the accent colour, as
/// 노치 색's tiles. The settings text under a choice is its picture and a word, not a sentence.
private struct PictureChoice<Value: Hashable, Tile: View>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @ViewBuilder let tile: (Value) -> Tile

    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    VStack(spacing: 6) {
                        tile(option.value)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(option.title)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

/// 미디어 드롭다운 표시: off, 분리 (the card) or 붙음 (attached to the notch).
private struct MediaDropdownStylePicker: View {
    @ObservedObject var settings: AppSettings

    enum Style: CaseIterable { case off, card, attached }

    var body: some View {
        PictureChoice(options: [(Style.off, L("끔", "Off", "关")), (Style.card, L("분리", "Detached", "分离")), (Style.attached, L("붙음", "Attached", "贴合"))],
                      selection: Binding(
                        get: { !settings.enableNowPlayingDropdown ? .off : settings.mediaDropdownAttached ? .attached : .card },
                        set: { style in
                            settings.enableNowPlayingDropdown = style != .off
                            if style != .off { settings.mediaDropdownAttached = style == .attached }
                        })) { MediaDropdownStyleTile(style: $0) }
    }
}

/// 복사 드롭다운 표시 (off or the side it comes out on) and its 모양, each as pictures. The shape's
/// pictures come out on the side picked above.
private struct CopyDropdownPicker: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("복사 드롭다운 표시", "Copy dropdown", "复制提示"))
            PictureChoice(options: [("off", L("끔", "Off", "关")), ("down", L("아래", "Down", "下方")), ("left", L("왼쪽", "Left", "左侧")), ("right", L("오른쪽", "Right", "右侧"))],
                          selection: Binding(
                            get: { settings.clipboardOrb ? settings.clipboardOrbDirection : "off" },
                            set: { side in
                                settings.clipboardOrb = side != "off"
                                if side != "off" { settings.clipboardOrbDirection = side }
                            })) { side in
                CopyDropdownTile(side: side, pill: settings.clipboardOrbStyle == "pill")
            }
            if settings.clipboardOrb {
                Text(L("복사 드롭다운 모양", "Copy dropdown shape", "复制提示的形状"))
                PictureChoice(options: [("orb", L("원", "Orb", "圆球")), ("pill", L("알약", "Pill", "胶囊"))],
                              selection: $settings.clipboardOrbStyle) { style in
                    CopyDropdownTile(side: settings.clipboardOrbDirection, pill: style == "pill")
                }
            }
        }
    }
}

/// The closed notch on a wallpaper, and the copy dropdown beside or under it: an orb with the
/// check, or a pill with the check and a line for 복사됨.
private struct CopyDropdownTile: View {
    let side: String
    let pill: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // The notch stays in the middle; the dropdown sits under it or beside it.
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: notchWidth, height: 9)
            let beside = notchWidth / 2 + 2 + dropWidth / 2
            switch side {
            case "down": drop.offset(y: 12)
            case "left": drop.offset(x: -beside)
            case "right": drop.offset(x: beside)
            default: EmptyView()
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private let notchWidth: CGFloat = 28
    private var dropWidth: CGFloat { pill ? 24 : 10 }

    private var drop: some View {
        HStack(spacing: 2.5) {
            Image(systemName: "checkmark")
                .font(.system(size: 5.5, weight: .heavy))
                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
            if pill { Capsule().fill(Color.white.opacity(0.85)).frame(width: 10, height: 2.5) }
        }
        .frame(width: dropWidth, height: 10)
        .background(Capsule().fill(Color.black))
    }
}

private struct MediaDropdownStyleTile: View {
    let style: MediaDropdownStylePicker.Style

    private let art = LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.55), Color(red: 0.45, green: 0.3, blue: 0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch style {
            case .off:
                // The closed notch with only the wings: artwork on the left, bars on the right.
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 7, height: 7).padding(.leading, 4)
                    Spacer()
                    HStack(spacing: 1) {
                        ForEach([3.0, 5, 4, 6], id: \.self) { Capsule().fill(Color.pink.opacity(0.9)).frame(width: 1.5, height: $0) }
                    }
                    .padding(.trailing, 4)
                }
                .frame(width: 50, height: 11)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black))
            case .card:
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
                player(width: 56, height: 30, attached: false).padding(.top, 15)
            case .attached:
                player(width: 64, height: 40, attached: true)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private func player(width: CGFloat, height: CGFloat, attached: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: 22, height: 2.5)
                    Capsule().fill(Color.white.opacity(0.45)).frame(width: 14, height: 2.5)
                }
            }
            Capsule().fill(Color.white.opacity(0.3)).frame(height: 1.5)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.9)).frame(width: 14, height: 1.5) }
            HStack(spacing: 6) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.8)).frame(width: 3, height: 3) } }
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, attached ? 11 : 5)
        .padding(.bottom, 4)
        .frame(width: width, height: height, alignment: .top)
        .background {
            if attached {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous).fill(Color.black)
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black)
            }
        }
    }
}

private struct NotchAppearancePicker: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(NotchAppearanceMode.allCases, id: \.self) { mode in
                let selected = selection == mode.rawValue
                Button { selection = mode.rawValue } label: {
                    VStack(spacing: 6) {
                        NotchAppearanceTile(mode: mode)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(title(mode))
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func title(_ mode: NotchAppearanceMode) -> String {
        switch mode {
        case .wallpaper: return L("배경 따라", "Wallpaper", "壁纸")
        case .auto:      return L("자동", "Auto", "自动")
        case .light:     return L("라이트", "Light", "浅色")
        case .dark:      return L("다크", "Dark", "深色")
        }
    }
}

/// 배경 따라's colour: read from the wallpaper, or picked off the screen with the eyedropper.
private struct WallpaperColorSource: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        Picker(L("색 가져오기", "Colour from", "颜色来源"), selection: $settings.notchWallpaperSource) {
            Text(L("바탕화면에서", "Wallpaper", "壁纸")).tag("wallpaper")
            Text(L("직접 지정", "Custom", "自定义")).tag("custom")
        }
        .pickerStyle(.segmented)

        if settings.notchWallpaperSource == "custom" {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("스포이드", "Eyedropper", "取色器"))
                    Text(L("화면 아무 곳이나 눌러 그 색을 노치에 칠함", "Click anywhere on screen to paint the notch that colour", "点屏幕上任意位置，把刘海涂成那个颜色"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let color = NotchAppearance.color(hex: settings.notchCustomColor) {
                    Circle()
                        .fill(Color(nsColor: color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                        .frame(width: 20, height: 20)
                        .help(settings.notchCustomColor)
                }
                Button {
                    NSColorSampler().show { picked in
                        guard let picked else { return }
                        Task { @MainActor in settings.notchCustomColor = NotchAppearance.hex(picked) }
                    }
                } label: {
                    Label(L("색 찍기", "Pick", "取色"), systemImage: "eyedropper")
                }
            }
        } else if appearance.wallpaperUnreadable {
            Text(L("폴더로 바뀌는 바탕화면은 지금 사진을 알 수 없어 다크로 표시. 직접 지정 권장",
                   "A rotating wallpaper folder doesn't say which picture is showing, so the notch stays dark. Use Custom", "轮播壁纸的文件夹不会告诉我们当前显示哪张，所以刘海保持深色。请用「自定义」"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct NotchAppearanceTile: View {
    let mode: NotchAppearanceMode

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            switch mode {
            case .wallpaper:
                scene(desktop: [Color(red: 0.95, green: 0.55, blue: 0.35), Color(red: 0.45, green: 0.25, blue: 0.6)],
                      surface: Color(red: 0.93, green: 0.58, blue: 0.42), ink: .black)
            case .auto:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
                scene(desktop: desktop, surface: .black, ink: .white)
                    .mask(DiagonalHalf())
            case .light:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
            case .dark:
                scene(desktop: desktop, surface: .black, ink: .white)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var desktop: [Color] {
        [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)]
    }

    /// A desktop with an open notch hanging from the top edge, two lines of text in it.
    private func scene(desktop: [Color], surface: Color, ink: Color) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: desktop, startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous)
                .fill(surface)
                .frame(width: 64, height: 36)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(ink.opacity(0.85)).frame(width: 30, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 44, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 22, height: 4)
                    }
                    .padding(.top, 9)
                    .padding(.leading, 8)
                }
        }
    }
}

/// The lower-right triangle of the tile, for 자동's half-light, half-dark tile.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.maxX * 0.62, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX * 0.38, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// A switch with what it does in one line under it, so no setting needs a paragraph.
struct SettingToggle: View {
    let title: String
    let caption: String
    @Binding var isOn: Bool

    /// No caption where the title says it all.
    init(_ title: String, _ caption: String = "", isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - General

struct AppGeneralSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var loginItem = LoginItem.state

    var body: some View {
        Form {
            Section {
                Picker(L("표시 언어", "Display language", "显示语言"), selection: $settings.settingsLanguage) {
                    Text(L("시스템 언어 따름", "Follow system", "跟随系统")).tag("system")
                    Text("한국어").tag("ko")
                    Text("English").tag("en")
                    Text("中文").tag("zh")
                }
            } header: {
                Text(L("언어", "Language", "语言"))
            }

            Section {
                SettingToggle(L("로그인 시 실행", "Launch at login", "登录时启动"), loginItem.note,
                              isOn: Binding(get: { loginItem == .on }, set: { loginItem = LoginItem.setEnabled($0) }))
                    .disabled(loginItem == .unavailable)
                    // Switched in System Settings meanwhile.
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        loginItem = LoginItem.state
                    }
                SettingToggle(L("메뉴 막대 아이콘 표시", "Show menu bar icon", "显示菜单栏图标"),
                              L("세션 수, 키보드 잠금, 설정을 메뉴 막대에서 열기", "Sessions, keyboard lock and settings from the menu bar", "在菜单栏里使用会话、键盘锁和设置"),
                              isOn: $settings.showMenuBarItem)
            } header: {
                Text(L("시작", "Startup", "启动"))
            }

            Section {
                SettingToggle(L("배터리 절약 모드", "Battery saver mode", "省电模式"),
                              L("배터리 사용 시 글로우 애니메이션을 줄여 배터리 절약",
                                "Less glow animation on battery to save power", "用电池时减少发光动画，更省电"),
                              isOn: $settings.batterySaverEnabled)
            } header: {
                Text(L("성능", "Performance", "性能"))
            }
        }
    }
}

// MARK: - About

struct AboutSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var copied = false
    /// 베타 받기 and 정식으로 되돌리기: the release found (its sheet is up), a look under way, or
    /// what the last look said.
    @State private var offer: UpdateChecker.Offer?
    /// A beta newer than this copy, looked up when the page opens. Without one the 베타 버전 row
    /// doesn't show: on the latest beta there's nothing to get (user, 2026-11-14).
    @State private var newerBeta: UpdateChecker.Offer?
    @State private var findingStable = false
    @State private var stableMessage: String?

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 96, height: 96)
                        // The icon file is a full square (macOS 26 masks it itself); give it
                        // the same continuous rounded corners here.
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Text("白宫刘海")
                        .font(.title2.weight(.semibold))
                    // Click to copy, for bug reports.
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(version, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.2))
                            copied = false
                        }
                    } label: {
                        Text(copied ? L("복사됨", "Copied", "已复制") : L("버전 \(version)", "Version \(version)", "版本 \(version)"))
                            .monospacedDigit()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L("눌러서 복사", "Click to copy", "点击复制"))
                    Text(L("개발자 Clang_error", "Developer: Clang_error", "开发者：Clang_error"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            // Nothing in it works in this fork (`UpdateChecker.isFork`): its releases are upstream's,
            // another app.
            if !UpdateChecker.isFork { updateSection }
        }
        .sheet(item: $offer) { found in
            OfferSheet(offer: found) { offer = nil }
        }
        .task {
            guard !UpdateChecker.isFork else { return }
            if case .found(let beta) = await updates.findBeta() { newerBeta = beta }
        }
    }

    private var updateSection: some View {
        Section {
            SettingToggle(L("업데이트 자동으로 받기", "Download updates automatically", "自动下载更新"),
                          L(UpdateChecker.runningBeta
                                ? "새 버전을 받아 두고 알림. 베타를 쓰는 중이라 새 베타도 받음"
                                : "새 버전을 받아 두고 알림",
                            UpdateChecker.runningBeta
                                ? "Downloads a new version and tells you. On a beta, new betas too"
                                : "Downloads a new version and tells you", UpdateChecker.runningBeta
                                ? "下载新版本并通知你。测试版用户也会收到新测试版"
                                : "下载新版本并通知你"),
                          isOn: $settings.checkForUpdates)
                .onChange(of: settings.checkForUpdates) { _, _ in updates.syncWithSettings() }
            if settings.checkForUpdates {
                SettingToggle(L("받은 업데이트 자동으로 설치", "Install downloaded updates automatically", "自动安装已下载的更新"),
                              L("에이전트가 쉬고 노치가 닫혀 있을 때 앱을 바꾸고 다시 켬. 끄면 재시작 버튼을 누를 때만 설치",
                                "Replaces the app and reopens it while your agents are idle and the notch is closed. Off, it installs only when you restart for it", "在 Agent 空闲、刘海收起时替换并重新打开 App。关闭后，只在你重启时安装"),
                              isOn: $settings.autoInstallUpdates)
                    .onChange(of: settings.autoInstallUpdates) { _, _ in updates.syncAutoInstall() }
            }
            if let version = updates.readyVersion {
                HStack {
                    Text(L("새 버전 \(version) 준비됨", "Version \(version) is ready", "版本 \(version) 已就绪"))
                    Spacer()
                    Button(L("재시작해서 업데이트", "Restart to Update", "重启以更新")) { updates.install() }
                        .disabled(updates.isInstalling)
                }
            } else if let version = updates.availableVersion {
                HStack {
                    Text(updates.isDownloading
                         ? L("새 버전 \(version) 받는 중…", "Downloading version \(version)…", "正在下载版本 \(version)…")
                         : L("새 버전 \(version)", "Version \(version) available", "有新版本 \(version)"))
                    Spacer()
                    // Also the way when this copy can't replace itself (run from a disk image).
                    Button(L("받기", "Download", "下载")) { NSWorkspace.shared.open(updates.releaseURL) }
                }
            }
            // What the newer version brings, folded until opened.
            if updates.availableVersion != nil || updates.readyVersion != nil, let notes = updates.availableNotes {
                DisclosureGroup(L("변경 사항", "What's new", "新功能")) {
                    ReleaseNotesText(notes: notes)
                        .font(.callout)
                        .padding(.vertical, 6)
                }
            }
            if updates.availableVersion == nil && updates.readyVersion == nil {
                HStack {
                    Text(updates.isChecking ? L("확인 중…", "Checking…", "正在检查…")
                         : updates.checkFailed ? L("확인하지 못함. 인터넷 연결을 확인하세요", "Couldn't check. Check your connection", "检查失败，请确认网络连接")
                         : updates.upToDate ? L("최신 버전입니다", "You're up to date", "已是最新版本")
                         : L("새 버전 확인", "Check for a new version", "检查新版本"))
                    Spacer()
                    Button(L("지금 확인", "Check Now", "立即检查")) { updates.checkNow() }
                        .disabled(updates.isChecking)
                }
            }
            // 베타 받기: only when a newer beta is out; what it brings, then whether to install it
            // (a user's suggestion, 2026-11-14). A release comes later as a normal update.
            // Not when the update above is that same beta (a beta copy gets the next beta as
            // an update): one row for it is enough.
            if let beta = newerBeta, updates.availableVersion != beta.version, updates.readyVersion != beta.version {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("베타 버전", "Beta", "测试版"))
                        Text(L("\(beta.version)이 나왔습니다", "\(beta.version) is out", "\(beta.version) 已发布"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("베타 받기", "Get Beta", "获取测试版")) {
                        updates.clearOfferInstall()
                        offer = beta
                    }
                    .disabled(findingStable || updates.isDownloading || updates.isInstalling)
                }
            }
            // 정식으로 되돌리기: only while a beta runs; back to the latest release.
            if UpdateChecker.runningBeta {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("정식 버전", "Release", "正式版"))
                        Text(findingStable ? L("확인 중…", "Checking…", "正在检查…")
                             : stableMessage ?? L("베타를 그만 쓰고 최신 정식 버전으로 돌아갑니다", "Leave the beta for the latest release", "离开测试版，换回最新正式版"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("정식으로 되돌리기", "Back to Release", "回到正式版")) {
                        findingStable = true
                        stableMessage = nil
                        Task {
                            let result = await updates.findStable()
                            findingStable = false
                            switch result {
                            case .found(let found):
                                updates.clearOfferInstall()
                                offer = found
                            case .none, .failed:
                                stableMessage = L("확인하지 못함. 인터넷 연결을 확인하세요", "Couldn't check. Check your connection", "检查失败，请确认网络连接")
                            }
                        }
                    }
                    .disabled(findingStable || updates.isDownloading || updates.isInstalling)
                }
            }
        } header: {
            Text(L("업데이트", "Updates", "更新"))
        }
    }
}

/// 베타 받기's and 정식으로 되돌리기's question: the version, what it means, the beta's notes, and
/// go ahead or not.
private struct OfferSheet: View {
    let offer: UpdateChecker.Offer
    let close: () -> Void
    @ObservedObject private var updates = UpdateChecker.shared
    /// This copy can put an update in place itself; otherwise the release page is the way.
    private let installsHere: Bool

    init(offer: UpdateChecker.Offer, close: @escaping () -> Void) {
        self.offer = offer
        self.close = close
        installsHere = offer.image != nil && UpdateInstaller.runningDeveloperIDTeam() != nil
            && UpdateInstaller.canReplaceRunningApp()
    }

    private var back: Bool { offer.kind == .stable }
    private var downloading: Bool { updates.offerInstall == .downloading }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                Text(back ? L("정식 \(offer.version)으로 되돌리기", "Back to \(offer.version)", "回到 \(offer.version)") : "ClangNotch \(offer.version)")
                    .font(.title3.weight(.semibold))
                Text(back
                     ? L("베타 \(UpdateChecker.currentVersion)에서 정식 \(offer.version)으로 돌아갑니다. 베타에서만 있던 기능은 제거됩니다.",
                         "From beta \(UpdateChecker.currentVersion) back to \(offer.version). What only the beta had is removed.", "从测试版 \(UpdateChecker.currentVersion) 回到 \(offer.version)。只有测试版才有的功能会被移除。")
                     : L("시험판이라 문제가 있을 수 있습니다.",
                         "A test version, so something may break.", "这是测试版本，可能会出问题。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 24)
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
            if back {
                Spacer(minLength: 0)
            } else {
                Text(L("이 베타에 들어간 내용", "What's in this beta", "本测试版的内容"))
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                ScrollView {
                    ReleaseNotesText(notes: offer.notes.isEmpty ? L("적힌 변경 사항이 없습니다.", "No notes were written for it.", "这个版本没有写更新说明。") : offer.notes)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 8)
                }
            }
            Divider()
            HStack(spacing: 8) {
                if case .failed(let message) = updates.offerInstall {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if downloading {
                    ProgressView().controlSize(.small)
                    Text(L("받는 중…", "Downloading…", "正在下载…")).font(.caption)
                }
                Spacer()
                Button(L("취소", "Cancel", "取消"), action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(downloading)
                if installsHere, updates.offerInstall == .idle || downloading {
                    Button(back ? L("되돌리고 재시작", "Go Back and Restart", "回退并重启") : L("설치하고 재시작", "Install and Restart", "安装并重启")) {
                        updates.installOffer(offer)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(downloading)
                } else {
                    Button(L("릴리스 페이지에서 받기", "Get It on the Release Page", "到发布页获取")) {
                        NSWorkspace.shared.open(offer.page)
                        close()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 460, height: back ? 290 : 500)
    }
}

// MARK: - Notch

/// The notch itself: which tabs exist, in what order, and how it opens.
struct NotchSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var displays = NotchDetector.displays

    /// A dropdown's time: a bordered box to type the seconds in, and − / + beside it. Typed
    /// values outside 2…60 are brought back into range.
    /// In a grouped Form a bare HStack with a text field becomes a label column with the field
    /// dropped below it (user's screenshot, 2026-11-12); LabeledContent keeps one centred row.
    private func foldRow(_ title: String, _ seconds: Binding<Int>, range: ClosedRange<Int> = 2...60) -> some View {
        LabeledContent(title) {
            HStack(alignment: .center, spacing: 6) {
                TextField("", value: Binding(get: { seconds.wrappedValue },
                                             set: { seconds.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                          format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                Text(L("초", "s", "秒"))
                    .foregroundColor(.secondary)
                Stepper("", value: seconds, in: range)
                    .labelsHidden()
            }
        }
    }

    var body: some View {
        Form {
            Section {
                NotchAppearancePicker(selection: $settings.notchAppearance)
                if settings.notchAppearance == NotchAppearanceMode.wallpaper.rawValue {
                    WallpaperColorSource(settings: settings)
                }
            } header: {
                Text(L("노치 색", "Notch color", "刘海颜色"))
            }

            Section {
                Picker(L("표시할 디스플레이", "Display", "显示器"), selection: $settings.notchDisplay) {
                    Text(L("주 디스플레이", "Main display", "主显示器")).tag(NotchDetector.mainDisplay)
                    // The main display is the row above; by name only once it was picked by name.
                    ForEach(displays.filter { !$0.isMain || $0.uuid == settings.notchDisplay }, id: \.uuid) { display in
                        Text(display.name).tag(display.uuid)
                    }
                    // The picked one unplugged: it stays picked, and the notch is on the main display.
                    if settings.notchDisplay != NotchDetector.mainDisplay,
                       !displays.contains(where: { $0.uuid == settings.notchDisplay }) {
                        Text(L("연결 안 된 디스플레이", "Disconnected display", "已断开的显示器")).tag(settings.notchDisplay)
                    }
                }
                .onChange(of: settings.notchDisplay) { _, _ in NotchDetector.displayChoiceChanged() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                    displays = NotchDetector.displays
                }
                SettingToggle(L("전체 화면에서도 표시", "Show in full screen", "全屏时也显示"),
                              L("전체 화면 앱 위에도 노치 유지", "Keeps the notch over full-screen apps", "在全屏 App 上方也显示刘海"),
                              isOn: $settings.keepNotchInFullScreen)
            } header: {
                Text(L("표시", "Visibility", "显示"))
            }

            Section {
                NotchTabOrderView()
            } header: {
                Text(L("탭", "Tabs", "标签页"))
            }

            Section {
                Picker(L("펼치는 방법", "Opens", "打开方式"), selection: $settings.notchOpensOnHover) {
                    Text(L("올리면 펼치기", "On hover", "碰到展开")).tag(true)
                    Text(L("누르면 펼치기", "On click", "点击展开")).tag(false)
                }
                .pickerStyle(.segmented)
                // These two only mean something while resting opens the notch: under it, indented.
                if settings.notchOpensOnHover {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("열리기까지 기다리는 시간", "Delay before opening", "打开前的延迟"))
                            Spacer()
                            Text(String(format: L("%.1f초", "%.1fs", "%.1f 秒"), settings.notchOpenDelay))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $settings.notchOpenDelay, in: 0...1, step: 0.05)
                        Text(L("커서를 노치에 위 시간만큼 올려 둬야 열림",
                               "Opens after the cursor rests on the notch this long", "光标在刘海上停留这么久后打开"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 20)
                    SettingToggle(L("열릴 때 햅틱", "Haptic on open", "打开时震动反馈"),
                                  L("노치가 펼쳐질 때 트랙패드 햅틱", "Trackpad haptic when the notch opens", "刘海打开时触控板震动"),
                                  isOn: $settings.notchHapticsEnabled)
                        .padding(.leading, 20)
                }
                SettingToggle(L("간결한 날개", "Compact wings", "紧凑侧翼"),
                              L("닫힌 노치 양옆에 아이콘과 숫자만 표시(작업 중인 세션 수 등), 도구 이름, Done, 경과 시간은 숨김",
                                "The closed notch's wings show only icons and numbers (sessions at work and so on), not the tool name, Done or the elapsed time",
                                "收起时刘海两侧只显示图标和数字（如工作中的会话数），不显示工具名、完成和耗时"),
                              isOn: $settings.compactWings)
                SettingToggle(L("노치앱으로 인해 가려진 메뉴바 아이콘 보이기", "Show menu bar icons the notch app covers", "显示被刘海挡住的菜单栏图标"),
                              L("노치가 펼쳐져 가려지는 부분에 커서를 올리면, 배경이 옅어져 뒤의 메뉴바가 보이고 클릭할 수 있게 됩니다. "
                                    + (settings.notchOpensOnHover ? "노치는 가운데에 올려야 펼쳐짐." : "노치는 가운데를 눌러야 펼쳐짐."),
                                "With the cursor on a part the widened notch covers, its background fades so the menu bar behind it shows and can be clicked. "
                                    + (settings.notchOpensOnHover ? "The notch opens from its middle." : "A click on its middle opens the notch."),
                                "光标停在加宽刘海挡住的位置时，刘海背景会变淡，露出后面的菜单栏并可点击。"
                                    + (settings.notchOpensOnHover ? "从中间悬停打开刘海。" : "点击中间打开刘海。")),
                              isOn: $settings.wingStepAside)
                if settings.wingStepAside {
                    SettingToggle(L("툴팁 표시", "Show the tooltip", "显示提示"),
                                  L("날개가 비켜나 있는 동안 노치 아래에 \"\(WingOpenHint.words)\"를 띄움",
                                    "While a wing is aside, \"\(WingOpenHint.words)\" shows under the notch", "侧翼移开时，在刘海下方显示「\(WingOpenHint.words)」"),
                                  isOn: $settings.wingOpenHint)
                        .padding(.leading, 20)
                }
                SettingToggle(L("끝날 때 햅틱", "Haptic when done", "完成时震动反馈"),
                              L("세션이 작업을 끝내면 트랙패드 햅틱", "Trackpad haptic when a session finishes", "会话完成时触控板震动"),
                              isOn: $settings.doneHapticsEnabled)
                if (settings.notchOpensOnHover && settings.notchHapticsEnabled) || settings.doneHapticsEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("햅틱 세기", "Haptic strength", "震动强度"))
                            Spacer()
                            Text("\(settings.notchHapticStrength)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: Binding(get: { Double(settings.notchHapticStrength) },
                                              set: { settings.notchHapticStrength = Int($0.rounded()) }),
                               in: 1...8, step: 1)
                            .onChange(of: settings.notchHapticStrength) { _, strength in
                                TrackpadHaptics.tap(strength: strength)
                            }
                    }
                }
            } header: {
                Text(L("열기와 햅틱", "Opening and haptics", "打开与震动"))
            }

            Section {
                foldRow(L("응답 대기", "Waiting for you", "等你回应"), $settings.foldSecondsDone)
                foldRow(L("재생 중", "Now playing", "正在播放"), $settings.foldSecondsMedia)
                foldRow(L("에어팟", "AirPods", "AirPods"), $settings.foldSecondsAirPods)
                foldRow(L("에어팟 맥스, 헤드셋, 뚜껑 닫힌 채 낀 에어팟", "AirPods Max, headsets, buds worn with the lid shut", "AirPods Max、头戴耳机，以及合盖时戴着的耳塞"),
                        $settings.foldSecondsHeadphones)
                foldRow(L("맥 배터리 부족", "Mac low battery", "Mac 电量低"), $settings.foldSecondsMac)
                foldRow(L("테더링", "Tethering", "网络共享"), $settings.foldSecondsTether)
                foldRow(L("속도", "Speed test", "测速"), $settings.foldSecondsSpeed)
                foldRow(L("복사", "Copy", "复制"), $settings.foldSecondsCopy, range: 1...60)
                Text(L("다 내려온 뒤부터 카운트 시작. 커서를 올려 두면 멈춤. 에어팟, 맥 드롭다운은 '자동으로 접기'를 켰을 때만(맥스, 헤드셋, 뚜껑 닫힌 채 낀 에어팟은 늘 접힘)",
                       "Counted from when it is all the way down. Paused while the cursor is on it. AirPods and Mac dropdowns only with their auto-fold on (Max, headsets and buds worn with the lid shut always fold)", "从完全展开时开始计时，光标停在上面时暂停。AirPods 和 Mac 的下拉提示只在开启自动收起时生效（Max、头戴耳机和合盖时戴的耳塞总会收起）"))
                    .font(.caption).foregroundColor(.secondary)
            } header: {
                Text(L("드롭다운 머무는 시간", "How long dropdowns stay", "下拉提示停留多久"))
            }
        }
    }
}

// MARK: - Features

/// The utility features behind the notch's tabs.
struct FeaturesSettingsTab: View {
    @ObservedObject var settings: AppSettings
    /// Holds the Accessibility answer the three switches below need.
    @ObservedObject private var keyboardLock = KeyboardLockManager.shared

    @State private var audioCaptureGranted = AudioCapturePermission.isGranted

    /// A caption says which permission its switch needs only while that permission is missing
    /// (user, 2026-11-15).
    private var needsAccessibility: String {
        keyboardLock.hasAccessibilityPermission ? "" : L(". \(MacPermission.control) 권한 필요", ". Needs \(MacPermission.control)", "。需要「\(MacPermission.control)」权限")
    }
    private var needsAudioCapture: String {
        audioCaptureGranted ? "" : L(". 시스템 오디오 녹음 권한 필요", ". Needs System Audio Recording", "。需要「系统录音」权限")
    }

    /// Turning on a switch that needs Accessibility asks for it straight away.
    private func askForAccessibility(_ on: Bool) {
        guard on, !keyboardLock.hasAccessibilityPermission else { return }
        keyboardLock.requestPermission()
    }

    var body: some View {
        Form {
            Section {
                SettingToggle(L("클립보드 기록", "Clipboard history", "剪贴板历史"),
                              L("최근 복사한 글, 이미지, 파일. 파일은 위치만 기억하고, 앱이 종료되면 기록은 모두 삭제됨",
                                "Recently copied text, images and files. Files by their location; the whole history is cleared when the app quits", "最近复制的文字、图片和文件。文件只记位置；App 退出后，历史全部清空"),
                              isOn: $settings.enableClipboardHistory)
                    .onChange(of: settings.enableClipboardHistory) { _, _ in
                        ClipboardManager.shared.syncWithSettings()
                    }
                if settings.enableClipboardHistory {
                    CopyDropdownPicker(settings: settings)
                        .padding(.leading, 20)
                }
                SettingToggle(L("앱별 볼륨 믹서", "Per-app volume mixer", "按 App 调音量"),
                              L("앱마다 소리 크기 조절", "Volume per app", "每个 App 的音量") + needsAudioCapture,
                              isOn: $settings.enableAudioMixer)
                    .onChange(of: settings.enableAudioMixer) { _, on in
                        if on { AudioMixerManager.shared.start() } else { AudioMixerManager.shared.stop() }
                    }
                SettingToggle(L("Sidecar 빠른 연결", "Sidecar quick-connect", "Sidecar 快速连接"),
                              L("iPad를 보조 화면으로 바로 연결", "Connect an iPad as a second display", "把 iPad 连成第二块屏幕"),
                              isOn: $settings.enableSidecar)
                    .onChange(of: settings.enableSidecar) { _, on in
                        // The Sidecar tab starts it when shown.
                        if !on { SidecarManager.shared.stop() }
                    }
                SettingToggle(L("배터리 잔량", "Battery levels", "电量"),
                              L("Mac, 블루투스 기기, iPhone의 배터리", "The Mac, Bluetooth accessories and iPhone", "Mac、蓝牙配件和 iPhone"),
                              isOn: $settings.enableBattery)
                    .onChange(of: settings.enableBattery) { _, on in
                        if on { BatteryManager.shared.startMonitoring() } else { BatteryManager.shared.stopMonitoring() }
                    }
                EnergyHelperRow()
                    .padding(.leading, 20)
                SettingToggle(L("인터넷 속도 측정", "Internet speed test", "网速测试"),
                              L("측정할 때만 네트워크 사용", "Uses the network only while testing", "只在测速时使用网络"),
                              isOn: $settings.enableSpeedTest)
                if !keyboardLock.hasAccessibilityPermission
                    && (settings.enableKeyboardLock || settings.centerSystemBanners || settings.enableSoftwareVolume) {
                    AccessibilityMissingRow(permission: keyboardLock)
                }
                SettingToggle(L("키보드 잠금", "Keyboard lock", "键盘锁"),
                              L("키보드 입력 잠금", "Locks keyboard input", "锁住键盘输入") + needsAccessibility,
                              isOn: $settings.enableKeyboardLock)
                    .onChange(of: settings.enableKeyboardLock) { _, on in askForAccessibility(on) }
            } header: {
                Text(L("노치 탭", "Notch tabs", "刘海标签页"))
            }

            // 조절창: the volume and brightness HUD and what goes with it.
            Section {
                SettingToggle(L("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD", "替换音量和亮度提示"),
                              L("macOS 볼륨, 밝기 표시 대신 메뉴 막대 아래 조절창 사용. 에어팟이나 맥스에서 크라운, 제스처로 바꾼 소리는 macOS 표시도 함께 표시됨",
                                "A HUD under the menu bar instead of macOS's volume and brightness display. Volume changed on AirPods or AirPods Max (crown, gestures) still shows macOS's display too", "用菜单栏下方的提示框代替 macOS 自带的音量和亮度显示。在 AirPods 或 AirPods Max 上调音量（表冠、手势）时，macOS 自带的显示仍会出现") + needsAccessibility,
                              isOn: $settings.centerSystemBanners)
                    .onChange(of: settings.centerSystemBanners) { _, on in
                        SystemBannerCenterer.shared.syncWithSettings()
                        askForAccessibility(on)
                    }
                // Only means something while the HUD switch takes the keys: shown under it, indented.
                if settings.centerSystemBanners {
                    Picker(L("조절창 위치", "HUD position", "提示框位置"), selection: $settings.osdPosition) {
                        Text(L("왼쪽", "Left", "左侧")).tag("left")
                        Text(L("가운데", "Center", "居中")).tag("center")
                        Text(L("오른쪽", "Right", "右侧")).tag("right")
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 20)
                    SettingToggle(L("밝기 조절키를 다른 앱에 넘기기", "Leave the brightness keys to other apps", "把亮度键留给其他 App"),
                                  L("MonitorControl, Lunar, BetterDisplay로 외부 모니터 밝기까지 조절할 때 켜기. 외부 모니터가 연결돼 있을 때만 넘김",
                                    "On when MonitorControl, Lunar or BetterDisplay sets external displays too. Only while an external display is connected", "当 MonitorControl、Lunar 或 BetterDisplay 也在调外接显示器时打开。只在连着外接显示器时生效"),
                                  isOn: $settings.passBrightnessKeys)
                        .padding(.leading, 20)
                    if settings.passBrightnessKeys {
                        SettingToggle(L("노치앱의 밝기 조절창 보이기", "Show the notch app's brightness HUD", "显示本 App 的亮度提示框"),
                                      isOn: $settings.showPassedBrightnessHUD)
                            .padding(.leading, 40)
                    }
                }
                // Its own switch: it keeps the volume key tap up even with the HUD switch off.
                SettingToggle(L("볼륨 조절 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control", "给没有音量控制的显示器调音量"),
                              L("HDMI, DisplayPort 스피커로 가는 소리를 가로채 줄여서 다시 재생",
                                "Intercepts sound headed to HDMI or DisplayPort speakers and replays it quieter", "拦截送往 HDMI 或 DisplayPort 扬声器的声音，调小后再播放") + needsAccessibility,
                              isOn: $settings.enableSoftwareVolume)
                    .onChange(of: settings.enableSoftwareVolume) { _, on in
                        SoftwareVolume.shared.syncWithSettings()
                        askForAccessibility(on)
                    }
                if settings.enableSoftwareVolume {
                    SoftwareVolumeExcludedApps(settings: settings)
                }
            } header: {
                Text(L("조절창", "HUD", "提示框"))
            }
            // 에어팟 드롭다운: every switch for the card that drops under the notch, apart from the
            // features above now that there are several of them (2026-11-12).
            Section {
                SettingToggle(L("에어팟 연결 알림", "AirPods connection dropdown", "AirPods 连接提示"),
                              L("에어팟이나 블루투스 헤드셋을 연결하면 노치 아래에 이름과 잔량 표시. 배터리 잔량이 켜져 있어야 함",
                                "Name and battery under the notch when AirPods or a Bluetooth headset connect. Needs Battery levels", "AirPods 或蓝牙耳机连接时，在刘海下方显示名称和电量。需要打开「电量」"),
                              isOn: $settings.enableAirPodsDropdown)
                    .disabled(!settings.enableBattery)
                // Only means something with the card on: shown under it, indented.
                if settings.enableAirPodsDropdown {
                    SettingToggle(L("에어팟 연결 알림 자동으로 접기", "Fold the AirPods dropdown by itself", "AirPods 提示自动收起"),
                                  isOn: $settings.airPodsDropdownAutoHide)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
                SettingToggle(L("에어팟, 헤드셋 배터리 부족 시 드롭다운", "Dropdown when AirPods or a headset run low", "AirPods 或耳机电量低时提示"),
                              L("에어팟, 에어팟 맥스, 헤드셋이 20%, 10%가 되면 한 번씩. 30% 이상으로 충전될 때까지 다시 안 뜸",
                                "Once at 20% and once at 10% for AirPods, AirPods Max and headsets. Not again until charged back to 30%", "AirPods、AirPods Max 和耳机在 20% 和 10% 时各提示一次。充回 30% 之前不再提示"),
                              isOn: $settings.airPodsLowBatteryDropdown)
                    .disabled(!settings.enableBattery)
                if settings.airPodsLowBatteryDropdown {
                    SettingToggle(L("알림센터로 보내기", "Send to Notification Center", "发送到通知中心"),
                                  L("기기들의 배터리 부족 알림이 알림센터에도 표시됨", "These devices' low battery alerts show in Notification Center too", "这些设备的低电量提醒也会出现在通知中心"),
                                  isOn: $settings.airPodsLowBatteryNotification)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
                SettingToggle(L("맥 배터리 부족 시 드롭다운", "Dropdown when this Mac runs low", "这台 Mac 电量低时提示"),
                              L("이 맥의 모델 그림으로 20%, 10%가 되면 한 번씩. 충전 중엔 안 뜸",
                                "Drawn as this Mac's model, once at 20% and once at 10%. Not while charging", "以这台 Mac 的机型图示，在 20% 和 10% 时各提示一次。充电时不提示"),
                              isOn: $settings.macLowBatteryDropdown)
                    .disabled(!settings.enableBattery)
                if settings.macLowBatteryDropdown {
                    SettingToggle(L("맥 배터리 부족 드롭다운 자동으로 접기", "Fold this Mac's dropdown by itself", "Mac 提示自动收起"),
                                  isOn: $settings.macLowBatteryAutoHide)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
            } header: {
                Text(L("에어팟 드롭다운", "AirPods dropdown", "AirPods 提示"))
            }
            Section {
                SettingToggle(L("지금 재생 표시", "Show what's playing", "显示正在播放"),
                              L("음악, 영상이 재생되면 닫힌 노치 왼쪽에 앨범 그림, 오른쪽에 음파. 에이전트가 일하거나 테더링 중이면 오른쪽 끝에 작은 음파만. MacOS의 '지금 재생'을 읽음",
                                "While music or a video plays, the closed notch shows its artwork on the left and bars on the right. While the agents work or you tether, just small bars at the right edge. Reads macOS's Now Playing", "播放音乐或视频时，收起的刘海左边显示封面，右边显示音柱。Agent 工作或网络共享时，只在右侧边缘显示小音柱。读取的是 macOS 的「正在播放」"),
                              isOn: $settings.enableNowPlaying)
                    .onChange(of: settings.enableNowPlaying) { NowPlayingMonitor.shared.sync() }
                if settings.enableNowPlaying {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("미디어 드롭다운 표시", "Show the media dropdown", "显示媒体下拉提示"))
                        MediaDropdownStylePicker(settings: settings)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 20)
                    SettingToggle(L("소리에 맞춰 음파 움직이기", "Move the bars with the sound", "音柱随声音跳动"),
                                  L("재생 중인 앱의 소리를 읽어 음파를 움직임", "Reads the sound of the app that plays to move the bars", "读取正在播放的 App 的声音来驱动音柱")
                                    + needsAudioCapture + L(". 소리를 녹음하거나 저장하지 않음.", ". Nothing is recorded or saved.", "。不会录制或保存任何内容。"),
                                  isOn: $settings.enableNowPlayingLevels)
                        .padding(.leading, 20)
                        .onChange(of: settings.enableNowPlayingLevels) {
                            NowPlayingLevels.shared.follow(NowPlayingMonitor.shared.nowPlaying)
                        }
                    SettingToggle(L("에이전트가 일할 때도 작은 음파 표시", "Small bars while the agents work", "Agent 工作时显示小音柱"),
                                  L("에이전트가 일하거나 테더링 중이면 날개 오른쪽 끝에 작은 음파를 표시.",
                                    "While the agents work or you tether, small bars show at the right wing's edge.", "Agent 工作或网络共享时，右侧翼边缘显示小音柱。"),
                                  isOn: $settings.nowPlayingMiniWhileWorking)
                        .padding(.leading, 20)
                    Picker(L("재생을 멈추면 날개 숨기기", "When playback stops, hide the wings", "停止播放后隐藏侧翼"), selection: $settings.nowPlayingHideAfterStop) {
                        Text(L("즉시", "Immediately", "立即")).tag("now")
                        Text(L("잠시 뒤 (1.5초)", "After a moment (1.5 s)", "稍等一下（1.5 秒）")).tag("later")
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 20)
                }
            } header: {
                Text(L("미디어", "Media", "媒体"))
            }
        }
        // Back from System Settings with the permission given: the note goes.
        .onAppear { audioCaptureGranted = AudioCapturePermission.isGranted }
    }
}

/// 권한 안내 줄: 키보드 잠금, 볼륨, 밝기 표시 바꾸기 and 모니터 소리 줄이기 do nothing without
/// Accessibility. After a signature change (a development build swapped for a release) the old
/// entry can still show as on in System Settings without counting, hence the remove-and-add hint.
private struct AccessibilityMissingRow: View {
    @ObservedObject var permission: KeyboardLockManager

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("\(MacPermission.control) 권한이 없어 아래 키보드 잠금과 볼륨, 밝기 표시 바꾸기와 모니터 소리 줄이기가 동작하지 않습니다",
                       "Without \(MacPermission.control), Keyboard lock, the volume and brightness HUD and monitor volume below do nothing", "没有「\(MacPermission.control)」权限时，键盘锁、音量和亮度提示框以及下面的显示器音量都不起作用"))
                Text(L("이미 켜져 있는데도 이 줄이 보이면 목록에서 白宫刘海를 −로 지우고 다시 추가",
                       "If 白宫刘海 is already on there, remove it with − and add it again", "如果列表里已有白宫刘海，用 − 删掉后再重新添加"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L("권한 열기…", "Open Settings…", "打开设置…")) {
                permission.requestPermission()
                if !permission.hasAccessibilityPermission { permission.openAccessibilitySettings() }
            }
        }
        // Back from System Settings with the permission given: the row goes away.
        .onAppear { permission.refreshPermissionStatus() }
    }
}

/// Apps "볼륨 조절 안 되는 모니터 소리 줄이기" leaves alone, so they keep their own sound path
/// (a screen-share that skips its own audio, say). Stored as bundle IDs.
private struct SoftwareVolumeExcludedApps: View {
    @ObservedObject var settings: AppSettings

    private var bundleIDs: [String] {
        settings.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("제외할 앱", "Apps left out", "排除的 App"))
            Text(L("가로채지 않아 볼륨 키로 안 줄어듦. 화면 공유에 다른 사람 소리가 섞이는 앱(디스코드 등)",
                   "Not intercepted, so the volume keys don't turn them down. Apps whose screen share picks up other people's voices (Discord, …)", "不拦截，所以音量键调不小它们。适合屏幕共享时会收到别人声音的 App（Discord 等）"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(bundleIDs, id: \.self) { id in
                HStack(spacing: 8) {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                    Spacer()
                    Button {
                        set(bundleIDs.filter { $0 != id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button(L("앱 추가…", "Add App…", "添加 App…"), action: add)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        set(bundleIDs + added.filter { !bundleIDs.contains($0) })
    }

    private func set(_ ids: [String]) {
        settings.softwareVolumeExcludedApps = ids.joined(separator: "\n")
        SoftwareVolume.shared.apply()
    }
}

// MARK: - Network

/// Wi-Fi name, the SKT shared-data balance and tethering places.
struct NetworkSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var network = NetworkInfoManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("Wi-Fi 이름 표시", "Show Wi-Fi name", "显示 Wi-Fi 名称"),
                              L("Speed 탭과 아래 기능에 사용. MacOS가 위치 권한 요구(위치는 다른 곳에 사용하지 않음)",
                                "Used by the Speed tab and the features below. MacOS requires Location access (used for nothing else)", "网速标签页和下面的功能会用到。macOS 要求「定位」权限（不作他用）"),
                              isOn: $settings.enableNetworkName)
                    .onChange(of: settings.enableNetworkName) { _, on in
                        if on { network.requestAccess() } else { network.refresh() }
                    }
                if settings.enableNetworkName {
                    LabeledContent(L("위치 서비스", "Location Services", "定位服务")) {
                        HStack(spacing: 8) {
                            Text(networkPermissionStatus)
                                .foregroundColor(.secondary)
                            if !network.hasLocationAccess {
                                Button(network.authorization == .notDetermined ? L("허용…", "Allow…", "允许…") : L("시스템 설정 열기", "Open System Settings", "打开系统设置")) {
                                    network.requestAccess()
                                }
                            }
                        }
                    }
                }
            } header: {
                Text(L("네트워크 이름", "Network name", "网络名称"))
            }

            TWorldSettingsView()

            TetherPlacesSettingsView()
        }
    }

    private var networkPermissionStatus: String {
        switch network.authorization {
        case .authorizedAlways: return L("허용됨", "Allowed", "已允许")
        case .denied:           return L("거부됨", "Denied", "已拒绝")
        case .restricted:       return L("제한됨", "Restricted", "受限")
        case .notDetermined:    return L("아직 요청 안 함", "Not asked yet", "尚未询问")
        @unknown default:       return L("사용 불가", "Unavailable", "不可用")
        }
    }
}

// MARK: - Agents

/// Which coding agents are tracked, and how their activity reads in the notch.
/// The shared settings first, then one section per agent, so nothing about an agent is
/// split across the page.
struct AgentsSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var remote = RemoteClaudeManager.shared
    @ObservedObject private var remoteCodex = RemoteCodexManager.shared

    /// One switch per agent: showing it in the notch and reading its session logs go together.
    private var claudeEnabled: Binding<Bool> { $settings.showSourceClaudeCode }
    private var codexEnabled: Binding<Bool> { $settings.showSourceCodex }

    var body: some View {
        Form {
            Section {
                Toggle(L("효과음", "Sounds", "声音"), isOn: $settings.notchSoundsEnabled)
                HStack(spacing: 8) {
                    Text(L("효과음 크기", "Sound volume", "音量"))
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    // Letting go plays the done sound at the new level.
                    Slider(value: $settings.notchSoundsVolume, in: 0...1) { editing in
                        if !editing { NotchSounds.playDone() }
                    }
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .disabled(!settings.notchSoundsEnabled)
                Picker(L("답을 기다리면 한 번 더 알림", "Remind once while waiting", "还在等时再提醒一次"), selection: $settings.attentionReminderMinutes) {
                    Text(L("안 함", "Never", "从不")).tag(0)
                    Text(L("3분 뒤", "After 3 min", "3 分钟后")).tag(3)
                    Text(L("5분 뒤", "After 5 min", "5 分钟后")).tag(5)
                    Text(L("10분 뒤", "After 10 min", "10 分钟后")).tag(10)
                }
                .disabled(!settings.notchSoundsEnabled)
                Toggle(L("화면이 잠겨 있으면 소리 끄기", "Mute while the screen is locked", "锁屏时静音"), isOn: $settings.muteSoundsWhenLocked)
                    .disabled(!settings.notchSoundsEnabled)
                // Typed like the dropdown times (설정 -> 노치): LabeledContent keeps one centred row.
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(L("쉬는 세션이 목록에 남는 시간", "How long a quiet session stays listed", "空闲会话保留多久")) {
                        HStack(alignment: .center, spacing: 6) {
                            let range = SessionRetention.hoursRange
                            TextField("", value: Binding(get: { settings.sessionKeepHours },
                                                         set: { settings.sessionKeepHours = min(range.upperBound, max(range.lowerBound, $0)) }),
                                      format: .number)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(width: 46)
                            Text(L("시간", "h", "小时"))
                                .foregroundColor(.secondary)
                            Stepper("", value: $settings.sessionKeepHours, in: range)
                                .labelsHidden()
                        }
                    }
                    Text(L("마지막 활동 뒤 이 시간이 지나면 세션이 목록에서 빠짐(1~72시간). Mac을 시스템 종료하면 목록을 한 번 비우고, 재시동하면 그대로 둠. 일하는 중이거나 초록 점이 있는 세션은 유지되고, 본 세션은 본 때부터 다시 셈. 예약 작업이나 프로그램이 시작한 세션은 끝나고 30분 뒤 빠짐. 우클릭해 고정하면 계속 유지됨",
                           "A session leaves the list this long after its last activity (1–72 h). Shutting the Mac down clears the list once, a restart leaves it. Working sessions and those with a green dot stay; once looked at, the time starts over. One a schedule or a program started leaves 30 min after it finishes. Right-click a session to pin it and it stays",
                           "会话在最后一次活动后这么久离开列表（1–72 小时）。Mac 关机会清空一次列表，重启不清。工作中的和带绿点的会一直留着，看过以后从那时重新计时。定时任务或程序发起的会话做完 30 分钟后离开。右键点会话可以固定，固定后一直保留"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingToggle(L("사용량 추정", "Usage forecast", "用量预测"),
                              L("지금 속도로 쓰면 리셋 때 몇 %일지 예측",
                                "Predicts the % at reset at the current pace", "按当前速度预测重置时的百分比"),
                              isOn: $settings.usagePaceEnabled)
                SettingToggle(L("컨텍스트 막대 표시", "Show context bar", "显示上下文条"),
                              L("세션 화면 맨 위에 컨텍스트를 얼마나 썼는지 표시",
                                "How much context is used, atop the session view", "在会话视图顶部显示上下文用了多少"),
                              isOn: $settings.showContextProgress)
                // Covers Codex approvals too, so it isn't under Claude Code.
                SettingToggle(L("권한 대기 표시", "Show waiting permissions", "显示权限等待"),
                              L("새 권한은 끄더라도 내려옴. 끄면 원래 앱으로 돌아간 권한은 닫힌 노치의 빨간 숫자와 목록 위 카드에서 빠지고 다시 알리지도 않음",
                                "A new one comes down either way. Off, those back with their own app are left out of the red number on the closed notch, the cards above the list and the reminder", "新来的权限开着关着都会弹出。关掉后，已经交回原应用的不算进收起的刘海上的红色数字，列表上方不留卡片，也不再提醒"),
                              isOn: $settings.showPermissionIndicator)
                    .disabled(!claudeEnabled.wrappedValue && !codexEnabled.wrappedValue)
            } header: {
                Text(L("공통, Claude Code, Codex, Antigravity", "Shared, Claude Code, Codex, Antigravity", "通用、Claude Code、Codex、Antigravity"))
            }

            Section {
                Toggle(L("사용", "Enabled", "启用"), isOn: claudeEnabled)
                    .onChange(of: settings.showSourceClaudeCode) {
                        ClaudeCodeManager.shared.syncHooks()
                        ClaudeUsageManager.shared.sync()
                        remote.apply()
                    }
                Toggle(L("할 일 목록 표시 (Current Tasks 카드)", "Show todo list (Current Tasks card)", "显示待办列表（「当前任务」卡片）"), isOn: $settings.showTodoList)
                    .disabled(!claudeEnabled.wrappedValue && !settings.showSourceGemini)
                SettingToggle(L("사용량 한도 추적", "Enable usage quota tracking", "启用用量额度追踪"),
                              L("Claude Code 로그인 정보로 5시간, 주간 한도 확인",
                                "Checks the 5-hour and weekly limits with Claude Code's sign-in", "用 Claude Code 的登录信息查看 5 小时和每周额度"),
                              isOn: $settings.enableClaudeUsage)
                    .disabled(!claudeEnabled.wrappedValue)
                    .onChange(of: settings.enableClaudeUsage) { ClaudeUsageManager.shared.sync() }
                if settings.enableClaudeUsage {
                    ClaudeUsageSettingsView()
                        .disabled(!claudeEnabled.wrappedValue)
                }
                Toggle(L("플랜 표시 (사용량 카드)", "Show plan (usage card)", "显示套餐（用量卡片）"), isOn: $settings.showClaudePlan)
                    .disabled(!claudeEnabled.wrappedValue || !settings.enableClaudeUsage)
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH", "通过 SSH 的远程会话"),
                              L("SSH로 접속되는 다른 컴퓨터에서 도는 Claude Code 세션도 이 노치에 표시",
                                "Also shows Claude Code sessions running on other computers you reach over SSH", "也显示你通过 SSH 连到的其他电脑上运行的 Claude Code 会话"),
                              isOn: $settings.remoteClaudeEnabled)
                    .disabled(!claudeEnabled.wrappedValue)
                    .onChange(of: settings.remoteClaudeEnabled) { remote.sync() }
                if settings.remoteClaudeEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteClaudeHosts, statuses: remote.statuses,
                        details: [
                            L("리눅스, 맥 컴퓨터: 그 컴퓨터의 ~/.claude에 훅 스크립트(clangnotch-hook.sh)를 넣고 settings.json에 훅 항목을 추가함. 원래 파일은 settings.json.clangnotch-bak으로 남음. 작업 중, 질문, 권한 대기, 완료를 모두 표시함. 선택지가 있는 질문은 노치에서 바로 답할 수 있음",
                              "Linux and macOS: puts a hook script (clangnotch-hook.sh) in that computer's ~/.claude and adds hook entries to settings.json. The original is kept as settings.json.clangnotch-bak. Working, questions, approvals and Done all show, and a question with options can be answered from the notch", "Linux 和 macOS：在那台电脑的 ~/.claude 里放一个 hook 脚本（clangnotch-hook.sh），并在 settings.json 里加上 hook 条目。原文件保存为 settings.json.clangnotch-bak。工作中、提问、审批和完成都会显示，带选项的问题可以在刘海里回答"),
                            L("윈도우 컴퓨터(또는 curl, jq가 없어 훅을 못 넣는 컴퓨터): 아무것도 설치하지 않고 Claude Code가 남기는 대화 기록과 세션 상태만 읽어 옴. 질문과 권한 대기는 기다린다는 것만 표시하고 내용은 표시할 수 없음",
                              "Windows (or a computer without curl and jq, where the hooks can't go): installs nothing and only reads the transcripts and session state Claude Code writes. A question or an approval shows only as waiting, without its text", "Windows（或没有 curl 和 jq、装不了 hook 的电脑）：什么都不安装，只读取 Claude Code 写下的对话记录和会话状态。提问或审批只显示为等待中，不显示内容"),
                            L("어느 환경인지는 연결할 때 확인해 상태에 표시함",
                              "The kind of computer is checked when connecting and shown in the state", "连接时会检查电脑类型，并显示在状态里"),
                            L("이 Mac이 켜져 있는 동안 SSH 연결 하나를 열어 둠",
                              "One SSH connection stays open while this Mac is on", "这台 Mac 开着时会保持一条 SSH 连接"),
                        ],
                        sync: { remote.sync(asking: $0) }, reconnect: remote.reconnect)
                        .disabled(!claudeEnabled.wrappedValue)
                }
            } header: {
                Text("Claude Code")
            }

            Section {
                Toggle(L("사용", "Enabled", "启用"), isOn: codexEnabled)
                SettingToggle(L("사용량 한도 표시", "Show usage limits", "显示用量额度"),
                              L("Codex의 5시간, 주간 한도를 사용량 카드에 표시. 세션 기록과 이 맥의 Codex에서 읽으며 따로 로그인 없음",
                                "Shows Codex's 5-hour and weekly limits, read from its session logs and the Codex on this Mac. No extra sign-in", "显示 Codex 的 5 小时和每周额度，从会话日志和这台 Mac 上的 Codex 读取。无需另外登录"),
                              isOn: $settings.showCodexUsage)
                    .disabled(!codexEnabled.wrappedValue)
                    .onChange(of: settings.showCodexUsage) { _, on in if on { CodexManager.shared.refresh() } }
                CodexAccountStatus()
                Toggle(L("플랜 표시 (사용량 카드)", "Show plan (usage card)", "显示套餐（用量卡片）"), isOn: $settings.showCodexPlan)
                    .disabled(!codexEnabled.wrappedValue || !settings.showCodexUsage)
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH", "通过 SSH 的远程会话"),
                              L("SSH로 접속되는 다른 컴퓨터에서 도는 Codex 세션도 이 노치에 표시",
                                "Also shows Codex sessions running on other computers you reach over SSH", "也显示你通过 SSH 连到的其他电脑上运行的 Codex 会话"),
                              isOn: $settings.remoteCodexEnabled)
                    .disabled(!codexEnabled.wrappedValue)
                    .onChange(of: settings.remoteCodexEnabled) { remoteCodex.sync() }
                    .onChange(of: settings.showSourceCodex) { remoteCodex.apply() }
                if settings.remoteCodexEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteCodexHosts, statuses: remoteCodex.statuses,
                        details: [
                            L("리눅스, 맥, 윈도우 컴퓨터. 그 컴퓨터에는 아무것도 설치하거나 바꾸지 않고 Codex가 남기는 세션 기록만 읽어 옴",
                              "Linux, macOS and Windows. Installs and changes nothing there, only reads the session logs Codex writes", "支持 Linux、macOS 和 Windows。不在那边安装或修改任何东西，只读取 Codex 写下的会话日志"),
                            L("작업 중, 질문, 완료가 표시됨. 권한 요청 알림과 노치에서 답하기는 안 됨",
                              "Working, questions and Done show. No approval requests or answering from the notch", "会显示工作中、提问和完成。不支持审批请求，也不能在刘海里回答"),
                            L("어느 환경인지는 연결할 때 확인함",
                              "The kind of computer is checked when connecting", "连接时会检查电脑类型"),
                            L("이 Mac이 켜져 있는 동안 SSH 연결 하나를 열어 둠",
                              "One SSH connection stays open while this Mac is on", "这台 Mac 开着时会保持一条 SSH 连接"),
                        ],
                        sync: { remoteCodex.sync(asking: $0) }, reconnect: remoteCodex.reconnect)
                        .disabled(!codexEnabled.wrappedValue)
                }
            } header: {
                Text("Codex")
            }

            Section {
                SettingToggle(L("사용", "Enabled", "启用"),
                              L("Antigravity 앱과 agy의 세션을 노치에 표시. ~/.gemini/config/hooks.json에 훅 항목을 추가하고, 끄면 지움",
                                "Shows sessions from the Antigravity app and agy. Adds a hook entry to ~/.gemini/config/hooks.json, removed when turned off", "在刘海里显示 Antigravity App 和 agy 的会话。会在 ~/.gemini/config/hooks.json 里加一项钩子，关掉时删除"),
                              isOn: $settings.showSourceGemini)
            } header: {
                Text("Antigravity")
            }
        }
    }
}

/// 설정 › 실험 기능: things that lean on another app's internals and may stop working after
/// that app updates, and try-outs like the 아이콘 모자. Each is off until turned on.
/// 설정 -> 보안: what the 권한 드롭다운 lets through.
struct SecuritySettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                SettingToggle(L("위험 표시가 떠도 허용", "Allow despite a danger sign", "有危险标记也允许"),
                              L("받은 스크립트 실행, 관리자 권한(sudo), 비밀 정보 접근 같은 위험 표시가 떠도 노치에서 허용할 수 있음.",
                                "Allow from the notch even when it flags a downloaded script, administrator rights (sudo) or secrets.", "即使标记了下载的脚本、管理员权限（sudo）或机密，也能在刘海里允许。"),
                              isOn: $settings.permissionAllowFlagged)
                SettingToggle(L("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them", "长命令不展开也允许"),
                              L("3줄이나 180자를 넘는 명령을 펼치지 않고 허용합니다. 20,000바이트가 넘으면 원래 앱에서 확인하세요.",
                                "Allow commands over 3 lines or 180 characters without opening them. Review commands over 20,000 bytes in the original app.", "超过 3 行或 180 个字符的命令可以不展开就允许。超过 20,000 字节仍需在原应用中确认。"),
                              isOn: $settings.permissionAllowUnread)
            } header: {
                Text(L("노치에서 허용", "Allowing from the notch", "在刘海里允许"))
            } footer: {
                Text(L("노치에서 직접 결정할 수 있는 요청만 표시합니다. 자동 검토는 원래 앱에서 처리합니다. 기본적으로 위험한 명령은 원래 앱에서 확인하고 긴 명령은 끝까지 읽은 뒤 허용합니다.",
                       "Only requests you can decide here appear in the notch. The original app handles automatic reviews. By default, review flagged commands in the app and read long commands in full before allowing them.", "刘海只显示你能在这里批准的任务。自动审查交给原应用。默认情况下，有风险的命令在原应用确认，长命令读完才能允许。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ExperimentalSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var typingSounds = TypingSounds.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch", "在刘海里回答 Codex 的问题"),
                              L("Codex 앱과 터미널 Codex(Plan 모드)가 선택지로 물으면 노치에서 바로 답함. Codex 내부 연결을 써서 업데이트되면 안 될 수 있음",
                                "Answers multiple-choice questions from the Codex app and from Codex in a terminal (Plan mode). Uses Codex's internal connections, so an update may break it", "回答 Codex App 和终端里 Codex（计划模式）提出的选择题。用的是 Codex 的内部接口，更新后可能失效"),
                              isOn: $settings.experimentalCodexAppAnswers)
                    .disabled(!settings.showSourceCodex)
            } header: {
                Text("Codex")
            }

            Section {
                SettingToggle(L("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch", "在刘海里回答 Claude 的下一步"),
                              L("Claude 앱이 다음 단계 상자로 물으면 노치에서 답함. 답은 그 세션 입력창에 넣어 보내서 본인이 보낸 메시지로 기록됨. \(MacPermission.control) 권한이 필요하고, 못 보내면 이유를 알려 주고 답을 복사해 둠",
                                "Answer the Claude app's next-step box from the notch. The answer is typed into that session's composer and sent, so it counts as your own message. Needs the \(MacPermission.control) permission; when it can't be sent, the notch says why and copies the answer for you", "在刘海里回答 Claude App 的「下一步」。答案会打进那个会话的输入框发出去，算你本人发的消息。需要「\(MacPermission.control)」权限；发不出去时会说明原因，并把答案复制好"),
                              isOn: $settings.experimentalClaudeNextStepAnswers)
                    .disabled(!settings.showSourceClaudeCode)
                    .onChange(of: settings.experimentalClaudeNextStepAnswers) { _, _ in
                        ClaudeCodeManager.shared.syncHooks()
                    }
                SettingToggle(L("Claude 아이콘에 모자 씌우기", "Hats on the Claude icon", "Claude 图标戴帽子"),
                              L("닫힌 노치 날개의 Claude 아이콘이 세션마다 하는 일에 따라 모자를 씀. 서브에이전트 1~2개는 실크해트, 3개 이상은 마법사 모자, 2분 넘게 이어지는 세션은 안전모, Done은 왕관",
                                "Each Claude icon in the closed notch's wings wears a hat for what its session is doing: a top hat with one or two subagents, a wizard hat with three or more, a hard hat on a session past two minutes, a crown on Done", "收起的刘海侧翼里，每个 Claude 图标会按会话状态戴帽子：有一两个子代理戴礼帽，三个以上戴巫师帽，超过两分钟戴安全帽，完成时戴皇冠"),
                              isOn: $settings.experimentalClaudeIconHats)
                    .disabled(!settings.showSourceClaudeCode)
            } header: {
                Text("Claude Code")
            } footer: {
                Text(L("다른 앱의 내부 동작에 의존하는 기능이라, 그 앱이 업데이트되면 안 될 수 있음.",
                       "These lean on other apps' internals and may stop working when those apps update.", "这些功能依赖其他 App 的内部机制，那些 App 更新后可能失效。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                SettingToggle(L("입력 효과음", "Typing sounds", "打字音效"),
                              L("키보드와 마우스 버튼을 누를 때마다 소리 팩 폴더에 넣은 소리를 냄",
                                "A sound from your sound pack folder for every key and mouse button pressed", "每按一次键盘或鼠标，就从音效包文件夹里播放一个声音"),
                              isOn: $settings.experimentalTypingSounds)
                    .onChange(of: settings.experimentalTypingSounds) { _, _ in typingSounds.syncWithSettings() }
                // Stays while the switch is off: the shortcut is what turns it back on.
                if settings.experimentalTypingSounds || settings.experimentalTypingSoundsShortcutKey >= 0 {
                    TypingSoundShortcutRow(settings: settings)
                }
                if settings.experimentalTypingSounds {
                    Toggle(L("헤드폰, 이어폰일 때만", "Only on headphones", "只在耳机上"),
                           isOn: $settings.experimentalTypingSoundsHeadphonesOnly)
                        .onChange(of: settings.experimentalTypingSoundsHeadphonesOnly) { _, _ in typingSounds.syncWithSettings() }
                    if let output = typingSounds.askedOutput {
                        Toggle(L("\(output.name)에서도 소리 내기", "Also on \(output.name)", "在 \(output.name) 上也播放"),
                               isOn: Binding(get: { typingSounds.allows(output.uid) },
                                             set: { typingSounds.allow(output.uid, $0) }))
                    }
                    typingVolume(L("키보드 소리 크기", "Key sound volume", "按键音量"), $settings.experimentalTypingSoundsKeyVolume, .letter)
                    typingVolume(L("클릭 소리 크기", "Click sound volume", "点击音量"), $settings.experimentalTypingSoundsMouseVolume, .mouse)
                    LabeledContent {
                        Button(L("소리 팩 폴더 열기", "Open Sound Pack Folder", "打开音效包文件夹")) { typingSounds.openPackFolder() }
                    } label: {
                        if typingSounds.status == .noPermission {
                            Text(L("\(MacPermission.control)이나 입력 모니터링 권한이 필요함", "Needs the \(MacPermission.control) or Input Monitoring permission", "需要「\(MacPermission.control)」或「输入监控」权限"))
                                .font(.callout)
                        } else if typingSounds.status == .noPack {
                            Text(L("폴더에 소리 파일이 없음", "No sound files in the folder", "文件夹里没有声音文件"))
                                .font(.callout)
                        }
                    }
                }
            } header: {
                Text(L("소리", "Sound", "声音"))
            } footer: {
                Text(L("소리는 앱에 들어 있지 않음. 소리 팩 폴더에 letter.wav, punctuation.wav, space.wav, special.wav, mouse.wav를 넣고 스위치를 껐다 켜면 읽음. 없는 종류는 소리가 안 남. 누른 키는 소리를 고르는 데만 쓰고 남기지 않음.",
                       "No sounds come with the app. Put letter.wav, punctuation.wav, space.wav, special.wav and mouse.wav in the sound pack folder, then turn the switch off and on to read them. A kind without its file is silent. The key pressed only picks the sound and is not kept.", "App 不自带声音。把 letter.wav、punctuation.wav、space.wav、special.wav 和 mouse.wav 放进音效包文件夹，再关掉开关重新打开即可读取。缺少文件的那类按键不发声。按下的键只用来选声音，不会被记录。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A volume row: 0 to 200%, and the sound once at the new level when the slider is let go.
    private func typingVolume(_ title: String, _ value: Binding<Double>, _ kind: TypingSoundKind) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: value, in: 0...2) { editing in
                if !editing { typingSounds.preview(kind) }
            }
            .onChange(of: value.wrappedValue) { _, _ in typingSounds.applyVolumes() }
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

/// 입력 효과음's "켜고 끄는 단축키": the button shows the shortcut and, pressed, takes the next
/// key held with ⌃, ⌥ or ⌘ as the new one. Esc leaves it as it was; the x removes it.
private struct TypingSoundShortcutRow: View {
    @ObservedObject var settings: AppSettings
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(L("켜고 끄는 단축키", "Shortcut to turn on and off", "开关快捷键")) {
            HStack(spacing: 6) {
                Button(recording ? L("키를 누르세요", "Press the keys", "请按下按键")
                       : settings.experimentalTypingSoundsShortcutKey < 0 ? L("지정", "Set", "设定")
                       : settings.experimentalTypingSoundsShortcutLabel) {
                    recording ? stop() : start()
                }
                if settings.experimentalTypingSoundsShortcutKey >= 0, !recording {
                    Button {
                        save(key: -1, modifiers: [], label: "")
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("단축키 지우기", "Remove the shortcut", "移除快捷键"))
                }
            }
        }
        .onDisappear { stop() }
        // The settings window closed or left behind mid-recording: the monitor would go on
        // taking keys from the app's other windows, and the next ⌘V would become the shortcut.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { stop() }
        }
    }

    private func start() {
        recording = true
        TypingSounds.shared.releaseShortcut()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = TypingSoundShortcut.modifiers(of: event.modifierFlags)
            if Int(event.keyCode) == TypingSoundShortcut.escapeKey, flags.isEmpty {
                stop()
            } else if TypingSoundShortcut.isUsable(flags) {
                save(key: Int(event.keyCode), modifiers: flags,
                     label: TypingSoundShortcut.label(key: Int(event.keyCode), modifiers: flags,
                                                      characters: TypingSoundShortcut.character(forKey: Int(event.keyCode))
                                                          ?? event.charactersIgnoringModifiers))
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    /// Ends the recording, the key monitor with it, and takes the saved shortcut again.
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        TypingSounds.shared.syncShortcut()
    }

    private func save(key: Int, modifiers: NSEvent.ModifierFlags, label: String) {
        let before = (settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers,
                      settings.experimentalTypingSoundsShortcutLabel)
        settings.experimentalTypingSoundsShortcutKey = key
        settings.experimentalTypingSoundsShortcutModifiers = Int(modifiers.rawValue)
        settings.experimentalTypingSoundsShortcutLabel = label
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        // A shortcut macOS won't give isn't shown as set.
        if !TypingSounds.shared.syncShortcut() {
            NSSound.beep()
            (settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers,
             settings.experimentalTypingSoundsShortcutLabel) = before
            TypingSounds.shared.syncShortcut()
        }
    }
}

/// What unfolds under an agent's "SSH 원격 세션" switch: its hosts, each with its connection
/// state, 다시 연결 and remove; a field to add one (`user@address`, or picked from `~/.ssh/config`); and what
/// connecting does, spelled out. The list is kept in settings as a comma-separated string.
private struct RemoteHostsEditor: View {
    @Binding var hosts: String
    let statuses: [String: String]
    /// What this agent's remote does, one line each.
    let details: [String]
    /// The list changed; the argument is a host just added, which may ask its questions.
    let sync: (String?) -> Void
    let reconnect: (String) -> Void

    @State private var draft = ""

    private var list: [String] { SSHHost.list(hosts) }

    private func add(_ host: String) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !list.contains(host) else { return }
        hosts = (list + [host]).joined(separator: ", ")
        draft = ""
        sync(host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("호스트", "Hosts", "主机"))
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(list, id: \.self) { host in
                HStack(spacing: 8) {
                    Text(host).font(.callout.monospaced())
                    Spacer()
                    Text(statuses[host] ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    Button { reconnect(host) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L("다시 연결 (처음 보는 호스트 확인과 비밀번호를 물을 수 있음)", "Reconnect (may ask to confirm a new host, or for a password)", "重新连接（可能需要确认新主机或输入密码）"))
                    Button {
                        hosts = list.filter { $0 != host }.joined(separator: ", ")
                        sync(nil)
                    } label: { Image(systemName: "minus.circle") }
                        .help(L("목록에서 빼기", "Remove from the list", "从列表中移除"))
                }
                .buttonStyle(.borderless)
            }
            // A bordered field under its own heading: borderless in the form, the placeholder
            // read as one more line of grey text and nobody saw where to type.
            Text(L("호스트 추가", "Add a host", "添加主机"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            HStack {
                TextField("", text: $draft, prompt: Text(L("사용자@주소  (예: me@192.168.0.10)", "user@address  (e.g. me@192.168.0.10)", "user@地址  （例如 me@192.168.0.10）")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(draft) }
                let aliases = SSHHost.configAliases.filter { !list.contains($0) }
                if !aliases.isEmpty {
                    Menu(L("SSH 설정에서", "From SSH config", "从 SSH 配置")) {
                        ForEach(aliases, id: \.self) { alias in Button(alias) { add(alias) } }
                    }
                    .fixedSize()
                }
                Button(L("추가", "Add", "添加")) { if !NSApp.isComposing { add(draft) } }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(L("동작 방식", "How it works", "工作方式"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(details + [
                    L("주소: 사용자@주소 (포트가 22가 아니면 사용자@주소:포트), 또는 ~/.ssh/config에 만들어 둔 별칭",
                      "Address: user@address (user@address:port if the port isn't 22), or an alias from ~/.ssh/config", "地址：user@地址（端口不是 22 时写 user@地址:端口），或 ~/.ssh/config 里的别名"),
                    L("처음 연결하는 컴퓨터면 신뢰할지 묻고, 키로 로그인이 안 되면 비밀번호를 물음",
                      "A computer seen for the first time is confirmed once, and the password is asked when key login doesn't work", "第一次连的电脑会确认一次；密钥登录不成功时会询问密码"),
                ], id: \.self) { line in
                    Text(line)
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary.opacity(0.8))
        }
    }
}

/// Codex 묶음's account line, the counterpart of "Claude Code 계정": Codex's own sign-in file
/// is there. Only its presence is checked; the usage itself comes in the session logs.
private struct CodexAccountStatus: View {
    private var detected: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex/auth.json")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Codex 계정", "Codex Account", "Codex 账号"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Circle()
                        .fill(detected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(detected ? L("감지됨", "Detected", "已检测到") : L("감지 안 됨", "Not detected", "未检测到"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Text(L("Codex가 이 Mac에 남긴 로그인 확인. 감지 안 되면 Codex에서 로그인", "Checks the sign-in Codex left on this Mac. Sign in with Codex if not detected", "检查 Codex 在这台 Mac 上留下的登录信息。没检测到的话，请先登录 Codex"))
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.7))
        }
    }
}

#Preview {
    AgentSettingsView(navigator: SettingsNavigator())
}

/// Settings -> Features: the energy mode helper, shown once it is installed or waiting for approval,
/// with the button that removes it. Installing it happens from the Battery tab's Mac row.
private struct EnergyHelperRow: View {
    @ObservedObject private var battery = BatteryManager.shared

    var body: some View {
        Group {
            if battery.energyHelper != .notInstalled {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("에너지 모드 변경 헬퍼", "Energy mode helper", "能耗模式辅助程序"))
                        Text(battery.energyHelper == .installed
                             ? L("배터리 탭에서 에너지 모드를 바꿀 수 있게 해줌", "Lets the Battery tab change the energy mode", "让电量标签页可以切换能耗模式")
                             : L("시스템 설정 -> 로그인 항목에서 허용을 기다리는 중", "Waiting to be allowed in System Settings -> Login Items", "等待在「系统设置 -> 登录项」中允许"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("제거", "Remove", "移除")) { Task { await battery.uninstallEnergyHelper() } }
                }
            }
        }
        .onAppear { battery.refreshEnergyHelper() }
    }
}
