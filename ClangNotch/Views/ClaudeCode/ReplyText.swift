import SwiftUI

/// An agent's reply on the 세션 화면, laid out the way its app does it, small: headings, lists by
/// their depth, tables, quotes and code. What a link opens is up to the `openURL` around it.
struct ReplyText: View, Equatable {
    let text: String
    /// Of its running text; headings, tables and code go by it.
    let size: CGFloat

    var body: some View {
        let blocks = ReplyBlock.blocks(of: text)
        Group {
            // Laid out whole, a reply of 5,000 characters held the notch still for an eighth of a second
            // each time its page opened or changed width, and one of 57,000 for two seconds (2026-12-25):
            // a long one's blocks are made as they come into view.
            if blocks.count > 40 {
                LazyVStack(alignment: .leading, spacing: 0) { pieces(blocks) }
            } else {
                VStack(alignment: .leading, spacing: 0) { pieces(blocks) }
            }
        }
        .font(.system(size: size))
        .foregroundStyle(NotchPalette.ink.opacity(0.9))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pieces(_ blocks: [ReplyBlock]) -> some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
            drawn(block)
                .padding(.top, index == 0 ? 0 : Self.gap(blocks[index - 1], block))
        }
    }

    @ViewBuilder
    private func drawn(_ block: ReplyBlock) -> some View {
        switch block {
        case .heading(let text, let level):
            line(text)
                .font(.system(size: size + (level <= 2 ? 2 : 0.5), weight: .semibold))
                .foregroundStyle(NotchPalette.ink)
        case .paragraph(let text):
            line(text)
        case .item(let text, let mark, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mark)
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .frame(minWidth: 8, alignment: .trailing)
                line(text)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case .quote(let text):
            line(text)
                .foregroundStyle(NotchPalette.ink.opacity(0.65))
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(NotchPalette.ink.opacity(0.25)).frame(width: 2) }
        case .code(let code):
            Text(code)
                .font(.system(size: size - 1, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .table(let rows):
            table(rows)
        case .rule:
            Rectangle().fill(NotchPalette.ink.opacity(0.15)).frame(height: 1)
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    Rectangle().fill(NotchPalette.ink.opacity(index == 1 ? 0.25 : 0.1)).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                }
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        words(column < row.count ? row[column] : "")
                            .font(.system(size: size - 1, weight: index == 0 ? .semibold : .regular))
                    }
                }
            }
        }
    }

    private func line(_ text: String) -> some View {
        words(text).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ text: String) -> some View {
        Text(ReplyBlock.inline(text))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// List items stand close, a heading stands off from what it closes, the rest in between.
    private static func gap(_ before: ReplyBlock, _ block: ReplyBlock) -> CGFloat {
        switch (before, block) {
        case (.item, .item): 4
        case (.heading, _): 5
        case (_, .heading): 13
        default: 8
        }
    }
}
