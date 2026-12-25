import SwiftUI
import AppKit

private struct UnifiedWorkspaceGroup: Identifiable {
    let path: String
    var claude: [ClaudeSession] = []
    var codex: [CodexSession] = []
    var gemini: [GeminiSession] = []

    var id: String { path }
    var sessionIDs: [String] { claude.map(\.id) + codex.map(\.id) + gemini.map(\.id) }
    /// One row per session (a folder can hold several).
    var rowID: String { claude.first?.id ?? codex.first.map { "codex-\($0.id)" } ?? gemini.first.map { "gemini-\($0.id)" } ?? path }
    /// A row's session.
    var session: SessionDetailTarget {
        if let claude = claude.first { return SessionDetailTarget(agent: .claude, sessionId: claude.id) }
        if let codex = codex.first { return SessionDetailTarget(agent: .codex, sessionId: codex.id) }
        return SessionDetailTarget(agent: .gemini, sessionId: gemini.first?.id ?? "")
    }
}

/// The rows the 요약 줄's message box means: the list comes to its top and they light up, once.
struct PointedOutRows: Equatable {
    let id = UUID()
    let rows: Set<String>
}

struct ClaudeSessionListView: View {
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject private var geminiManager = GeminiManager.shared
    /// What the sessions have handed to Codex and Gemini, hung under each like its subagents.
    @ObservedObject private var handoffs = HandoffManager.shared
    @ObservedObject private var unseen = UnseenFinishes.shared
    let pointedOut: PointedOutRows?
    /// A row opens its 세션 화면, its app label the session itself.
    let onSelect: (SessionDetailTarget) -> Void
    let onOpen: (SessionDetailTarget) -> Void
    @State private var listAppearedAt = Date()
    /// The rows the list had when it opened: those that join later are not new.
    @State private var listedRows: Set<String> = []
    /// How many rows are made. The first eight come with the list, the rest four at a time
    /// once those have risen in: made all at once, 27 rows held the switch to this tab for
    /// 80–100 ms (10 rows, 40); eight first, 50–65 (motion bench, Release, 2026-12-14).
    @State private var madeRows = 8
    /// Row order captured while the cursor is over the list, so a row never moves under it.
    @State private var frozenOrder: [String]?

