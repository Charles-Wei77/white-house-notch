import AppKit
import ApplicationServices

/// An answer from the notch or the White House window for a next-step box goes into the
/// Claude desktop app's own composer for that session and is sent from there, so the session
/// gets a message from the user. This is the only way an answer goes in: a hook's output is
/// marked by Claude Code as not user input (`NextStepHooks`).
///
/// Nothing is typed unless the app shows that very session: its window's web page has the session's
/// id in its address (`AttentionRule.conversations`; half of the open ones share their name with
/// another), the window has exactly one composer, and that composer is empty (so nothing the user
/// is writing is overwritten or sent). Nothing is sent unless it still does then: they can open
/// another conversation at any moment, and the composer goes along. Three of 139 answers were sent
/// into the one they had gone back to, the last on 2026-12-19.
///
/// Read-only discovery was run against the app on 2026-11-18; typing and sending were not, so
/// no message would land in a real session. The composer is a ProseMirror field
/// (`AXTextArea`, class `ProseMirror`) whose empty value is "\n"; Return sends.
enum ComposerSender {
    /// A Claude desktop app session the notch can type into.
    struct Target: Sendable {
        let link: URL
        /// The app's id for it (`local_…`).
        let session: String
    }

    enum Outcome: Sendable {
        /// Sent from the composer.
        case sent
        case cancelled
        /// The session could not be shown and checked; nothing was typed and the hook is still
        /// held. `log` is for realsend.log, `note` says why to the user.
        case notVerified(log: String, note: String)
        /// Something went wrong after the hook was released. `inComposer`: the answer is in
        /// the composer, unsent; nil when it may be.
        case failed(note: String, inComposer: Bool?)
        /// It was sent off, but not seen to go. Its conversation tells: there it is the user's own line.
        case unsure(note: String)
    }

    static let claudeBundle = "com.anthropic.claudefordesktop"

    // MARK: Permission

    @MainActor private static var askedForTrust = false

    /// Whether ClangNotch may drive other apps through Accessibility. Asks macOS once per launch
    /// (its own dialog, pointing at `MacPermission.path`).
    @MainActor
    static func ensureTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        if !askedForTrust {
            askedForTrust = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    // MARK: Target

    static func claudeTarget(desktopSession: String) -> Target? {
        SessionAppLauncher.claudeLink(session: desktopSession).map { Target(link: $0, session: desktopSession) }
    }

    // MARK: Sending

    /// Shows the session, checks it, and only then calls `release` (on the main actor) so the
    /// waiting hook ends quietly; waits for the turn to be over, then types `text` and sends it.
    /// The app that was in front comes back afterwards. Runs off the main thread.
    static func send(_ text: String, to target: Target, release: @escaping @MainActor @Sendable () -> Bool) async -> Outcome {
        let text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .notVerified(log: "empty", note: "回答是空的") }
        let (previous, pid) = await MainActor.run { () -> (NSRunningApplication?, pid_t?) in
            let previous = NSWorkspace.shared.frontmostApplication
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundle).first?.processIdentifier
            return (previous, pid)
        }
        guard let pid else { return .notVerified(log: "Claude app not running", note: "Claude App 没在运行") }
        let app = AXUIElementCreateApplication(pid)
        // Electron builds its web content's tree only for assistive apps that ask.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        let opened = await MainActor.run { NSWorkspace.shared.open(target.link) }
        guard opened else { return .notVerified(log: "link did not open", note: "这个会话打不开") }

        // Up to 4s for the app to come forward on the session. The same composer has to show
        // twice in a row, so a page caught halfway through switching sessions doesn't count.
        var shown: Composer?
        var candidate: Composer?
        var lastReason: Reason = .notShown
        for _ in 0..<27 {
            try? await Task.sleep(for: .milliseconds(150))
            switch await check(app: app, pid: pid, session: target.session) {
            case .success(let found):
                if let candidate, CFEqual(candidate.field, found.field) { shown = found }
                candidate = found
            case .failure(let reason):
                candidate = nil
                lastReason = reason
            }
            if shown != nil || lastReason == .typing || lastReason == .split { break }
        }
        guard let shown else {
            await restore(previous)
            debugLog("[RealSend] Not verified: \(lastReason.text)")
            return .notVerified(log: lastReason.text, note: lastReason.note)
        }

