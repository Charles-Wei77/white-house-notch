import Foundation

/// A card that asks for a go-ahead before the work: what will change and where, and what
/// stays as it is. It comes as an ordinary ask card whose text starts with a line 计划:
///
///     计划
///     1. 给报表加「退款」一列 | reports/refunds.py
///     2. 周报模板多一行退款 | report/weekly.md.j2
///     不动：历史数据、已发布的周报
///     概括：改 2 个文件
///
/// A text that doesn't read as one shows as any card's text does.
struct PlanCard: Equatable {
    struct Step: Equatable {
        let what: String
        /// The file or place it touches, when the sender says.
        let place: String?
    }

    let steps: [Step]
    let untouched: [String]
    /// One line for where the steps don't fit (the notch): the sender's own, or made of the steps.
    let summary: String

    static func parse(_ text: String?) -> PlanCard? {
        let lines = (text ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, ["计划", "计划：", "计划:"].contains(first) else { return nil }
        var steps: [Step] = []
        var untouched: [String] = []
        var summary: String?
        for line in lines.dropFirst() {
            if let rest = value(of: line, after: "不动") {
                untouched += rest.split(whereSeparator: { "、，,；;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if let rest = value(of: line, after: "概括") {
                summary = rest
            } else if let step = step(line) {
                steps.append(step)
            }
        }
        guard !steps.isEmpty else { return nil }
        return PlanCard(steps: steps, untouched: untouched,
                        summary: summary ?? (steps.count == 1 ? steps[0].what : "\(steps[0].what) 等 \(steps.count) 步"))
    }

    /// "不动：…" → "…"
    private static func value(of line: String, after label: String) -> String? {
        for colon in ["：", ":"] where line.hasPrefix(label + colon) {
            let rest = line.dropFirst(label.count + 1).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    /// "2. 周报模板多一行退款 | report/weekly.md.j2"
    private static func step(_ line: String) -> Step? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, let mark = line.dropFirst(digits.count).first, ".、)）".contains(mark) else { return nil }
        let rest = line.dropFirst(digits.count + 1).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        for bar in [" | ", "｜", "|"] {
            if let cut = rest.range(of: bar) {
                let what = rest[..<cut.lowerBound].trimmingCharacters(in: .whitespaces)
                let place = rest[cut.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !what.isEmpty else { return nil }
                return Step(what: what, place: place.isEmpty ? nil : place)
            }
        }
        return Step(what: rest, place: nil)
    }
}
