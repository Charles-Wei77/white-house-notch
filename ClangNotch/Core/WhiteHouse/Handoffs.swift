import Foundation

/// One hand-off as its script recorded it (`handoff.sh`, called by the Codex dispatch script,
/// Gemini's task script and a project's own verify script): a matter a Claude session gave to
/// Codex or Gemini, or a verification it ran, and every step since. One file per hand-off in
/// `~/.local/state/handoffs`.
struct Handoff: Equatable {
    enum Party: String {
        case codex, gemini
        /// The project's own verification (its checks, a build, the app run and looked at):
        /// nobody is handed anything, but it is a stage of the same matter and reads the same.
        case verify

        var name: String {
            switch self {
            case .codex: return "Codex"
            case .gemini: return "Gemini"
            case .verify: return "验收"
            }
        }
    }

    enum Stage: String {
        /// `dropped`: what came back is fine but not used (the same thing went in another way), so
        /// nothing is to be redone, unlike `rejected` (2026-12-14).
        case sent, returned, accepted, rejected, dropped, failed
    }

    struct Event: Equatable {
        let at: Date
        let stage: Stage
        let note: String
        /// A review's findings when it comes back (`must`, `advice`), and where each must-fix
        /// went once Claude has checked them (`fixed`, `later`, `false`).
        var counts: [String: Int] = [:]
    }

    let id: String
    let to: Party
    let verb: String
    let what: String
    /// The Claude desktop app's id for the session that handed it over (`local_…`), if it ran there.
    let session: String
    /// That session's conversation: what the brief and the notch know their sessions by.
    let conversation: String
    /// Where its files are: the dispatch's record folder, or Gemini's task folder.
    let place: String
    let events: [Event]

    var stage: Stage { events.last?.stage ?? .sent }
    /// A read-only review, whose return is findings to check and not work to accept.
    var isReview: Bool { to == .codex && verb == "审" }
    var since: Date { events.first?.at ?? .distantPast }
    var latest: Date { events.last?.at ?? .distantPast }
}

/// Gemini's answer file, for a task its script hasn't been told about yet: the user pastes the
/// task into Antigravity, and nothing runs when Gemini is done.
enum GeminiAnswer {
    case none, writing, finished
}

/// Whose move it is. Red is only ever the user's.
enum HandoffTone {
    case you, going, agent, done

    /// Where a line sorts: the user's first, the settled last, the agents' own in between.
    var rank: Int { self == .you ? 0 : self == .done ? 2 : 1 }
}

/// One line under a session: a matter it handed to someone, with every round of it.
struct HandoffLine: Equatable, Identifiable {
    struct Step: Equatable {
        /// nil for what is read off Gemini's answer file, which has no time of its own.
        let at: Date?
        let who: String
        let text: String
        let tone: HandoffTone
    }

    let id: String
    let to: Handoff.Party
    let verb: String
    let what: String
    /// Whom and what for, as the line starts: "Codex 写", "Gemini 出方案", "验收".
    var title: String { to == .verify ? to.name : "\(to.name) \(verb)" }
    /// The folder with its files (the dispatch's record, Gemini's task, the verification's
    /// log and screenshots), to open from the timeline.
    let place: String
    /// Where it stands, in a few words.
    let label: String
    let tone: HandoffTone
    /// Everything that happened, oldest first, for the timeline.
    let steps: [Step]
    let session: String
    let latest: Date
}

