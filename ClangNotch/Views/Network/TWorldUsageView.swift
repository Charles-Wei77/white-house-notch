import SwiftUI

struct TWorldUsageView: View {
    @ObservedObject private var session = TWorldSession.shared
    @State private var spinning = false
    /// Nothing publishes when the manual cooldown expires, so the view has to re-evaluate on its own.
    @State private var now = Date()
    private let accent = Color(red: 0.3, green: 0.85, blue: 0.55)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(L("SKT 공유 데이터", "SKT shared data", "SKT 共享流量"), systemImage: "personalhotspot")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                if session.requiresLogin {
                    Button(L("로그인", "Sign in", "登录")) { session.showLogin() }
                        .font(.system(size: 10, weight: .semibold))
                } else {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(spinning ? 360 : 0))
                            .opacity(session.canRefresh ? 1 : 0.3)
                    }
                    .disabled(!session.canRefresh)
                    .help(refreshHelp)
                }
            }
            if let balance = session.balance {
                HStack(alignment: .firstTextBaseline) {
                    Text(L(String(format: "%.2f GB 남음", balance.remainingGB), String(format: "%.2f GB left", balance.remainingGB), String(format: "剩余 %.2f GB", balance.remainingGB)))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundColor(remainingColor(balance.remainingFraction))
                    Spacer(minLength: 4)
                    Text("/ \(balance.totalGB, specifier: "%.2f") GB")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                }
                // Drawn by hand: macOS ProgressView ignores .tint and paints the system accent.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(NotchPalette.ink.opacity(0.1))
                        Capsule()
                            .fill(remainingColor(balance.remainingFraction))
                            .frame(width: max(3, geo.size.width * balance.remainingFraction))
                    }
                }
                .frame(height: 4)
                HStack(spacing: 4) {
                    Text(L(String(format: "%.2f GB 사용", balance.usedGB), String(format: "%.2f GB used", balance.usedGB), String(format: "已用 %.2f GB", balance.usedGB)))
                    Spacer()
                    Text(balance.fetchedAt, style: .time)
                    Text(L("조회", "checked", "查询"))
                    if let next = session.nextAutoRefresh {
                        Text("·")
                        Text(next, style: .time)
                        Text(L("갱신", "next", "刷新"))
                    }
                }
                .font(.system(size: 10))
                .foregroundColor(NotchPalette.ink.opacity(0.65))
            } else if session.isRefreshing {
                Text(L("잔여량 확인 중…", "Checking balance…", "正在查询余额…")).font(.system(size: 10))
            } else if session.errorMessage == nil {
                Text(L("T world에 연결하면 공유 잔여량이 표시됩니다.", "Connect T world to see the shared balance.", "连接 T world 查看共享余额。"))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.7))
            }
            if let error = session.errorMessage {
                Text((session.balance == nil ? "" : L("이전 조회값 · ", "Last reading · ", "上次读数 ·")) + error)
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .foregroundColor(NotchPalette.ink.opacity(0.92))
        .padding(10)
        .background(NotchPalette.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(NotchPalette.ink.opacity(0.1)))
        .task {
            // Speed shows this only on the configured SSID; the menu bar popover shows it whenever
            // connected. Either way the session's 10-minute cooldown bounds the traffic.
            while !Task.isCancelled {
                await session.refresh()
                now = Date()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    /// The shared pool's size changes month to month, so warn by share left, not by GB.
    private func remainingColor(_ fraction: Double) -> Color {
        if fraction <= 0.2 { return .red }
        if fraction <= 0.4 { return .yellow }
        return accent
    }

    private var refreshHelp: String {
        guard !session.canRefresh, let last = session.lastAttempt else { return L("지금 다시 조회 · 10분마다 자동 조회", "Check now · auto-checks every 10 min", "立即查询 · 每 10 分钟自动查询") }
        let wait = max(0, Int(180 - now.timeIntervalSince(last)))
        return L("수동 조회는 3분 간격 · \(wait)초 남음", "Manual checks every 3 min · \(wait)s left", "手动查询每 3 分钟一次 · 还剩 \(wait) 秒")
    }

    private func refresh() {
        Task {
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { spinning = true }
            await session.refresh(force: true)
            // The query itself takes about half a second, too short to read as feedback.
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(.linear(duration: 0.2)) { spinning = false }
        }
    }
}

struct TWorldSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var session = TWorldSession.shared
    @State private var loginID = ""
    @State private var password = ""

    var body: some View {
        Section {
            SettingToggle(L("사용", "Enabled", "启用"),
                          L("한국 SKT 가입자용. 요금제에서 공유해 줄 수 있는 데이터(통합공유 데이터) 남은 양을 T world에서 10분마다 읽어, 아래 핫스팟에 연결돼 있을 때 속도 탭과 메뉴바에 표시",
                            "For SKT (Korea) subscribers. Reads how much of the data your plan lets you share (통합공유 데이터) is left from T world every 10 min, shown in the Speed tab and the menu bar while connected to the hotspot below", "面向 SKT（韩国）用户。每 10 分钟从 T world 读取套餐中可共享流量（통합공유 데이터）的剩余量，连上下面的热点时显示在网速标签页和菜单栏里"),
                          isOn: $settings.enableTWorld)
                .onChange(of: settings.enableTWorld) { _, _ in Task { await session.syncWithSettings() } }
            // Tethering detection reads the same SSID, so it stays editable with the switch off.
            TextField(L("아이폰 핫스팟 SSID", "iPhone hotspot SSID", "iPhone 热点 SSID"), text: $settings.tworldHotspotSSID,
                      prompt: Text(L("예: 나의 iPhone", "e.g. My iPhone", "例如：我的 iPhone")))
            Text(L("맥이 이 이름의 Wi-Fi(아이폰 개인용 핫스팟)에 연결되면 테더링 중으로 봄. 잔량 표시와 아래 테더링 장소 알림이 함께 씀",
                   "The Mac counts as tethering while it is on the Wi-Fi with this name (the iPhone's Personal Hotspot). Used by the balance and by the tethering place alerts below", "Mac 连着这个名字的 Wi-Fi（iPhone 的个人热点）时算作网络共享。余额和下面的网络共享地点提醒会用到"))
                .font(.caption).foregroundColor(.secondary)
            if settings.enableTWorld {
                HStack {
                    TextField(L("T ID 아이디", "T ID username", "T ID 用户名"), text: $loginID)
                    SecureField(L("비밀번호", "Password", "密码"), text: $password)
                    Button(L("저장", "Save", "保存")) {
                        Task {
                            await session.saveCredentials(id: loginID, password: password)
                            password = ""
                        }
                    }
                    .disabled(loginID.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || session.isRefreshing)
                }
                if session.hasCredentials {
                    Text(L("자동 로그인 저장됨. 세션이 만료되면 T ID에 자동으로 다시 로그인", "Auto-login saved. Signs in to T ID again on its own when the session expires", "已保存自动登录。会话过期后会自动重新登录 T ID"))
                        .font(.caption).foregroundColor(.secondary)
                }
                HStack {
                    Text(session.requiresLogin ? L("로그인 필요", "Login required", "需要登录") : L("저장된 로그인 사용", "Using saved login", "正在使用已保存的登录"))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(session.requiresLogin ? L("T world 로그인…", "Sign in to T world…", "登录 T world…") : L("다시 로그인…", "Sign in again…", "重新登录…")) { session.showLogin() }
                    if !session.requiresLogin || session.balance != nil {
                        Button(L("연결 해제", "Disconnect", "断开")) { Task { await session.disconnect() } }
                            .disabled(session.isRefreshing)
                    }
                }
                if let error = session.errorMessage {
                    Text(error).font(.caption).foregroundColor(.orange)
                }
            }
        } header: {
            Text(L("SKT 공유 데이터", "SKT shared data", "SKT 共享流量"))
        }
        .task { await session.prepare() }
    }
}
