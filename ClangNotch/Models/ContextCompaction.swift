import Foundation

/// "곧 압축될 수 있음": a session close to its automatic compaction, for the 세션 줄's 미리보기
/// 줄 and the 세션 화면's context bar (user, 2026-11-13).
///
/// Claude Code compacts about 33k short of its window: 967k of 1M in 93 compactions on this
/// Mac. It also applies summaries it prepared in the background anywhere past 200k, which
/// nothing announces, so the note only covers the point it can't get past. Codex compacted at
/// 89 and 95% of its window (two seen). The note starts a little before either.
enum ContextCompaction {
    enum Agent { case claude, codex }

    static func isNear(_ agent: Agent, used: Int, limit: Int) -> Bool {
        guard limit > 0, used > 0 else { return false }
        switch agent {
        case .claude: return Double(used) >= Double(max(limit - 33_000, 0)) * 0.9
        case .codex: return Double(used) >= Double(limit) * 0.85
        }
    }

    static func percent(used: Int, limit: Int) -> Int {
        limit > 0 ? min(100, Int((Double(used) / Double(limit) * 100).rounded())) : 0
    }

    static func note(used: Int, limit: Int) -> String {
        let p = percent(used: used, limit: limit)
        return L("컨텍스트 \(p)% · 곧 압축될 수 있음", "Context \(p)% · may compact soon", "上下文 \(p)% · 可能很快压缩")
    }
}

/// How many tokens Claude Code lets a conversation come to before it compacts it (`autoCompactWindow`
/// in `~/.claude/settings.json`): a model's own value, else the one for all.
struct ClaudeCompactWindow: Equatable, Sendable {
    private var byModel: [String: Int?] = [:]
    private var all: Int?

    init() {}

    init(settings file: URL) {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        all = json["autoCompactWindow"] as? Int
        for case let (model, settings as [String: Any]) in json["modelSettings"] as? [String: Any] ?? [:] {
            // "auto" goes by the model's whole window, whatever is set for all.
            if let value = settings["autoCompactWindow"] { byModel[Self.base(model)] = .some(value as? Int) }
        }
    }

    /// nil: none is set, and what the model's whole window is isn't said here.
    func tokens(for model: String) -> Int? { byModel[Self.base(model)] ?? all }

    /// One name for a model in all the ways it is written: "claude-opus-5-5[1m]", "claude-opus-5-5-20261001"
    /// and "us.anthropic.claude-opus-5-5-v1:0" are the transcript's "claude-opus-5-5".
    static func base(_ model: String) -> String {
        let name = model.lowercased(), start = name.range(of: "claude-")?.lowerBound ?? name.startIndex
        return String(name[start...]).replacing(#/([-@]\d{8})?(-v\d+(:\d+)?)?(\[.*\])?$/#, with: "")
    }
}