enum HandoffLedger {
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/handoffs")
    }

    /// As far back as the brief's own ledger goes.
    static let window: TimeInterval = 8 * 86_400
    /// A matter that is settled stays under its session for the rest of the day.
    static let settledFor: TimeInterval = 86_400
    private static let finished = "【回答完】"

    static func parse(_ data: Data) -> Handoff? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String, !id.isEmpty,
              let to = (json["to"] as? String).flatMap(Handoff.Party.init),
              let conversation = json["conversation"] as? String, !conversation.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        let events = (json["events"] as? [[String: Any]] ?? []).compactMap { raw -> Handoff.Event? in
            guard let at = (raw["at"] as? String).flatMap(iso.date),
                  let stage = (raw["stage"] as? String).flatMap(Handoff.Stage.init) else { return nil }
            return Handoff.Event(at: at, stage: stage, note: raw["note"] as? String ?? "",
                                 counts: (raw["counts"] as? [String: Any] ?? [:]).compactMapValues { $0 as? Int })
        }
        guard events.first?.stage == .sent else { return nil }
        return Handoff(id: id, to: to, verb: json["verb"] as? String ?? "", what: json["what"] as? String ?? "",
                       session: json["session"] as? String ?? "", conversation: conversation,
                       place: json["where"] as? String ?? "", events: events)
    }

    /// The records touched within the window. Reads files: off the main thread.
    static func read(in folder: URL = folder, now: Date = Date()) -> [Handoff] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return [] }
        return files.compactMap { file -> Handoff? in
            guard file.pathExtension == "json",
                  let modified = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate,
                  now.timeIntervalSince(modified) < window,
                  let data = try? Data(contentsOf: file) else { return nil }
            return parse(data)
        }
    }

    /// The folders whose files decide the lines: the ledger itself, and the task folder of each
    /// Gemini task still out, where its answer gets written.
    static func watched(_ handoffs: [Handoff], ledger: URL = folder) -> [String] {
        let tasks = handoffs.filter { $0.to == .gemini && $0.stage == .sent && !$0.place.isEmpty }.map(\.place)
        return [ledger.path] + Set(tasks).sorted()
    }

    /// What the answer file of a Gemini task says. Until there is something in it, the one sign
    /// that Gemini has the task is the sentence the user pastes, which names the task's folder:
    /// `prompts` is what was last said to each Antigravity session. Without that, a task pasted
    /// minutes ago would still ask the user to paste it. Reads a file: off the main thread.
    static func answer(of handoff: Handoff, prompts: [String]) -> GeminiAnswer {
        guard handoff.to == .gemini, !handoff.place.isEmpty else { return .none }
        let file = URL(fileURLWithPath: handoff.place).appendingPathComponent("回答.md")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return prompts.contains { $0.contains(handoff.place + "/") } ? .writing : .none
        }
        let last = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        return last == finished ? .finished : .writing
    }

    /// The lines to hang under each conversation. A matter sent back and given out again (the
    /// same thing, to the same agent, from the same session) is one line with its rounds, not
    /// one line per try.
    static func lines(_ handoffs: [Handoff], now: Date = Date(), answer: (Handoff) -> GeminiAnswer) -> [String: [HandoffLine]] {
        var groups: [String: [Handoff]] = [:]
        var order: [String] = []
        for handoff in handoffs.sorted(by: { $0.since < $1.since }) {
            let key = [handoff.conversation, handoff.to.rawValue, handoff.verb, handoff.what].joined(separator: "\u{1F}")
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(handoff)
        }
        var out: [String: [HandoffLine]] = [:]
        for key in order {
            guard let rounds = groups[key], let last = rounds.last else { continue }
            let state = last.to == .gemini && last.stage == .sent ? answer(last) : .none
            let (label, tone) = standing(last, rounds: rounds.count, answer: state)
            if tone == .done, now.timeIntervalSince(last.latest) > settledFor { continue }
            var steps = rounds.flatMap { round in round.events.map { step($0, of: round) } }
            if last.to == .gemini, last.stage == .sent {
                switch state {
                case .none: steps.append(.init(at: nil, who: "你", text: "还没粘贴进 Antigravity", tone: .you))
                case .writing: steps.append(.init(at: nil, who: "Gemini", text: "在写", tone: .going))
                case .finished: steps.append(.init(at: nil, who: "Gemini", text: "写完", tone: .agent))
                }
            }
            // The last step carries the line's colour; the ones before it are behind us.
            if let end = steps.indices.last {
                steps = steps.enumerated().map { index, step in
                    HandoffLine.Step(at: step.at, who: step.who, text: step.text, tone: index == end ? tone : .done)
                }
            }
            out[last.conversation, default: []].append(
                HandoffLine(id: last.id, to: last.to, verb: last.verb, what: last.what, place: last.place, label: label,
                            tone: tone, steps: steps, session: last.session, latest: last.latest))
        }
        // What waits on the user first and what is settled last, so a list cut short keeps
        // what matters; otherwise the last given out first (`NewestFirst`).
        return out.mapValues { lines in
            lines.enumerated().sorted { ($0.element.tone.rank, -$0.offset) < ($1.element.tone.rank, -$1.offset) }
                .map(\.element)
        }
    }

    private static func standing(_ handoff: Handoff, rounds: Int, answer: GeminiAnswer) -> (String, HandoffTone) {
        let again = rounds > 1 ? "，第 \(rounds) 轮" : ""
        switch (handoff.to, handoff.stage) {
        case (.verify, .sent): return ("在跑" + again, .going)
        case (.verify, .accepted), (.verify, .returned): return ("通过", .done)
        case (.verify, .failed), (.verify, .rejected): return ("没过", .agent)
        case (.codex, .sent): return ((handoff.isReview ? "在审" : "在做") + again, .going)
        case (.codex, .returned):
            guard handoff.isReview else { return ("验收中" + again, .agent) }
            // What came back is findings for Claude to check, however many: never the user's.
            guard let must = handoff.events.last?.counts["must"] else { return ("审完" + again, .agent) }
            return (must > 0 ? "必须改 \(must) 条" : "没有必须改的", .agent)
        case (.codex, .accepted): return ("办结", .done)
        case (.codex, .rejected): return ("退回重做", .agent)
        case (_, .dropped): return ("不采用", .done)
        case (_, .failed): return ("没干完", .agent)
        case (.gemini, .sent):
            switch answer {
            case .none: return ("等你粘贴", .you)
            case .writing: return ("在写", .going)
            case .finished: return ("待核实", .agent)
            }
        case (.gemini, .returned): return ("待核实", .agent)
        case (.gemini, .accepted): return ("已合并", .done)
        case (.gemini, .rejected): return ("退回重写", .agent)
        }
    }

    private static func step(_ event: Handoff.Event, of handoff: Handoff) -> HandoffLine.Step {
        let party = handoff.to.name
        let note = event.note.isEmpty ? "" : "，\(event.note)"
        let (who, text): (String, String)
        switch (event.stage, handoff.to) {
        case (.sent, .verify): (who, text) = ("Claude", "开始验收 \(handoff.what)")
        case (.accepted, .verify), (.returned, .verify): (who, text) = ("Claude", "通过" + note)
        case (.failed, .verify), (.rejected, .verify): (who, text) = ("Claude", "没过" + note)
        case (.sent, .codex): (who, text) = ("Claude", "派给 Codex \(handoff.verb)：\(handoff.what)")
        case (.sent, .gemini): (who, text) = ("Claude", "请 Gemini \(handoff.verb)：\(handoff.what)")
        case (.returned, .codex) where handoff.isReview:
            let found = event.counts["must"].map { "，必须改 \($0) 条、建议 \(event.counts["advice"] ?? 0) 条" } ?? ""
            (who, text) = (party, "审完" + found)
        case (.returned, .codex): (who, text) = (party, "交回" + note)
        case (.returned, .gemini): (who, text) = (party, "写完")
        case (.accepted, .codex) where handoff.isReview:
            let went = ["fixed", "later", "false"].contains { event.counts[$0] != nil }
                ? "，改了 \(event.counts["fixed"] ?? 0) 条、留待办 \(event.counts["later"] ?? 0) 条、不属实 \(event.counts["false"] ?? 0) 条" : ""
            (who, text) = ("Claude", "核对完" + went + note)
        case (.accepted, .codex): (who, text) = ("Claude", "验收通过" + note)
        case (.accepted, .gemini): (who, text) = ("Claude", "核实合并" + note)
        case (.rejected, _): (who, text) = ("Claude", "退回重做" + note)
        case (.dropped, _): (who, text) = ("Claude", "不采用" + note)
        case (.failed, _): (who, text) = (party, "没干完" + note)
        }
        return HandoffLine.Step(at: event.at, who: who, text: text, tone: .done)
    }
}