        guard await release() else {
            await restore(previous)
            return .cancelled
        }
        // The turn has ended (the Stop hook runs after it); give the app a beat to settle and
        // to drop its 停止 button, but a message sent mid-turn is still the user's own.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(150))
            if !hasStopButton(near: shown.field) { break }
        }

        // Checked again right before typing: still in front, still this session, still empty.
        let composer: Composer
        switch await check(app: app, pid: pid, session: target.session) {
        case .success(let found): composer = found
        case .failure(let reason):
            await restore(previous)
            return .failed(note: reason.note, inComposer: false)
        }
        let field = composer.field

        let typed = insert(text, into: composer)
        var mayBeIn = typed != nil
        if typed != true, isEmpty(value(of: field)), await paste(text, into: composer, pid: pid) { mayBeIn = true }
        // And once more with the words in, right before they go.
        let button = sendButton(near: field)
        let isIn = normalized(value(of: field)) == normalized(text)
        guard composer.isOnItsPage == true else {
            // The user went there in Claude themselves: they stay.
            if isIn { return .failed(note: "Claude 切到了别的会话，回答留在了那边的输入框里", inComposer: false) }
            if typed == true { return .failed(note: "Claude 切到了别的会话，回答还在原来那个的输入框里", inComposer: true) }
            return .failed(note: "Claude 切到了别的会话", inComposer: mayBeIn ? nil : false)
        }
        guard isIn else {
            await restore(previous)
            let inComposer = !isEmpty(value(of: field))
            return .failed(note: inComposer ? "回答已在 Claude 输入框里，但没发出" : "回答没能放进 Claude 输入框",
                           inComposer: inComposer)
        }

        if let button {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        } else {
            postKey(36, flags: [], to: pid)   // Return
        }
        // Gone from its composer, it was sent. Another conversation's is empty as well, and one that
        // can't be read says nothing: the app has quit, or drawn it afresh.
        var sent = false
        for attempt in 0..<14 {
            try? await Task.sleep(for: .milliseconds(150))
            let left = value(of: field)
            // The user went there themselves: they stay.
            if composer.isOnItsPage == false { return .unsure(note: "Claude 切到了别的会话，回答可能没发出") }
            if let left {
                if isEmpty(left) { sent = true; break }
                // A key sent to the process may not reach the page: once more through the system,
                // only while Claude is still in front with just our text in the composer.
                if attempt == 3, await stillOurs(composer, pid: pid, holding: text) { postKey(36, flags: [], to: nil) }
            } else if case .success = await check(app: app, pid: pid, session: target.session) {
                sent = true
                break
            }
        }
        await restore(previous)
        return sent ? .sent : .unsure(note: "回答已在 Claude 输入框里，可能没发出")
    }

    // MARK: Checks

    /// The app's composer, found on the page of the session it is for.
    private struct Composer {
        let field: AXUIElement
        let page: AXUIElement
        let session: String

        /// Nil when the page doesn't say: the app is busy, or gone.
        var isOnItsPage: Bool? { ComposerSender.shows(page, session) }
    }

    private static func shows(_ page: AXUIElement, _ session: String) -> Bool? {
        (attribute(page, kAXURLAttribute) as? URL).map { AttentionRule.conversations(at: [$0.absoluteString]).contains(session) }
    }

    private enum Reason: Error {
        case notShown, notFront, otherSession, noComposer, split, typing
        /// For realsend.log.
        var text: String {
            switch self {
            case .notShown: return "session not shown"
            case .notFront: return "Claude app not in front"
            case .otherSession: return "another session is showing"
            case .noComposer: return "no composer"
            case .split: return "more than one composer"
            case .typing: return "composer has text"
            }
        }
        /// For the user: why the answer wasn't sent.
        var note: String {
            switch self {
            case .notShown: return "Claude 没切到这个会话"
            case .notFront: return "Claude 没能切到前台"
            case .otherSession: return "Claude 显示的是别的会话"
            case .noComposer: return "找不到 Claude 的输入框"
            case .split: return "这个会话开在多个窗格里，分不清是哪个输入框"
            case .typing: return "Claude 输入框里有没发出的文字"
            }
        }
    }

    /// The composer of `session`, if the app shows it in front and it is empty.
    private static func check(app: AXUIElement, pid: pid_t, session: String) async -> Result<Composer, Reason> {
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        guard front == pid, let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
        else { return .failure(.notFront) }
        var pages: [AXUIElement] = []
        var composers: [AXUIElement] = []
        walk(window) { element, role in
            if role == "AXWebArea" {
                pages.append(element)
            } else if role == "AXTextArea", (attribute(element, "AXDOMClassList") as? [String])?.contains("ProseMirror") == true,
                      !isSideChat(element) {
                composers.append(element)
            }
        }
        guard let page = pages.first(where: { shows($0, session) == true }) else {
            return .failure(pages.isEmpty ? .noComposer : .otherSession)
        }
        // A second session side by side: which composer is whose can't be told.
        guard composers.count == 1, let composer = composers.first else {
            return .failure(composers.isEmpty ? .noComposer : .split)
        }
        guard isEmpty(value(of: composer)) else {
            RealSendLog.write("composer not empty: \(describe(composer))")
            return .failure(.typing)
        }
        return .success(Composer(field: composer, page: page, session: session))
    }

    /// The side-chat panel has a composer of its own (labelled 支线对话提示词, the session's own
    /// is 提示词). It isn't a second session, and an answer must never land in it.
    private static func isSideChat(_ composer: AXUIElement) -> Bool {
        let label = ((attribute(composer, kAXDescriptionAttribute) as? String) ?? "").lowercased()
        return ["支线", "支線", "side chat", "side-chat"].contains(where: label.contains)
    }

    /// What realsend.log says about a composer that isn't empty, without its text: its length,
    /// and the roles, classes and placeholders inside it. To tell a draft from text the app
    /// puts there itself, such as a suggested next prompt.
    private static func describe(_ composer: AXUIElement) -> String {
        var parts = ["\((value(of: composer) ?? "").count) chars"]
        if let placeholder = attribute(composer, "AXPlaceholderValue") as? String { parts.append("placeholder \(placeholder.count) chars") }
        var seen = 0
        walk(composer, limit: 40) { element, role in
            guard seen < 8 else { return }
            seen += 1
            let classes = (attribute(element, "AXDOMClassList") as? [String])?.joined(separator: ".") ?? ""
            let length = (value(of: element) ?? "").count
            parts.append("\(role)[\(classes)]\(length)")
        }
        return parts.joined(separator: " ")
    }

    private static func isEmpty(_ value: String?) -> Bool {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}"))).isEmpty
    }

    private static func normalized(_ value: String?) -> String {
        (value ?? "").components(separatedBy: .whitespacesAndNewlines).joined()
    }

    // MARK: Typing

    /// Through Accessibility: focus the composer and replace its (empty) selection, which
    /// Chromium turns into an ordinary text insertion the editor sees. Whether the words then stood
    /// there; nil when its page had gone and none were put in.
    private static func insert(_ text: String, into composer: Composer) -> Bool? {
        let field = composer.field
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(80_000)
        guard composer.isOnItsPage == true else { return nil }
        AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        for _ in 0..<6 {
            usleep(60_000)
            if normalized(value(of: field)) == normalized(text) { return true }
        }
        return false
    }

    /// The fallback: the text on the pasteboard and ⌘V into the focused composer. The user's
    /// clipboard is put back afterwards, unless they copied something meanwhile: that is theirs,
    /// neither pasted nor replaced. What they copied on the phone can't be put back. Whether ⌘V was
    /// pressed.
    private static func paste(_ text: String, into composer: Composer, pid: pid_t) async -> Bool {
        let field = composer.field
        let canPutBack = await ClipboardManager.shared.lend()
        guard isEmpty(value(of: field)), composer.isOnItsPage == true else { return false }
        let (saved, ours) = await MainActor.run { () -> ([[String: Data]], Int) in
            let board = NSPasteboard.general
            let copies = (canPutBack ? board.pasteboardItems ?? [] : []).map { item -> [String: Data] in
                var copy: [String: Data] = [:]
                for type in item.types { if let data = item.data(forType: type) { copy[type.rawValue] = data } }
                return copy
            }
            board.prepareForNewContents(with: .currentHostOnly)
            board.setString(text, forType: .string)
            ClipboardManager.shared.ownWrite()
            return (copies, board.changeCount)
        }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try? await Task.sleep(for: .milliseconds(80))
        let isThere = composer.isOnItsPage == true
        if isThere { postKey(9, flags: .maskCommand, to: pid) }   // V
        for attempt in 0..<10 {
            try? await Task.sleep(for: .milliseconds(80))
            guard composer.isOnItsPage == true, normalized(value(of: field)) != normalized(text) else { break }
            if attempt == 4, NSPasteboard.general.changeCount == ours, await stillOurs(composer, pid: pid, holding: "") {
                postKey(9, flags: .maskCommand, to: nil)
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
        await MainActor.run {
            let board = NSPasteboard.general
            guard board.changeCount == ours else { return }
            board.clearContents()
            let items = saved.map { copy -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in copy { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
                return item
            }
            if !items.isEmpty { board.writeObjects(items) }
            ClipboardManager.shared.ownWrite()
        }
        return isThere
    }

    /// A key straight to Claude's process, or with no `pid` through the system to the app in
    /// front (only after `stillOurs`).
    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t?) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
    }

    /// Claude still in front on this session, with focus in its composer and nothing in it but `text`.
    private static func stillOurs(_ composer: Composer, pid: pid_t, holding text: String) async -> Bool {
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let app = AXUIElementCreateApplication(pid)
        guard front == pid, let focused = element(app, kAXFocusedUIElementAttribute), CFEqual(focused, composer.field) else { return false }
        return normalized(value(of: composer.field)) == normalized(text) && composer.isOnItsPage == true
    }

    // MARK: Buttons by the composer

    private static let sendNames: Set<String> = ["发送", "發送", "Send", "Send message", "发送消息", "보내기", "전송"]
    private static let stopNames: Set<String> = ["停止", "Stop", "Stop response", "중지"]

    private static func sendButton(near field: AXUIElement) -> AXUIElement? {
        buttons(near: field).first { names(of: $0).contains(where: sendNames.contains) && attribute($0, kAXEnabledAttribute) as? Bool != false }
    }

    private static func hasStopButton(near field: AXUIElement) -> Bool {
        buttons(near: field).contains { names(of: $0).contains(where: stopNames.contains) }
    }

    private static func names(of button: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attribute(button, $0) as? String }
    }

    /// Buttons in the composer's box: a few levels up from the field (its send/stop button sat
    /// four levels up in 4.23118).
    private static func buttons(near field: AXUIElement) -> [AXUIElement] {
        var box = field
        for _ in 0..<4 {
            guard let parent = element(box, kAXParentAttribute) else { break }
            box = parent
        }
        var found: [AXUIElement] = []
        walk(box, limit: 400) { element, role in
            if role == kAXButtonRole as String { found.append(element) }
        }
        return found
    }

    // MARK: AX plumbing

    private static func value(of element: AXUIElement) -> String? {
        attribute(element, kAXValueAttribute) as? String
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func walk(_ root: AXUIElement, limit: Int = 30_000, _ visit: (AXUIElement, String) -> Void) {
        var stack = [root]
        var count = 0
        while let element = stack.popLast(), count < limit {
            count += 1
            visit(element, attribute(element, kAXRoleAttribute) as? String ?? "")
            if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                stack.append(contentsOf: children.reversed())
            }
        }
    }

    @MainActor
    private static func restoreOnMain(_ previous: NSRunningApplication?) {
        guard let previous, previous.bundleIdentifier != claudeBundle, !previous.isTerminated else { return }
        if previous == NSRunningApplication.current {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            previous.activate(options: [])
        }
    }

    private static func restore(_ previous: NSRunningApplication?) async {
        await MainActor.run { restoreOnMain(previous) }
    }
}

/// Next-step sending diagnostics, one line per decision, in ~/Library/Logs/WhiteHouseNotch/realsend.log
/// (no message text is written, only ids, titles and reasons).
enum RealSendLog {
    static func write(_ line: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/WhiteHouseNotch")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("realsend.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile(); try? handle.write(contentsOf: data); try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}
