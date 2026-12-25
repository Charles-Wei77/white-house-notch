import SwiftUI
import AppKit

/// How large the open panel is: as wide as the widest of its header, its tab chips and the
/// Agents tab's rows ask for, and for the Agents tab as tall as its sections, each within the
/// limits in `NotchSizing.swift`.
extension ClangNotchContentView {
    /// The open panel for the current tab, sized to what it shows.
    var openPanelSize: CGSize { openPanelSize(for: activeMode) }

    /// What the open panel shows: a session's page, else the current tab.
    var shownPanelSize: CGSize { sessionDetail.map(sessionPageSize) ?? openPanelSize }

    func sessionPageSize(_ session: SessionDetailTarget) -> CGSize {
        var size = sessionDetailNotchSize
        if session.agent == .claude, claudeCodeManager.sessionStates[session.sessionId]?.nextStep != nil {
            size.height += sessionNextStepHeight
        }
        return size
    }

    /// The open panel's size for `mode`: as wide as its widest piece asks for — the tab chips,
    /// the Agents tab's 세션 줄 — clamped to `openNotchMinWidth` … `openNotchMaxWidth`, and never
    /// narrower than its header. The other tabs lay out for the full width and get it.
    func openPanelSize(for mode: NotchMode) -> CGSize {
        let maxWidth = openNotchMaxWidth
        let minWidth = min(maxWidth, openNotchMinWidth(closedNotchWidth: notchVM.closedNotchSize.width))
        let content = mode == .ai ? aiContentIdealWidth : .infinity
        let inner = max(modeSwitcherIdealWidth(selected: mode), content)
        let width = min(maxWidth, max(minWidth, ceil(inner + expandedNotchInset * 2)))
        // The header can't shrink or wrap: with all three agents in it, it goes a little past the limit.
        return CGSize(width: max(width, ceil(openHeaderIdealWidth + expandedNotchInset * 2)), height: openPanelHeight(for: mode))
    }

    /// The Agents tab is as tall as its sections — the header, the tab chips, the content,
    /// the usual 12 under it — between `openNotchMinHeight` and `openNotchSize.height`, past
    /// which it scrolls (user, 2026-11-18: two sessions left most of the panel empty). The
    /// other tabs fill whatever they get and keep the full height.
    private func openPanelHeight(for mode: NotchMode) -> CGFloat {
        let maxHeight = openNotchSize.height
        guard mode == .ai, let content = aiContentHeight else { return maxHeight }
        let header = notchVM.closedNotchSize.height + openHeaderHeight
        let chips = visibleModes.count > 1 ? modeSwitcherHeight + 12 : 0
        // `expandedContent`'s 8 on top, the 12 `notchBody` leaves under it.
        let natural = header + 8 + chips + content + 12
        return min(maxHeight, max(openNotchMinHeight(closedNotchHeight: notchVM.closedNotchSize.height),
                                  ceil(natural)))
    }

    /// 요약 줄, a little for the battery chips (they shrink further on their own), 白宫 and the three
    /// round buttons, with their gaps. One too many for the panel pushes everything in it aside.
    private var openHeaderIdealWidth: CGFloat {
        let chips: CGFloat = settings.headerBatteryDeviceIDs.isEmpty && tetherMonitor.activePlaceName == nil ? 0 : 70
        return overviewWidth + 10 + chips + (47 + 10) + 3 * (24 + 10)
    }

    /// The tab chips side by side: icon chips, the selected one with its name.
    private func modeSwitcherIdealWidth(selected: NotchMode) -> CGFloat {
        let modes = visibleModes
        guard modes.count > 1 else { return 0 }
        let label = ceil((selected.label as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ]).width)
        return CGFloat(modes.count) * 38 + CGFloat(modes.count - 1) * 4 + 10 + label
    }

    /// The Agents tab: its widest 세션 줄 inside its card. A question, a permission, bills or
    /// todos wrap text and carry buttons, so with any of them up it takes the full width.
    private var aiContentIdealWidth: CGFloat {
        let claude = settings.showSourceClaudeCode
        let codex = settings.showSourceCodex
        let gemini = settings.showSourceGemini
        if !permissionCenter.queue.isEmpty
            || (codex && !codexManager.pendingInputRequests.isEmpty)
            || (claude && settings.showPermissionIndicator && !claudeCodeManager.sessionsNeedingPermission.isEmpty)
            || (claude && !claudeCodeManager.pendingInputRequests.isEmpty)
            || (autoloop.isAvailable && !autoloop.cards.isEmpty)
            || (claude && settings.showTodoList && !claudeCodeManager.state.todos.isEmpty)
            || (gemini && settings.showTodoList && geminiManager.planSession != nil) {
            return .infinity
        }
        // The card's 14pt padding each side and the scroll view's 1pt.
        let card: CGFloat = 14 * 2 + 2
        var widest = ClaudeSessionListView.idealRowWidth(manager: claudeCodeManager, codexManager: codexManager,
                                                         claude: claude, codex: codex, gemini: gemini)
        if autoloop.isAvailable {
            // Seal, the tally line and its count.
            let line = ceil((autoloop.summary.line as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium)
            ]).width)
            widest = max(widest, 14 + 7 + line + 40)
        }
        return widest + card
    }
}