    /// The width the widest 세션 줄 asks for with its title line unshortened: icon column,
    /// title (or folder), source badge and app capsule. The open notch narrows to this
    /// (`ClangNotchContentView.openPanelSize`); past its cap the title ends in "…".
    @MainActor
    static func idealRowWidth(manager: ClaudeCodeManager, codexManager: CodexManager,
                              claude: Bool, codex: Bool, gemini: Bool) -> CGFloat {
        func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
        }
        // Row padding, the 26pt icon column and its gap, then the trailing padding, the room the
        // row's × takes in its corner past that padding, and what the title line of a row that
        // can be closed keeps clear for it.
        let chrome: CGFloat = 8 + 26 + 8 + 8 + 16 + 16
        let signed = Set(UnseenFinishes.shared.rows.keys).union(manager.sessionsWaitingOnYou.map(\.id))
            .union(codexManager.sessionsWaitingOnYou.map(\.id)).union(GeminiManager.shared.sessionsWaitingOnYou.map(\.id))
        func row(_ agent: AgentKind, _ id: String, title: String?, folder: String, startedBy: String?, badge: String,
                 host: String? = nil) -> CGFloat {
            // The app capsule: the gap before it, its icon and padding, its label.
            let app = 5 + 25 + width(host.map { "SSH · \($0)" } ?? SessionWhereabouts.destination(agent, id)?.label ?? "", 10, .medium)
            let titleLine = (signed.contains(id) ? AttentionSign.Place.row.width + 5 : 0)
                + (title.map { width($0, 12, .semibold) } ?? width(folder, 13, .semibold))
                + 5 + 15 + width(badge, 10, .medium) + app
            let folderLine = title == nil ? 0
                : 14 + width(folder, 10, .regular) + (startedBy.map { 6 + width($0, 10, .regular) } ?? 0)
            return chrome + max(titleLine, folderLine)
        }
        var widest: CGFloat = 0
        if claude {
            for session in manager.availableSessions {
                let state = manager.sessionStates[session.id]
                widest = max(widest, row(.claude, session.id, title: state?.name, folder: SessionFolder(path: session.workspacePath ?? "").label,
                                         startedBy: state?.origin?.label, badge: "Claude", host: session.remoteHost))
            }
        }
        if codex {
            for session in codexManager.availableSessions {
                widest = max(widest, row(.codex, session.id, title: codexManager.threadNames[session.id], folder: SessionFolder(path: session.cwd).label,
                                         startedBy: codexStartedBy(session, codexManager), badge: "Codex", host: session.remoteHost))
            }
        }
        if gemini {
            for session in GeminiManager.shared.availableSessions {
                widest = max(widest, row(.gemini, session.id, title: session.title, folder: session.cwd.isEmpty ? SessionFolder.noFolder : SessionFolder(path: session.cwd).label,
                                         startedBy: nil, badge: AgentKind.gemini.name))
            }
        }
        return widest
    }

    /// Who started a Codex thread when the user didn't: a Codex automation, or a program (`codex
    /// exec`, a goal run) and the Claude session behind it once found.
    @MainActor
    static func codexStartedBy(_ session: CodexSession, _ codexManager: CodexManager) -> String? {
        if codexManager.isAutomation(session.id) { return L("예약 작업", "Scheduled", "定时任务") }
        guard session.isProgram else { return nil }
        return StartingSession.label(startedBy: codexManager.startedBy[session.id], program: true)
    }

    var body: some View {
        let groups = unifiedGroups

        Group {
            if groups.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(NotchPalette.accent)
                    Text(L("세션 없음", "Ready when you are", "随时待命"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("작업 폴더에서 Claude Code, Codex, Antigravity 세션을 시작하면 여기에 활동이 표시됩니다.", "Start a Claude Code, Codex or Antigravity session in your workspace. Its activity will appear here.", "在你的工作区里开一个 Claude Code、Codex 或 Antigravity 会话，它的动态会显示在这里。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let rows = frozen(yoursFirst(groups.flatMap { group in
                    group.claude.map { UnifiedWorkspaceGroup(path: group.path, claude: [$0]) }
                        + group.codex.map { UnifiedWorkspaceGroup(path: group.path, codex: [$0]) }
                        + group.gemini.map { UnifiedWorkspaceGroup(path: group.path, gemini: [$0]) }
                }))
                let settled = settledSessionIDs
                let opening = Date().timeIntervalSince(listAppearedAt) <= 0.6
                VStack(spacing: 8) {
                    ForEach(Array(rows.prefix(madeRows).enumerated()), id: \.element.rowID) { index, row in
                        let fresh = !listedRows.contains(row.rowID)
                        VStack(spacing: 3) {
                            UnifiedWorkspaceSessionRow(
                                group: row, attention: attention(row), onSelect: onSelect, onOpen: onOpen,
                                manager: manager, codexManager: codexManager, geminiManager: geminiManager,
                                settledCount: settled.count,
                                // Counted again at the click: a row may have been written to since.
                                closeSettled: { closeSessions(settledSessionIDs) }
                            )
                            SubagentRows(subagents: row.claude.first.flatMap { manager.sessionStates[$0.id]?.subagents } ?? [])
                            HandoffRows(lines: row.claude.first.map { handoffs.lines(for: manager.conversationId(for: $0)) } ?? [])
                        }
                        // Rows rise in one after another as the list opens (the first eight;
                        // past that the wait would be noticeable). A session that shows up
                        // later, with the list already open, swells once to say it's new.
                        .popIn(.rise, delay: Double(min(index, 8)) * 0.035, active: opening || fresh)
                        .newHighlight(cornerRadius: 9, active: !opening && fresh, swell: 1.02,
                                      pointedOut: pointedOut.flatMap { $0.rows.isDisjoint(with: row.sessionIDs) ? nil : $0.id },
                                      pointedOutDelay: opening ? 0.6 : 0.15)
                    }
                }
                .onAppear {
                    listAppearedAt = Date()
                    listedRows = Set(rows.map(\.rowID))
                }
                .task {
                    let count = rows.count
                    do {
                        try await Task.sleep(for: .seconds(0.65))
                        while madeRows < count {
                            madeRows += 4
                            try await Task.sleep(for: .milliseconds(40))
                        }
                        madeRows = .max
                    } catch {}
                }
                // Opening a 세션 화면 removes the list without a hover-exit.
                .onDisappear { frozenOrder = nil }
                .onHover { inside in
                    if inside {
                        frozenOrder = rows.map(\.rowID)
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { frozenOrder = nil }
                    }
                }
            }
        }
    }

    /// The rows whose last reply ended 收尾了 (`isSettled`), but the pinned ones and the ones
    /// with a green dot still on them: what 关闭所有已收尾的 closes. Only on the user's click
    /// (2026-12-14).
    private var settledSessionIDs: [String] {
        let pinned = SessionRetention.pinned
        var ids: [String] = []
        if AppSettings.shared.showSourceClaudeCode {
            ids += manager.availableSessions.filter { manager.sessionStates[$0.id]?.isSettled == true }.map(\.id)
        }
        if AppSettings.shared.showSourceCodex {
            ids += codexManager.availableSessions.filter { codexManager.sessionStates[$0.id]?.isSettled == true }.map(\.id)
        }
        if AppSettings.shared.showSourceGemini {
            ids += geminiManager.availableSessions.filter { geminiManager.sessionStates[$0.id]?.isSettled == true }.map(\.id)
        }
        return ids.filter { !pinned.contains($0) && unseen.rows[$0] == nil }
    }

    private func closeSessions(_ ids: [String]) {
        unseen.see(ids, "closed by hand")
        SessionRetention.close(ids)
        manager.scanForSessions()
        codexManager.scanForSessions()
        geminiManager.scanForSessions()
    }

    private var unifiedGroups: [UnifiedWorkspaceGroup] {
        var grouped: [String: UnifiedWorkspaceGroup] = [:]
        let broughtBack = SessionRetention.broughtBack
        // Resolving a path asks the disk, and most sessions share a few folders: once each here.
        var resolved: [String: String] = [:]
        func normalizedPath(_ path: String) -> String {
            guard !path.isEmpty else { return L("알 수 없음", "Unknown", "未知") }
            if let known = resolved[path] { return known }
            let real = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            resolved[path] = real
            return real
        }

        for session in manager.availableSessions where AppSettings.shared.showSourceClaudeCode {
            let path = normalizedPath(session.workspacePath ?? "")
            grouped[path, default: UnifiedWorkspaceGroup(path: path)].claude.append(session)
        }

        if AppSettings.shared.showSourceCodex {
            for session in codexManager.availableSessions {
                let path = normalizedPath(session.cwd)
                grouped[path, default: UnifiedWorkspaceGroup(path: path)].codex.append(session)
            }
        }

        if AppSettings.shared.showSourceGemini {
            for session in geminiManager.availableSessions {
                // A conversation outside a project has no folder: its own group, by its name.
                let path = session.cwd.isEmpty ? session.displayName : normalizedPath(session.cwd)
                grouped[path, default: UnifiedWorkspaceGroup(path: path)].gemini.append(session)
            }
        }

        // Working folders first, in name order: sorting them by last activity swapped two
        // busy rows every time either wrote a line. Idle ones keep most recent first, which
        // holds still because they write nothing. The path breaks ties.
        // Each folder's standing is worked out once, not again at every comparison.
        return grouped.values.map { group in
            let active = isActive(group)
            return (group: group, active: active,
                    latest: active ? .distantPast : latestActivity(for: group, broughtBack: broughtBack))
        }.sorted { lhs, rhs in
            if lhs.active != rhs.active { return lhs.active }
            if lhs.latest != rhs.latest { return lhs.latest > rhs.latest }
            return lhs.group.path.localizedStandardCompare(rhs.group.path) == .orderedAscending
        }.map(\.group)
    }

    /// The rows with something for you first, as the message box counts them: those that wait, then
    /// the unseen, the latest first. Then those at work, and the quiet ones as their folders stand.
    /// By the row, not its folder: the box's click leads to the top of the list.
    private func yoursFirst(_ rows: [UnifiedWorkspaceGroup]) -> [UnifiedWorkspaceGroup] {
        rows.enumerated().map { place, row -> (row: UnifiedWorkspaceGroup, rank: Int, ended: Date, place: Int) in
            let attention = attention(row)
            if attention.waiting > 0 { return (row, 0, .distantPast, place) }
            if attention.finished > 0 { return (row, 1, row.sessionIDs.compactMap { unseen.rows[$0]?.end.at }.max() ?? .distantPast, place) }
            return (row, isActive(row) ? 2 : 3, .distantPast, place)
        }
        .sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.ended != b.ended { return a.ended > b.ended }
            // Not by their last activity: two at work in one folder swapped with every line either wrote.
            if a.rank == 2 { return (a.row.path, a.row.rowID) < (b.row.path, b.row.rowID) }
            return a.place < b.place
        }
        .map(\.row)
    }

    /// The row's own message box (`ClangNotchContentView.sessionsForYou`).
    private func attention(_ row: UnifiedWorkspaceGroup) -> AttentionTally {
        if needsYou(row) { return AttentionTally(waiting: 1) }
        guard let end = row.sessionIDs.lazy.compactMap({ unseen.rows[$0]?.end }).first else { return AttentionTally() }
        return end.failed ? AttentionTally(waiting: 1) : AttentionTally(finished: 1)
    }

    /// Keeps the captured order while hovering; rows that appeared since go last.
    private func frozen(_ rows: [UnifiedWorkspaceGroup]) -> [UnifiedWorkspaceGroup] {
        guard let frozenOrder else { return rows }
        let rank = Dictionary(frozenOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.enumerated()
            .sorted { (rank[$0.element.rowID] ?? Int.max, $0.offset) < (rank[$1.element.rowID] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// 等你: a permission, a question, or the next step a finished turn asks about.
    private func needsYou(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { session in
            manager.sessionsNeedingPermission.contains { $0.id == session.id }
                || manager.sessionStates[session.id]?.standing.waitsOnYou == true
        } || group.codex.contains { codexManager.sessionStates[$0.id]?.standing.waitsOnYou == true }
            || group.gemini.contains { geminiManager.sessionStates[$0.id]?.standing.waitsOnYou == true }
    }

    private func isActive(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
            || group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
            || group.gemini.contains { geminiManager.sessionStates[$0.id]?.isActive == true }
    }

    /// Its last activity, or when 搜索会话 brought it back: a row found again comes in at the top.
    private func latestActivity(for group: UnifiedWorkspaceGroup, broughtBack: [String: Date]) -> Date {
        var latest = Date.distantPast

        for session in group.claude {
            if let back = manager.conversationId(for: session).flatMap({ broughtBack[$0] }) { latest = max(latest, back) }
            if let date = manager.sessionStates[session.id]?.lastUpdateTime {
                latest = max(latest, date)
            } else if let index = manager.availableSessions.firstIndex(of: session) {
                // Claude's discovery list is already newest-first, including
                // sessions whose state has not emitted an event in this launch.
                latest = max(latest, Date.distantPast.addingTimeInterval(
                    Double(manager.availableSessions.count - index)
                ))
            }
        }

        for session in group.codex {
            latest = max(latest, codexManager.sessionStates[session.id]?.lastUpdateTime ?? session.timestamp,
                         broughtBack[session.id] ?? .distantPast)
        }
        for session in group.gemini {
            latest = max(latest, geminiManager.sessionStates[session.id]?.lastUpdateTime ?? session.timestamp)
        }
        return latest
    }

}

private struct UnifiedWorkspaceSessionRow: View {
    let group: UnifiedWorkspaceGroup
    let attention: AttentionTally
    let onSelect: (SessionDetailTarget) -> Void
    let onOpen: (SessionDetailTarget) -> Void
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject var geminiManager: GeminiManager
    /// How many rows 关闭所有已收尾的 would close, and doing it.
    let settledCount: Int
    let closeSettled: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @State private var hovering = false
    @State private var appHovering = false
    /// Bumped when the session reaches the hard hat (아이콘 모자), to redraw the row.
    @State private var hatClock = 0

    private var claudeActive: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
    }

    /// 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기": the working session's hat, as on its
    /// icon in the closed wing.
    private var claudeHat: ClaudeIconHat? {
        guard settings.experimentalClaudeIconHats else { return nil }
        _ = hatClock
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.wearing($0, now: now) }
            .first
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    private var codexActive: Bool {
        group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
    }

    private var geminiActive: Bool {
        group.gemini.contains { geminiManager.sessionStates[$0.id]?.isActive == true }
    }

    /// Background tasks an Antigravity session left running, its turn over or not.
    private var backgroundTaskCount: Int {
        group.gemini.reduce(0) { $0 + (geminiManager.sessionStates[$1.id]?.backgroundShells.count ?? 0) }
    }

    private var needsPermission: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.needsPermission == true }
            || group.codex.contains { codexManager.sessionStates[$0.id]?.needsPermission == true }
    }

    /// Stopped mid-turn on a question: what it asks.
    private var question: String? {
        let asked = group.claude.lazy.compactMap { manager.sessionStates[$0.id]?.pendingInputRequests.first { !$0.isWrapUp }?.questions }.first
            ?? group.codex.lazy.compactMap { codexManager.sessionStates[$0.id]?.pendingInputRequest?.questions }.first
        guard let asked else { return nil }
        let answer = L("답변 대기", "Waiting for your answer", "等你回答")
        return asked.first.map { "\(answer)\(L(": ", ": ", "："))\($0.question)" } ?? answer
    }

    /// What a finished turn left for the user: the next step it asks about, or its closing line.
    private var nextStep: String? {
        group.claude.lazy.compactMap { manager.sessionStates[$0.id] }.first { $0.standing == .asked }?.result
            ?? group.codex.lazy.compactMap { codexManager.sessionStates[$0.id] }.first { $0.standing == .asked }?.result
            ?? group.gemini.lazy.compactMap { geminiManager.sessionStates[$0.id] }.first { $0.standing == .asked }?.result
    }

    /// Subagents the session is running now; each also has its own 서브에이전트 줄 below.
    private var subagentCount: Int {
        group.claude.reduce(0) { $0 + (manager.sessionStates[$1.id]?.subagents.count ?? 0) }
    }

    private var preview: String? {
        if let question { return question }
        if needsPermission { return L("권한 승인 대기", "Waiting for permission", "等你批准权限") }
        if let tool = group.claude.lazy.compactMap({ manager.sessionStates[$0.id]?.activeTools.first }).first {
            return Self.activity(tool.displayName, tool.description ?? tool.argument)
        }
        // Nothing of its own running: the session is waiting on the subagents it started.
        if subagentCount > 0 {
            return L("Claude: 서브에이전트 \(subagentCount)개 실행 중",
                     subagentCount == 1 ? "Claude: running 1 subagent" : "Claude: running \(subagentCount) subagents", subagentCount == 1 ? "Claude：正在运行 1 个子代理" : "Claude：正在运行 \(subagentCount) 个子代理")
        }
        if let tool = group.codex.lazy.compactMap({ codexManager.sessionStates[$0.id]?.activeTools.first }).first {
            return Self.activity(tool.toolName, tool.purpose ?? tool.argument)
        }
        if group.codex.contains(where: { codexManager.sessionStates[$0.id]?.isThinking == true }) {
            return L("Codex: 생각 중", "Codex: Thinking", "Codex：思考中")
        }
        if let state = group.gemini.compactMap({ geminiManager.sessionStates[$0.id] }).first {
            if let tool = state.activeTool { return Self.activity(tool.displayName, tool.argument) }
            if state.isThinking { return L("Antigravity: 생각 중", "Antigravity: Thinking", "Antigravity：思考中") }
        }
        if backgroundTaskCount > 0 {
            return L("Antigravity: 백그라운드 작업 \(backgroundTaskCount)개 실행 중",
                     backgroundTaskCount == 1 ? "Antigravity: 1 background task running" : "Antigravity: \(backgroundTaskCount) background tasks running",
                     "Antigravity：\(backgroundTaskCount) 个后台任务在运行")
        }
        return nil
    }

    /// A running tool, and what for: "Bash · 跑测试".
    static func activity(_ tool: String, _ purpose: String?) -> String {
        [tool, purpose].compactMap(\.self).joined(separator: " · ")
    }

    /// 곧 압축될 수 있음: one of the row's sessions is close to its automatic compaction. It stands
    /// whole after the 미리보기 줄, in orange (`ContextCompaction`).
    private var compactionNote: String? {
        for session in group.claude {
            if let use = manager.contextUse(for: session.id),
               ContextCompaction.isNear(.claude, used: use.used, limit: use.limit) {
                return ContextCompaction.note(used: use.used, limit: use.limit)
            }
        }
        for session in group.codex {
            if let usage = codexManager.sessionStates[session.id]?.tokenUsage,
               ContextCompaction.isNear(.codex, used: usage.contextTokens, limit: usage.modelContextWindow) {
                return ContextCompaction.note(used: usage.contextTokens, limit: usage.modelContextWindow)
            }
        }
        return nil
    }

    /// The 미리보기 줄: what it waits for or runs, else what its last turn came to. `yours`: it is the
    /// user's to act on, and orange.
    private var subtitle: (text: String, yours: Bool)? {
        guard let text = preview ?? nextStep ?? stoppedShort ?? lastWords ?? shortId else { return nil }
        return (text, needsPermission || question != nil || preview == nil && nextStep != nil)
    }

    /// How a turn stopped that came to no end, and what it said last: a red row says what is wrong.
    private var stoppedShort: String? {
        let ends = (group.claude.map { manager.sessionStates[$0.id]?.ended } + group.codex.map { codexManager.sessionStates[$0.id]?.ended }
            + group.gemini.map { geminiManager.sessionStates[$0.id]?.ended }).compactMap(\.self)
        let how: String
        if ends.contains(where: \.failed) {
            how = L("오류로 멈춤", "Stopped on an error", "出错停下了")
        } else if ends.contains(where: \.brokeOff) {
            how = L("도중에 끊김", "Broke off", "中断了")
        } else {
            return nil
        }
        return lastWords.map { how + L(": ", ": ", "：") + $0 } ?? how
    }

    /// A row at rest: what its last turn came to; else, to tell rows of one folder apart, the
    /// session's last prompt.
    private var lastWords: String? {
        if let session = group.claude.first {
            let state = manager.sessionStates[session.id]
            return state?.result ?? state?.recentMessages.last { $0.role == .user }?.text
        }
        if let session = group.codex.first {
            let state = codexManager.sessionStates[session.id]
            return state?.result ?? state?.lastUserPrompt
        }
        if let session = group.gemini.first {
            let state = geminiManager.sessionStates[session.id]
            return state?.result ?? state?.lastUserPrompt
        }
        return nil
    }

    /// Where the replayed history holds neither.
    private var shortId: String? {
        let id = group.claude.first.map(manager.conversationId(for:)) ?? group.codex.first?.id ?? group.gemini.first?.id
        return id.map { String($0.prefix(8)) }
    }

    /// A working session is outlined in its agent's notch glow color.
    private var activeOutline: Color? {
        if claudeActive { return Color(red: 0.9, green: 0.4, blue: 0.1) }
        if codexActive { return Color(red: 0.2, green: 0.5, blue: 1.0) }
        if geminiActive { return NotchPalette.antigravity }
        return nil
    }

    /// When the row's work began (its earliest working session's turn), where its outline's
    /// lap counts from, so working rows don't all go round in step.
    private var workStart: Date? {
        let claude = group.claude.compactMap { manager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        let codex = group.codex.compactMap { codexManager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        let gemini = group.gemini.compactMap { geminiManager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTool?.startTime }
        return (claude + codex + gemini).min()
    }

    private var isMuted: Bool {
        sessionIDs.contains(where: NotchSounds.isMuted)
    }

    /// 세션 고정: the row stays in the list whatever 쉬는 세션이 목록에 남는 시간 says
    /// (`SessionRetention`). Every session the row holds is pinned.
    private var sessionIDs: [String] { group.sessionIDs }
    private var pinnedIDs: Set<String> { Set(settings.pinnedSessionIDs.split(separator: "\n").map(String.init)) }
    private var isPinned: Bool { sessionIDs.contains(where: pinnedIDs.contains) }

    private func togglePin() {
        var pinned = pinnedIDs
        if isPinned { pinned.subtract(sessionIDs) } else { pinned.formUnion(sessionIDs) }
        settings.pinnedSessionIDs = pinned.sorted().joined(separator: "\n")
        // An unpinned row that is past its time goes now, not at the next scan.
        manager.scanForSessions()
        codexManager.scanForSessions()
        geminiManager.scanForSessions()
    }

    /// 세션 닫기: a row whose turn is over can be closed by hand, a next step left unanswered
    /// included; one that works or stopped mid-turn for the user stays.
    private var canClose: Bool {
        !(claudeActive || codexActive || geminiActive || needsPermission)
            && !group.claude.contains { manager.sessionStates[$0.id]?.standing.isUnderway == true }
            && !group.codex.contains { codexManager.sessionStates[$0.id]?.standing.isUnderway == true }
    }

    /// Takes the row off the list until its session is written to again (`SessionRetention.closed`).
    private func close() {
        if isPinned { settings.pinnedSessionIDs = pinnedIDs.subtracting(sessionIDs).sorted().joined(separator: "\n") }
        UnseenFinishes.shared.see(sessionIDs, "closed by hand")
        SessionRetention.close(sessionIDs)
        manager.scanForSessions()
        codexManager.scanForSessions()
        geminiManager.scanForSessions()
    }

    /// The session whose todos, context and tokens the open notch shows.
    private var isSelected: Bool {
        group.claude.contains { $0.id == manager.selectedSession?.id }
    }

    var body: some View {
        Button {
            onSelect(group.session)
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    if !group.claude.isEmpty {
                        sourceIcon("ClaudeIcon", glow: .orange, active: claudeActive)
                            .overlay {
                                if let claudeHat {
                                    ClaudeIconHatView(hat: claudeHat)
                                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                                }
                            }
                            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: claudeHat)
                            // A turn that only thinks changes nothing for minutes: sleep
                            // once until it reaches the hard hat.
                            .task(id: claudeHardhatDue) {
                                guard let due = claudeHardhatDue else { return }
                                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                                if !Task.isCancelled { hatClock &+= 1 }
                            }
                    }
                    if !group.codex.isEmpty { sourceIcon("ChatGPTIcon", glow: .blue, active: codexActive) }
                    if !group.gemini.isEmpty { sourceIcon("GeminiIcon", glow: NotchPalette.antigravity, active: geminiActive) }
                }
                .frame(width: 26, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if !attention.isEmpty {
                            AttentionSign(tally: attention)
                                .accessibilityLabel(attention.waiting > 0 ? L("응답 대기", "Waiting for you", "等你回应")
                                                    : L("아직 안 봄", "Not seen yet", "没看"))
                        }
                        Text(sessionTitle ?? folderLabel)
                            .font(.system(size: sessionTitle == nil ? 13 : 12, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if !group.claude.isEmpty {
                            SourceBadge(label: "Claude", color: .orange, active: claudeActive)
                        }
                        if !group.codex.isEmpty {
                            SourceBadge(label: "Codex", color: .blue, active: codexActive)
                        }
                        if !group.gemini.isEmpty {
                            SourceBadge(label: AgentKind.gemini.name, color: NotchPalette.antigravity, active: geminiActive)
                        }
                        if subagentCount > 0 {
                            // 서브에이전트 배지: this session started subagents and they are at work.
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .accessibilityHidden(true)
                                Text("\(subagentCount)")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .fixedSize()
                            .help(L("서브에이전트 \(subagentCount)개 실행 중",
                                    subagentCount == 1 ? "Running 1 subagent" : "Running \(subagentCount) subagents", subagentCount == 1 ? "正在运行 1 个子代理" : "正在运行 \(subagentCount) 个子代理"))
                        }
                        appLabel
                    }
                    // The × stands clear of the label's end: a click there closed the row.
                    .padding(.trailing, canClose ? 16 : 0)
                    if sessionTitle != nil {
                        HStack(spacing: 4) {
                            FolderElbow()
                                .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                                .frame(width: 7, height: 6)
                                // The foot sits at the text's middle, not the row's.
                                .offset(y: -2.5)
                                .padding(.leading, 3)
                            Text(folderLabel)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            if let startedBy {
                                Text(startedBy)
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary.opacity(0.75))
                                    .lineLimit(1)
                                    .padding(.leading, 2)
                            }
                        }
                    }
                    let (line, note) = (subtitle, compactionNote)
                    if line != nil || note != nil {
                        HStack(spacing: 6) {
                            if let line {
                                Text(line.text)
                                    .foregroundColor(line.yours ? .orange : .secondary)
                                    .lineLimit(1)
                            }
                            if let note {
                                Text(note)
                                    .foregroundColor(.orange)
                                    .fixedSize()
                            }
                        }
                        .font(.system(size: 11))
                        .padding(.top, sessionTitle == nil ? 0 : 3)
                    }
                }
                Spacer(minLength: 0)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(L("고정한 세션", "Pinned", "已固定"))
                }
                if isMuted {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(L("소리 꺼둔 세션", "Sounds muted", "声音已静音"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .background(NotchPalette.ink.opacity(isSelected ? (hovering ? 0.11 : 0.08) : (hovering ? 0.07 : 0.035)),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                if let activeOutline {
                    TracingGlowOutline(cornerRadius: 9, color: activeOutline, since: workStart)
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("세션 진행 보기", "Show session progress", "显示会话进度"))
        .overlay(alignment: .topTrailing) {
            if hovering, canClose {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(NotchPalette.ink.opacity(0.7))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(NotchPalette.ink.opacity(0.12)))
                        // The corner around the circle takes the click too (2026-12-14: 大一点点).
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("세션 닫기", "Close Session", "关闭会话"))
                .transition(.opacity)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if let goTitle {
                Button(goTitle) { onOpen(group.session) }
                Divider()
            }
            Button(L("세션 닫기", "Close Session", "关闭会话"), action: close)
                .disabled(!canClose)
            if settledCount > 0 {
                Button(L("끝난 세션 모두 닫기 (\(settledCount))", "Close All Finished (\(settledCount))",
                         "关闭所有已收尾的（\(settledCount)）"), action: closeSettled)
            }
            Button(isPinned ? L("고정 해제", "Unpin", "取消固定") : L("세션 고정", "Pin Session", "固定会话")) { togglePin() }
            Divider()
            ForEach(group.claude) { session in
                if let id = manager.conversationId(for: session) {
                    Button(L("Claude 세션 ID 복사 (\(id.prefix(8)))", "Copy Claude Session ID (\(id.prefix(8)))", "复制 Claude 会话 ID（\(id.prefix(8))）")) { copyToPasteboard(id) }
                }
                muteButton(session.id)
            }
            ForEach(group.codex) { session in
                Button(L("Codex 세션 ID 복사 (\(session.id.prefix(8)))", "Copy Codex Session ID (\(session.id.prefix(8)))", "复制 Codex 会话 ID（\(session.id.prefix(8))）")) { copyToPasteboard(session.id) }
                muteButton(session.id)
            }
            ForEach(group.gemini) { session in
                Button(L("Antigravity 세션 ID 복사 (\(session.id.prefix(8)))", "Copy Antigravity Session ID (\(session.id.prefix(8)))", "复制 Antigravity 会话 ID（\(session.id.prefix(8))）")) { copyToPasteboard(session.id) }
                muteButton(session.id)
            }
        }
    }

    private func muteButton(_ sessionId: String) -> some View {
        // `settings` is observed so the label flips right after a toggle.
        Button(NotchSounds.isMuted(sessionId) ? L("이 세션 소리 켜기", "Unmute This Session", "取消静音此会话") : L("이 세션 소리 끄기", "Mute This Session", "静音此会话")) {
            NotchSounds.toggleMute(sessionId)
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private var destination: SessionAppDestination? {
        if let session = group.codex.first {
            return codexManager.appDestination(for: session)
        }
        if let session = group.claude.first {
            return SessionAppDestination.claude(entrypoint: manager.sessionStates[session.id]?.entrypoint ?? .unknown, ideName: session.ideName)
        }
        return group.gemini.first.map { geminiManager.destination(for: $0.id) }
    }

    /// 打开 App or 打开终端; nil for a session on an SSH host, which has nowhere to go to.
    private var goTitle: String? {
        guard let destination, !destination.acknowledgesOnly else { return nil }
        return destination.openTitle
    }

    /// Where the session runs. A click on it goes straight there, past the page the rest of the row
    /// opens.
    private var appLabel: some View {
        HStack(spacing: 3) {
            Image(systemName: destination?.iconName ?? "macwindow")
                .accessibilityHidden(true)
            Text(destinationLabel)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.teal)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color.teal.opacity(appHovering && goTitle != nil ? 0.32 : 0.15), in: Capsule())
        .fixedSize()
        .contentShape(Capsule())
        .onHover { appHovering = $0 }
        .highPriorityGesture(TapGesture().onEnded { onOpen(group.session) }, including: goTitle == nil ? .subviews : .all)
        .help(goTitle ?? "")
    }

    private var destinationLabel: String {
        if let host = group.claude.first?.remoteHost ?? group.codex.first?.remoteHost { return "SSH · \(host)" }
        return destination?.label ?? group.claude.first?.ideName ?? "app"
    }

    /// The session's name; the folder then moves to a smaller line under it.
    private var sessionTitle: String? { SessionWhereabouts.name(group.session.agent, group.session.sessionId) }

    /// The folder line: the project, a copy of one, or 无文件夹 (`SessionFolder`).
    private var folderLabel: String { SessionWhereabouts.folder(group.session.agent, group.session.sessionId).label }

    /// Who started the session, when the user didn't: a schedule, the 中台, another session, a program.
    private var startedBy: String? {
        if let session = group.claude.first { return manager.sessionStates[session.id]?.origin?.label }
        if let session = group.codex.first { return ClaudeSessionListView.codexStartedBy(session, codexManager) }
        return nil
    }

    private func sourceIcon(_ name: String, glow: Color, active: Bool) -> some View {
        Image(name)
            .resizable()
            .foregroundColor(NotchPalette.ink)
            .frame(width: 12, height: 12)
            .opacity(active ? 1 : 0.55)
            .shadow(color: active ? glow.opacity(0.8) : .clear, radius: 4)
    }
}

/// 서브에이전트 줄: the subagents a Claude session is running, hung under its 세션 줄. They
/// only show; going anywhere is the session's row.
private struct SubagentRows: View {
    let subagents: [ClaudeSubagent]
    /// As many as the Current Tasks 카드 lists before "+N개 더".
    private let limit = 4

    var body: some View {
        if !subagents.isEmpty {
            VStack(spacing: 3) {
                ForEach(subagents.prefix(limit)) { subagent in
                    // A working 세션 줄 in small: the lit Claude icon, the name over what it is
                    // doing, and the tracing outline (a row only shows while its subagent works).
                    HStack(spacing: 6) {
                        FolderElbow()
                            .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                            .frame(width: 7, height: 6)
                            .offset(y: -2.5)
                        Image("ClaudeIcon")
                            .resizable()
                            .foregroundColor(NotchPalette.ink)
                            .frame(width: 10, height: 10)
                            .shadow(color: Color.orange.opacity(0.8), radius: 3)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(subagent.description.isEmpty ? subagent.agentType : subagent.description)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                if !subagent.description.isEmpty, !subagent.agentType.isEmpty {
                                    Text(subagent.agentType)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundColor(.orange)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                        .fixedSize()
                                }
                            }
                            Text(activity(of: subagent))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
                    .background(NotchPalette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { TracingGlowOutline(cornerRadius: 7, color: Color(red: 0.9, green: 0.4, blue: 0.1),
                                                  since: subagent.startTime) }
                    .help(subagent.agentType)
                }
                if subagents.count > limit {
                    Text(L("+\(subagents.count - limit)개 더", "+\(subagents.count - limit) more", "还有 \(subagents.count - limit) 个"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Under the names: row padding, elbow, icon and their spacing.
                        .padding(.leading, 39)
                }
            }
            // Indented under the session's own text.
            .padding(.leading, 18)
        }
    }

    /// The tool the subagent is running and what on, or that it is thinking.
    private func activity(of subagent: ClaudeSubagent) -> String {
        guard let tool = subagent.tool else { return L("생각 중", "Thinking", "思考中") }
        return UnifiedWorkspaceSessionRow.activity(tool.displayName, tool.description ?? tool.argument)
    }
}

/// What the session handed to Codex or Gemini: who, to do what, and where it stands. The same
/// place and shape as its subagents' rows; the colour says whose move it is.
struct HandoffRows: View {
    let lines: [HandoffLine]
    private let limit = 3

    var body: some View {
        if !lines.isEmpty {
            VStack(spacing: 3) {
                ForEach(lines.prefix(limit)) { line in
                    HStack(spacing: 6) {
                        FolderElbow()
                            .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                            .frame(width: 7, height: 6)
                            .offset(y: -2.5)
                        icon(line.to)
                        Text(line.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.primary)
                            .fixedSize()
                        Text(line.what)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(line.label)
                            .font(.system(size: 10, weight: line.tone == .done ? .regular : .semibold))
                            .foregroundColor(tint(line.tone))
                            .fixedSize()
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .background(NotchPalette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                    .help(line.steps.map { "\($0.who) \($0.text)" }.joined(separator: "\n"))
                }
                if lines.count > limit {
                    Text(L("+\(lines.count - limit)개 더", "+\(lines.count - limit) more", "还有 \(lines.count - limit) 件"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 39)
                }
            }
            // Indented under the session's own text.
            .padding(.leading, 18)
        }
    }

    @ViewBuilder
    private func icon(_ party: Handoff.Party) -> some View {
        switch party {
        case .codex: Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink).frame(width: 10, height: 10)
        case .gemini: Image("GeminiIcon").resizable().frame(width: 10, height: 10)
        case .verify: Image(systemName: "checkmark.shield").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary).frame(width: 10, height: 10)
        }
    }

    private func tint(_ tone: HandoffTone) -> Color {
        switch tone {
        case .going: return Color(red: 0.36, green: 0.75, blue: 0.54)
        case .agent: return WhiteHouse.lightGold
        case .done: return .secondary
        }
    }
}

/// The └ that hangs the folder line under the session name.
private struct FolderElbow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

private struct SourceBadge: View {
    let label: String
    let color: Color
    let active: Bool

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text(label)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundColor(color.opacity(active ? 1 : 0.75))
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(color.opacity(active ? 0.18 : 0.08), in: Capsule())
    }
}
