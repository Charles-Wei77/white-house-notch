import AppKit
import ApplicationServices

/// When the user is already looking at a conversation, a dropdown for it only repeats what is
/// on their screen. Decided per conversation, never per app: with one Claude window and many
/// sessions, a question from another session still has to come down. Whenever it can't be told
/// which conversation is showing (a terminal, an editor, Accessibility not allowed), the answer
/// is "not looking" and everything comes down as before.
enum AttentionRule {
    /// No key or pointer for this long: nobody is looking, whatever is on screen.
    static let idleLimit: TimeInterval = 60

    /// `shown`: the titles the front window carries for the conversations it shows; nil when
    /// the app in front isn't the session's, or its window couldn't be read.
    static func isWatching(idleSeconds: TimeInterval, shown: [String]?, title: String, pages: Bool) -> Bool {
        guard idleSeconds < idleLimit, !title.isEmpty, let shown else { return false }
        return pages ? shown.contains { pageTitle($0, is: title) } : shown.contains(title)
    }

    /// "<title> - Claude Code": a page's title less the app's own suffix. A window that names
    /// only the conversation (the ChatGPT app's) matches as it is.
    static func pageTitle(_ page: String, is title: String) -> Bool {
        if page == title { return true }
        guard let dash = page.range(of: " - ", options: .backwards) else { return false }
        return page[..<dash.lowerBound] == title
    }
}

/// What the app in front shows, read through Accessibility. Read-only; off the main thread.
enum FrontConversation {
    /// Seconds since the last key, click or pointer move.
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// The titles of the conversations the front window shows, if the app in front is `bundle`.
    /// `pages`: the app keeps the conversation's name on its web page (the Claude app, whose
    /// window is only ever called "Claude") instead of on the window (the ChatGPT app).
    static func shown(inApp bundle: String, pages: Bool) async -> [String]? {
        guard AXIsProcessTrusted() else { return nil }
        let pid = await MainActor.run { () -> pid_t? in
            guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == bundle else { return nil }
            return front.processIdentifier
        }
        guard let pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // Electron builds its web content's tree only for assistive apps that ask.
        if pages { AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return nil }
        guard pages else {
            return (attribute(window, kAXTitleAttribute) as? String).map { [$0] } ?? []
        }
        // Breadth first, and not into a page: a page's own tree is the whole conversation,
        // thousands of elements, and its title is all that is asked.
        var titles: [String] = []
        var queue = [window]
        var seen = 0
        while !queue.isEmpty, seen < 800 {
            let element = queue.removeFirst()
            seen += 1
            if attribute(element, kAXRoleAttribute) as? String == "AXWebArea" {
                if let name = attribute(element, kAXTitleAttribute) as? String, !name.isEmpty { titles.append(name) }
                continue
            }
            if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children) }
        }
        return titles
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

/// Holds back the dropdown of a question whose conversation the user is looking at, and lets it
/// down once they look away or go idle while it still waits.
@MainActor
final class AttentionGate: ObservableObject {
    static let shared = AttentionGate()

    /// A waiting question, and how to get the way to ask whether its conversation is on screen
    /// right now. Asked for once, when the question is new (finding a session's title reads the
    /// app's session store); nil when it can't be told for that session, so it is never held back.
    struct Pending {
        let id: String
        let watcher: @MainActor () -> (@Sendable () async -> Bool)?
    }

    /// The questions whose dropdown may show.
    @Published private(set) var released: Set<String> = []
    private var known: Set<String> = []
    private var held: [String: @Sendable () async -> Bool] = [:]
    private var primed = false
    private var recheck: Task<Void, Never>?
    private let recheckEvery: Duration

    init(recheckEvery: Duration = .seconds(4)) {
        self.recheckEvery = recheckEvery
    }

    /// Before the first `observe` everything may show, so what already waits at launch comes
    /// up the way it did (quietly, as part of the launch pass).
    func isReleased(_ id: String) -> Bool { !primed || released.contains(id) }

    var heldIDs: Set<String> { Set(held.keys) }

    /// All the questions waiting now. A new one is asked about once; until its answer is in
    /// (a moment) it shows nowhere, then it is either released or held and looked at again.
    func observe(_ pending: [Pending]) {
        let ids = Set(pending.map(\.id))
        guard primed else {
            primed = true
            known = ids
            released = ids
            return
        }
        known.formIntersection(ids)
        for id in held.keys where !ids.contains(id) { held[id] = nil }
        let stillWaiting = released.intersection(ids)
        if stillWaiting != released { released = stillWaiting }
        for item in pending where !known.contains(item.id) {
            known.insert(item.id)
            guard let isWatched = item.watcher() else {
                released.insert(item.id)
                continue
            }
            Task { [weak self] in
                let watched = await isWatched()
                guard let self, self.known.contains(item.id) else { return }
                if watched {
                    self.held[item.id] = isWatched
                    AttentionLog.write("held: question \(item.id.prefix(8)), its conversation is on screen")
                    self.startRecheck()
                } else {
                    self.released.insert(item.id)
                    AttentionLog.write("let down: question \(item.id.prefix(8)), its conversation is not on screen")
                }
            }
        }
    }

    private func startRecheck() {
        guard recheck == nil else { return }
        recheck = Task { [weak self] in
            while let self, !self.held.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: self.recheckEvery)
                for (id, isWatched) in self.held {
                    let watched = await isWatched()
                    guard !watched, self.held[id] != nil else { continue }
                    self.held[id] = nil
                    if self.known.contains(id) {
                        self.released.insert(id)
                        AttentionLog.write("released: question \(id.prefix(8)), no longer looked at")
                    }
                }
            }
            self?.recheck = nil
        }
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
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}
