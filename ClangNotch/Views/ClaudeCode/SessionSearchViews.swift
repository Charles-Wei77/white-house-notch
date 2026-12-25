import SwiftUI

/// Whether 搜索会话 is open: the notch panel then takes typing (`NotchPanel.acceptsTextInput`).
@MainActor
final class SessionSearchModel: ObservableObject {
    static let shared = SessionSearchModel()
    @Published var isOpen = false
    /// The words a result was opened from, for ‹ on its page to come back to the others. Dropped
    /// when the notch closes.
    var leftWords: String?
}

/// The 会话 card: the session list, with 搜索会话 on its header, and 全部已阅 while something is
/// unseen. A search hides the list while it has words; a result clicked comes back into the list
/// (`SessionRetention.broughtBack`), and its page opens.
struct SessionsCard: View {
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    let pointedOut: PointedOutRows?
    /// To the session's page.
    let onSelect: (SessionDetailTarget) -> Void
    /// Straight to the session in its app.
    let onOpen: (SessionDetailTarget) -> Void
    @ObservedObject private var unseen = UnseenFinishes.shared
    @ObservedObject private var search = SessionSearchModel.shared
    @State private var query = ""

    private var terms: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ClangNotchContentView.NotchSection(title: L("Sessions", "Sessions", "会话"), accessory: AnyView(buttons)) {
            if search.isOpen {
                SessionSearchField(query: $query, onClose: close)
                if !terms.isEmpty {
                    SessionSearchResults(query: terms, onOpen: open)
                }
            }
            if !search.isOpen || terms.isEmpty {
                ClaudeSessionListView(manager: manager, codexManager: codexManager, pointedOut: pointedOut,
                                      onSelect: onSelect, onOpen: onOpen)
            }
        }
        .onAppear {
            guard let words = search.leftWords else { return }
            search.leftWords = nil
            query = words
            search.isOpen = true
        }
        // The notch closed, or a session opened in its place.
        .onDisappear { if search.isOpen { close() } }
        // Closed from outside, by Esc (`ClangNotchContentView.handleEscape`).
        .onChange(of: search.isOpen) { _, open in if !open { close() } }
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            if !unseen.rows.isEmpty {
                Button { unseen.seeAll() } label: {
                    Text(L("모두 읽음", "Mark all read", "全部已阅"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(AttentionSign.quiet)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -5)
            }
            // A demo copy reads nothing of this Mac's: no search there (`DemoMode`).
            if !DemoMode.isActive { searchButton }
        }
    }

    private var searchButton: some View {
        Button {
            if search.isOpen { close() } else { search.isOpen = true }
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(search.isOpen ? WhiteHouse.lightGold : NotchPalette.ink.opacity(0.55))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("세션 검색", "Search sessions", "搜索会话"))
        .padding(.vertical, -5)
    }

    private func close() {
        query = ""
        search.isOpen = false
        Task { await SessionSearchIndex.shared.release() }
    }

    private func open(_ hit: SessionSearchIndex.Hit) {
        let session: SessionDetailTarget?
        switch hit.agent {
        case .claude:
            manager.relist(conversation: hit.id)
            session = manager.availableSessions.first { manager.conversationId(for: $0) == hit.id }
                .map { SessionDetailTarget(agent: .claude, sessionId: $0.id) }
        case .codex:
            codexManager.relist(thread: hit.id)
            session = codexManager.availableSessions.first { $0.id == hit.id }
                .map { SessionDetailTarget(agent: .codex, sessionId: $0.id) }
        }
        let words = query
        close()
        guard let session else { return }
        search.leftWords = words
        onSelect(session)
    }
}

private struct SessionSearchField: View {
    @Binding var query: String
    let onClose: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundColor(NotchPalette.ink.opacity(0.45))
            TextField("", text: $query,
                      prompt: Text(L("주제나 키워드", "A topic or keywords", "话题或关键词"))
                        .foregroundColor(NotchPalette.ink.opacity(0.35)))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .focused($focused)
                .onExitCommand(perform: onClose)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                }
                .buttonStyle(.plain)
                .help(L("지우기", "Clear", "清空"))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(NotchPalette.ink.opacity(0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(WhiteHouse.gold.opacity(0.3), lineWidth: 1))
        // Ready for typing at once: the magnifier is a button, and a click on a button leaves
        // the keyboard where it was (`NotchPanel.sendEvent`).
        .onAppear {
            NotchPanel.acceptsTextInput = true
            DispatchQueue.main.async {
                NotchPanel.takeKeyboard()
                focused = true
            }
        }
    }
}

private struct SessionSearchResults: View {
    let query: String
    let onOpen: (SessionSearchIndex.Hit) -> Void
    @State private var hits: [SessionSearchIndex.Hit] = []
    /// The words `hits` answer; while it isn't `query`, a search runs.
    @State private var answered: String?
    @State private var firstBuild = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if answered != query {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(firstBuild ? L("첫 검색이라 색인을 만드는 중…", "Indexing for the first search…", "第一次搜索，正在建索引…")
                                    : L("찾는 중…", "Searching…", "正在找…"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            } else if hits.isEmpty {
                Text(L("찾은 세션 없음", "No session found", "没有找到"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }
            ForEach(hits) { hit in
                SessionSearchRow(hit: hit, query: query, onOpen: onOpen)
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            firstBuild = await SessionSearchIndex.shared.isFirstBuild()
            // Only the agents whose sessions the app reads (Settings → Agents).
            var agents: Set<SessionSearchIndex.Agent> = []
            if AppSettings.shared.showSourceClaudeCode { agents.insert(.claude) }
            if AppSettings.shared.showSourceCodex { agents.insert(.codex) }
            let found = await SessionSearchIndex.shared.search(query, agents: agents)
            guard !Task.isCancelled else { return }
            hits = found
            answered = query
        }
    }
}

private struct SessionSearchRow: View {
    let hit: SessionSearchIndex.Hit
    let query: String
    let onOpen: (SessionSearchIndex.Hit) -> Void
    @State private var hovering = false

    var body: some View {
        Button { onOpen(hit) } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(hit.agent == .claude ? "ClaudeIcon" : "ChatGPTIcon")
                    .resizable()
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: 12, height: 12)
                    .opacity(0.55)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(hit.name ?? folder)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(hit.last.formatted(.dateTime.month(.defaultDigits).day().hour().minute()))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    if hit.name != nil {
                        Text(folder)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    if let snippet = hit.snippet {
                        Text(marked(snippet))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .padding(.top, 1)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchPalette.ink.opacity(hovering ? 0.07 : 0.035), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("이 세션 보기", "Show this session", "查看这个会话"))
    }

    private var folder: String { SessionFolder(path: hit.cwd).label }

    /// The searched words in gold.
    private func marked(_ text: String) -> AttributedString {
        var string = AttributedString(text)
        for term in query.split(whereSeparator: \.isWhitespace) {
            if let range = string.range(of: String(term), options: .caseInsensitive) {
                string[range].foregroundColor = WhiteHouse.lightGold
            }
        }
        return string
    }
}
