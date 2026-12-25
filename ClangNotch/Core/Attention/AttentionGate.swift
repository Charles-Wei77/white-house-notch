import AppKit
import ApplicationServices

/// When a conversation is on the user's screen, a dropdown for it only repeats what is in front
/// of them: one that would come then rings and stays away, and one that is down goes as soon as
/// they open its conversation (the user, 2026-12-19). Decided per conversation, never per app: with
/// one Claude window and many sessions, a question from another session still has to come down.
/// Whenever it can't be told which conversation is showing (a terminal, an editor, Accessibility
/// not allowed), the answer is "not on screen" and everything comes down as before.
enum AttentionRule {
    /// The conversations of the Claude app its pages show, by the ids in their addresses
    /// (`https://claude.ai/epitaxy/local_…`). The page's title names one too, but half of the open
    /// conversations there share their name with another (2026-12-21).
    static func conversations(at addresses: [String]) -> Set<String> {
        Set(addresses.flatMap { $0.matches(of: #/local_[0-9a-f-]{36}/#).map { String($0.output) } })
    }

    /// The thread the ChatGPT app's window shows, of `names` (id -> name): the window is called
    /// just what the thread is. None when several have that name: it can't say which it shows.
    static func threads(called titles: [String], _ names: [String: String]) -> Set<String> {
        Set(titles.compactMap { title in
            let called = names.filter { $0.value == title }
            return called.count == 1 ? called.first?.key : nil
        })
    }

    /// How a finished turn is told on the closed notch.
    enum Finish: Equatable {
        /// 等你回应, as a dropdown.
        case card
        /// The tick on the wing for a moment. The green dot stays after it (`UnseenFinishes`).
        case wing
        /// The turn's next-step box comes down and says it: one card for one finish.
        case box
        /// Not at all.
        case nothing
    }

    /// Only a turn that leaves something to the user comes down. One that is simply done never
    /// does, whoever started it: 收尾的不弹出 (the user, 2026-12-21, after an evening of 31 cards of
    /// which 6 wanted them). 没收尾 with the rest the agent's own isn't done either: no tick and no
    /// sound, its message box says it. The conversation they have open says nothing. `onScreen` is
    /// nil when it can't be told which conversation shows (a terminal, an editor, Antigravity):
    /// with that app in front the wing is enough.
    static func finish(onScreen: Bool?, appInFront: Bool, nextStepBox: Bool, ending: SessionStanding.Ending) -> Finish {
        if onScreen == true { return .nothing }
        if nextStepBox { return .box }
        switch ending {
        case .open: return onScreen == nil && appInFront ? .wing : .card
        case .goesOn: return .nothing
        case .finished, .plain: return .wing
        }
    }
}

/// What the app in front shows, read through Accessibility. Read-only; off the main thread.
enum FrontConversation {
    /// The app in front, and what its front window says of the conversations it shows: the
    /// addresses of the Claude app's pages (the window itself is only ever called "Claude"), the
    /// name of the ChatGPT app's window.
    struct Shown: Equatable, Sendable {
        let app: String
        let labels: [String]
    }

    /// nil when the app in front is none of `apps`, or its window couldn't be read. `apps`: bundle
    /// id -> whether its pages are asked for their addresses instead of the window for its name.
    static func shown(in apps: [String: Bool]) async -> Shown? {
        guard AXIsProcessTrusted() else { return nil }
        let front = await MainActor.run { () -> (pid: pid_t, bundle: String)? in
            guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else { return nil }
            return (app.processIdentifier, bundle)
        }
        guard let front, let pages = apps[front.bundle] else { return nil }
        let app = AXUIElementCreateApplication(front.pid)
        // Electron builds its web content's tree only for assistive apps that ask.
        if pages { AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return nil }
        guard pages else {
            return Shown(app: front.bundle, labels: (attribute(window, kAXTitleAttribute) as? String).map { [$0] } ?? [])
        }
        // Breadth first, and not into a page: a page's own tree is the whole conversation,
        // thousands of elements, and its address is all that is asked.
        var addresses: [String] = []
        var queue = [window]
        var seen = 0
        while !queue.isEmpty, seen < 800 {
            let element = queue.removeFirst()
            seen += 1
            if attribute(element, kAXRoleAttribute) as? String == "AXWebArea" {
                if let address = attribute(element, kAXURLAttribute) as? URL { addresses.append(address.absoluteString) }
                continue
            }
            if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children) }
        }
        return Shown(app: front.bundle, labels: addresses)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Keeps a dropdown away from a conversation the user has on screen. What comes while it is
/// there rings once and never comes down; what is down goes once the conversation is opened, and
/// doesn't come back when the user leaves it unanswered. The closed notch still shows it waiting.
@MainActor
final class AttentionGate: ObservableObject {
    /// Something of a conversation's that would come down: a question, a next-step box, a finish.
    struct Pending {
        let id: String
        /// For the log.
        let what: String
        /// The conversation, as `onScreen` names it; nil when its app's window can't say which one
        /// it shows, and it then comes down whatever is on screen. Asked for once, when it is new.
        let conversation: @MainActor () -> String?
        /// The sound in place of the dropdown, when its conversation is already on screen.
        var ring: @MainActor () -> Void = {}
    }

    /// What may come down: its conversation wasn't on screen when it came.
    @Published private(set) var released: Set<String> = []
    /// What had its conversation on screen since it came.
    @Published private(set) var seen: Set<String> = []
    private var known: Set<String> = []
    private var primed = false
    private var watched: [String: (conversation: String, opened: @MainActor () -> Void)] = [:]
    private var looking: Task<Void, Never>?
    private let lookEvery: Duration
    /// The conversations on the user's screen right now, of those asked about.
    let onScreen: @Sendable (Set<String>) async -> Set<String>

    init(lookEvery: Duration = .seconds(1), onScreen: @escaping @Sendable (Set<String>) async -> Set<String>) {
        self.lookEvery = lookEvery
        self.onScreen = onScreen
    }

    /// Before the first `observe` everything may show, so what already waits at launch comes
    /// up the way it did (quietly, as part of the launch pass).
    func isReleased(_ id: String) -> Bool { !primed || released.contains(id) }

    func isOnScreen(_ conversation: String) async -> Bool { await onScreen([conversation]).contains(conversation) }

    /// All that waits now. A new one is asked about once; until its answer is in (a moment) it
    /// shows nowhere.
    func observe(_ pending: [Pending]) {
        let ids = Set(pending.map(\.id))
        for id in known.subtracting(ids) { unwatch(id) }
        known.formIntersection(ids)
        if !released.isSubset(of: ids) { released.formIntersection(ids) }
        if !seen.isSubset(of: ids) { seen.formIntersection(ids) }
        let atLaunch = !primed
        primed = true
        for item in pending where known.insert(item.id).inserted {
            let conversation = item.conversation()
            if let conversation, !atLaunch {
                ask(item, in: conversation)
            } else {
                release(item, in: conversation)
            }
        }
    }

    private func ask(_ item: Pending, in conversation: String) {
        Task { [weak self] in
            guard let self else { return }
            let isOnScreen = await self.isOnScreen(conversation)
            guard self.known.contains(item.id) else { return }  // Answered meanwhile.
            if isOnScreen {
                self.seen.insert(item.id)
                item.ring()
                AttentionLog.write("held: \(item.what) \(item.id.suffix(8)), its conversation is on screen")
            } else {
                self.release(item, in: conversation)
                AttentionLog.write("let down: \(item.what) \(item.id.suffix(8)), its conversation is not on screen")
            }
        }
    }

    private func release(_ item: Pending, in conversation: String?) {
        released.insert(item.id)
        guard let conversation else { return }
        watch(item.id, in: conversation) { [weak self] in
            self?.seen.insert(item.id)
            AttentionLog.write("taken back: \(item.what) \(item.id.suffix(8)), its conversation was opened")
        }
    }

    /// Runs `opened` once, when `conversation` comes on screen; until then, or `unwatch`, looks
    /// every `lookEvery`: one read of the front window for all that is watched.
    func watch(_ id: String, in conversation: String, opened: @escaping @MainActor () -> Void) {
        watched[id] = (conversation, opened)
        guard looking == nil else { return }
        looking = Task { [weak self] in
            while let self, !self.watched.isEmpty {
                try? await Task.sleep(for: self.lookEvery)
                let shown = await self.onScreen(Set(self.watched.values.map(\.conversation)))
                for (id, item) in self.watched where shown.contains(item.conversation) {
                    // One that went while the others were told is not told.
                    if self.watched.removeValue(forKey: id) != nil { item.opened() }
                }
            }
            self?.looking = nil
        }
    }

    func unwatch(_ id: String) { watched[id] = nil }

    /// The user has dealt with it here: as if its conversation had been opened.
    func putAway(_ id: String) {
        unwatch(id)
        seen.insert(id)
    }
}

/// What the gate decided and why, one line each, in ~/Library/Logs/WhiteHouseNotch/attention.log
/// (ids, tools and reasons only; no question or command text).
enum AttentionLog {
    /// Where the lines go; a check swaps it so nothing is written to the user's log.
    static var write: (String) -> Void = toFile

    private static func toFile(_ line: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/WhiteHouseNotch")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("attention.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile(); try? handle.write(contentsOf: data); try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}
