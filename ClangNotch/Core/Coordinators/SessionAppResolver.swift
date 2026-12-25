import AppKit

/// Resolve on discovery and click, rather than polling or trusting a resumed session's old metadata.
enum SessionAppResolver {
    static func codexOwner(of file: URL) -> SessionAppDestination? {
        let owners = output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        var terminalOwner = false
        for owner in owners {
            var pid = owner
            for _ in 0..<12 {
                guard pid > 1 else { break }
                let info = output("/bin/ps", ["-p", String(pid), "-o", "ppid=,comm="])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = info.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard fields.count == 2, let parent = Int32(fields[0]) else { break }
                let executable = String(fields[1])
                if let destination = application(containing: executable) { return destination }
                if pid == owner { terminalOwner = true }
                guard parent != pid else { break }
                pid = parent
            }
        }
        return terminalOwner ? .terminal : nil
    }

    /// Whether a codex process that ran at `date` holds the file open. A live session keeps its
    /// rollout open (the Codex app for every loaded thread), so false means that what wrote it then
    /// has exited; one started since has only opened it again.
    static func isOpenByCodex(_ file: URL, since date: Date) -> Bool {
        output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
            .contains { startDate(pid: $0).map { $0 < date } != false }
    }

    /// When the Mac started: nothing that ran before is left, whatever was seen of it.
    static let macStarted: Date? = {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }()

    /// Whether ChatGPT quit just as it wrote a line at `date`: into every turn under way it then
    /// writes the one the user's own stop leaves (three at once as it updated itself, 2026-10-25),
    /// and it is gone within 5 s, the longest it waits for them. `seen`: when the notch last saw it
    /// quit. Of a line from before `launch` only its next start tells: after an update it is back
    /// within 2 s (14 of 20 times in the two weeks to 2026-12-24), within a minute 17 times.
    static func chatGPTQuit(at date: Date, seen: Date?, since launch: Date, started: Date? = chatGPTStarted) -> Bool {
        let (next, longest) = date > launch ? (seen, 10.0) : (started, 60.0)
        return next.map { (0...longest).contains($0.timeIntervalSince(date)) } == true
    }
    static var chatGPTStarted: Date? {
        SessionAppDestination.codex.bundleIdentifiers
            .flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
            .compactMap { startDate(pid: $0.processIdentifier) }.max()
    }

    // MARK: - Claude desktop app

    /// What the Claude desktop app's record of one of its sessions says, as far as the notch asks.
    struct ClaudeDesktopRecord: Equatable, Sendable {
        var archived: Bool
        /// The conversation it holds: its transcript's name.
        var conversation: String?
        /// When the user last brought it up on screen, written about a second after.
        var lastFocused: Date?

        /// Nothing of the conversation is left to open there: archived, or taken back to an earlier
        /// message, from which it goes on as another.
        func hasLeft(_ conversation: String) -> Bool { archived || self.conversation.map { $0 != conversation } == true }
    }

    /// The Claude desktop app's id (`local_…`) for the session that holds a conversation. nil for
    /// an archived session, which the app's link can't reach, unless `orArchived`.
    static func claudeDesktopSession(conversationId: String, orArchived: Bool = false) -> String? {
        claudeDesktopRecords().first { $0.value.conversation == conversationId && (orArchived || !$0.value.archived) }?.key
    }

    /// Whether the Claude desktop app still has one of its sessions (`local_…`) to go to: it
    /// has a record in the session store and isn't archived.
    static func claudeDesktopSessionIsOpen(_ session: String) -> Bool {
        claudeDesktopRecord(session: session).map { !$0.archived } ?? false
    }

    /// One session's record; nil once the app has none.
    static func claudeDesktopRecord(session: String) -> ClaudeDesktopRecord? {
        claudeDesktopFile(of: session).flatMap(claudeDesktopRecord)
    }

    /// The session a side chat was opened from and is shown beside, until it is made a session of
    /// its own; nil for any other. That part of a record comes some 400 KB into it.
    static func claudeSideChatParent(session: String) -> String? {
        guard let file = claudeDesktopFile(of: session), let data = try? Data(contentsOf: file),
              data.range(of: Data(#""btw":true"#.utf8)) != nil,
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              record["lineageDetached"] as? Bool != true,
              let origin = record["spawnedFrom"] as? [String: Any], origin["btw"] as? Bool == true else { return nil }
        return origin["sessionId"] as? String
    }

    private static var claudeSessionStore: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    /// One JSON per session, named by its id, in a folder per organisation inside one per account.
    private static func claudeDesktopFile(of session: String) -> URL? {
        guard session.hasPrefix("local_") else { return nil }
        let fm = FileManager.default
        func folders(_ url: URL) -> [URL] { (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
        return folders(claudeSessionStore).lazy.flatMap(folders)
            .map { $0.appendingPathComponent(session + ".json") }
            .first { fm.fileExists(atPath: $0.path) }
    }

    /// Every session's record, by its id: hundreds, about 30 ms.
    private static func claudeDesktopRecords() -> [String: ClaudeDesktopRecord] {
        guard let files = FileManager.default.enumerator(at: claudeSessionStore, includingPropertiesForKeys: nil) else { return [:] }
        var records: [String: ClaudeDesktopRecord] = [:]
        for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
            records[file.deletingPathExtension().lastPathComponent] = claudeDesktopRecord(file)
        }
        return records
    }

    /// What is asked of a record sits in its first kilobyte, and the record runs to half a
    /// megabyte (its connector settings); there are hundreds of them: parsing them all took most
    /// of a second (measured 2026-11-30: 561 records, 232 MB), too long to ask before every
    /// dropdown. The start of the file is read first, and the whole record only when the name and
    /// `isArchived` aren't both there: every record has these two.
    static func claudeDesktopRecord(_ file: URL) -> ClaudeDesktopRecord? {
        func record(_ found: [String: Any]) -> ClaudeDesktopRecord {
            ClaudeDesktopRecord(archived: found["isArchived"] as? Bool == true,
                                conversation: found["cliSessionId"] as? String,
                                lastFocused: (found["lastFocusedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 8192),
               let found = topLevel(["title", "isArchived", "cliSessionId", "lastFocusedAt"], inStartOf: head),
               found["title"] != nil, found["isArchived"] != nil {
                return record(found)
            }
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).map(record)
    }

    /// The values of `keys` among the top-level members of the JSON object `head` starts,
    /// as far as `head` holds them whole. Members of nested objects and arrays don't count:
    /// a `title` inside another member isn't the record's. nil when `head` isn't an object.
    static func topLevel(_ keys: Set<String>, inStartOf head: Data) -> [String: Any]? {
        let bytes = [UInt8](head)
        var i = 0
        func skipSpace() { while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 } }
        /// The end of the string starting at `i` (a quote), exclusive; nil when it runs past `head`.
        func stringEnd() -> Int? {
            var j = i + 1
            while j < bytes.count {
                if bytes[j] == 0x5C { j += 2; continue }
                if bytes[j] == 0x22 { return j + 1 }
                j += 1
            }
            return nil
        }
        /// The end of the value starting at `i`, exclusive; nil when it runs past `head`.
        func valueEnd() -> Int? {
            guard i < bytes.count else { return nil }
            if bytes[i] == 0x22 { return stringEnd() }
            if bytes[i] == 0x7B || bytes[i] == 0x5B {
                var depth = 0
                var j = i
                while j < bytes.count {
                    switch bytes[j] {
                    case 0x22:
                        let saved = i
                        i = j
                        guard let end = stringEnd() else { i = saved; return nil }
                        i = saved
                        j = end
                        continue
                    case 0x7B, 0x5B: depth += 1
                    case 0x7D, 0x5D:
                        depth -= 1
                        if depth == 0 { return j + 1 }
                    default: break
                    }
                    j += 1
                }
                return nil
            }
            var j = i
            while j < bytes.count, ![0x2C, 0x7D, 0x20, 0x09, 0x0A, 0x0D].contains(bytes[j]) { j += 1 }
            return j < bytes.count ? j : nil
        }
        skipSpace()
        guard i < bytes.count, bytes[i] == 0x7B else { return nil }
        i += 1
        var found: [String: Any] = [:]
        while found.count < keys.count {
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x22, let keyEnd = stringEnd(),
                  let key = try? JSONSerialization.jsonObject(with: Data(bytes[i..<keyEnd]), options: .fragmentsAllowed) as? String
            else { break }
            i = keyEnd
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x3A else { break }
            i += 1
            skipSpace()
            guard let end = valueEnd() else { break }
            if keys.contains(key),
               let value = try? JSONSerialization.jsonObject(with: Data(bytes[i..<end]), options: .fragmentsAllowed) {
                found[key] = value
            }
            i = end
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x2C else { break }
            i += 1
        }
        return found
    }

    // MARK: - Terminals

    /// What a terminal leaves in a process it starts.
    private struct Traces {
        let environment: [String]
        /// The controlling terminal as a device path ("/dev/ttys012").
        let tty: String?

        subscript(name: String) -> String? {
            let prefix = name + "="
            return environment.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The terminal a process runs in and, where that terminal can be told, the way to the
    /// process's tab or pane: read from what the terminal left in the process. nil when
    /// nothing names a terminal. The parent chain can't tell: Rex's shells hang off its
    /// background server, and a CLI's own path is inside ChatGPT.app.
    static func terminal(pid: pid_t) -> TerminalLocation? {
        guard let environment = processArguments(pid: pid)?.environment else { return nil }
        let traces = Traces(environment: environment, tty: tty(pid: pid))
        return tmuxLocation(traces) ?? location(traces)
    }

    /// Every terminal that can show one tab or pane, by what it sets in its shells; any other
    /// only comes forward as an app. A terminal has to name the tab itself (an id or the
    /// tty): Ghostty and Alacritty don't, so they stay app-only.
    /// Run on this Mac: Rex, Warp (2026-09-30), tmux. Written from their documentation and
    /// never run, as none is installed here: iTerm2, kitty, WezTerm; Terminal's script is
    /// compiled against its dictionary but not run either (2026-11-10).
    private static func location(_ traces: Traces) -> TerminalLocation? {
        // macOS sets this for whatever LaunchServices opened, so any terminal app has it.
        var location = TerminalLocation(bundleIdentifier: traces["__CFBundleIdentifier"])
        switch traces["TERM_PROGRAM"] {
        case "rex":
            // Rex shells hang off its background server, so they carry no bundle identifier
            // of their own; one started from another terminal carries that terminal's.
            location.bundleIdentifier = "com.superlogical.rex"
            if let directory = traces["REX_BIN_DIR"], let session = traces["REX_SESSION"], let block = traces["REX_BLOCK"] {
                let rex = [directory + "/rex"] + (traces["REX_SERVER"].map { ["-S", $0] } ?? []) + ["--autostart=false"]
                // The app may be showing another of its sessions: that one first, then the
                // pane, which also switches to its window.
                location.tab = .commands([
                    rex + ["do", "session.select", "session_id=" + session],
                    rex + ["focus", "-s", session, block]
                ])
            }
        case "Apple_Terminal":
            // Scriptable only; a tab is known by its tty. macOS asks once to let ClangNotch
            // control Terminal.
            if let tty = traces.tty {
                location.tab = .commands([["/usr/bin/osascript", "-e", """
                    tell application "Terminal"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if tty of t is "\(tty)" then
                                    set selected tab of w to t
                                    set index of w to 1
                                    return
                                end if
                            end repeat
                        end repeat
                    end tell
                    """]])
            }
        case "iTerm.app":
            // `iterm2:reveal?sessionid=` takes the whole variable and brings that session forward.
            var link = URLComponents()
            link.scheme = "iterm2"
            link.path = "reveal"
            link.queryItems = traces["ITERM_SESSION_ID"].map { [URLQueryItem(name: "sessionid", value: $0)] }
            if link.queryItems != nil, let url = link.url { location.tab = .url(url) }
        case "WezTerm":
            if let directory = traces["WEZTERM_EXECUTABLE_DIR"], let pane = traces["WEZTERM_PANE"] {
                // The socket picks the right instance when several run.
                let instance = traces["WEZTERM_UNIX_SOCKET"].map { ["/usr/bin/env", "WEZTERM_UNIX_SOCKET=" + $0] } ?? []
                location.tab = .commands([instance + [directory + "/wezterm", "cli", "activate-pane", "--pane-id", pane]])
            }
        default:
            // kitty sets no TERM_PROGRAM. It listens only with remote control and `listen_on`
            // set in kitty.conf; without them it comes forward as an app.
            if let window = traces["KITTY_WINDOW_ID"], let socket = traces["KITTY_LISTEN_ON"],
               let kitty = traces["KITTY_PID"].flatMap({ pid_t($0) }).flatMap({ executablePath(pid: $0) }) {
                location.tab = .commands([[kitty, "@", "--to", socket, "focus-window", "--match", "id:" + window]])
            } else if let url = traces["WARP_FOCUS_URL"].flatMap(URL.init(string:)), url.scheme == "warp" {
                // Warp sets `WARP_FOCUS_URL=warp://session/<uuid>` in every tab's shell.
                location.tab = .url(url)
            }
        }
        return location.bundleIdentifier == nil && location.tab == nil ? nil : location
    }

    /// A process inside tmux. Its tty is the pane's and its terminal variables are those of
    /// whichever terminal started the tmux server, so the terminal is taken from a client
    /// attached to the pane's session, and tmux shows the pane before the terminal shows
    /// that client's tab. With no client attached the pane is on no screen: an empty location.
    private static func tmuxLocation(_ traces: Traces) -> TerminalLocation? {
        // TMUX is "<socket>,<server pid>,<session>".
        guard let pane = traces["TMUX_PANE"], let fields = traces["TMUX"]?.split(separator: ","), fields.count >= 2,
              let tmux = pid_t(fields[1]).flatMap({ executablePath(pid: $0) }) else { return nil }
        let server = [tmux, "-S", String(fields[0])]
        func ask(_ arguments: [String]) -> String {
            output(tmux, Array(server.dropFirst()) + arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let session = ask(["display-message", "-p", "-t", pane, "#{session_id}"])
        guard !session.isEmpty,
              let client = ask(["list-clients", "-t", session, "-F", "#{client_pid}"])
                .split(whereSeparator: \.isNewline).first.flatMap({ pid_t($0) }),
              var location = terminal(pid: client) else { return TerminalLocation() }
        let show = [server + ["select-window", "-t", pane], server + ["select-pane", "-t", pane]]
        switch location.tab {
        case .commands(let commands): location.tab = .commands(show + commands)
        case .url(let url): location.tab = .commands(show + [["/usr/bin/open", url.absoluteString]])
        case nil: location.tab = .commands(show)
        }
        return location
    }

    /// The terminal of a Codex session, or nil when no terminal has it (any more). When the rollout's
    /// writer runs in a terminal, that is exact. Current Codex CLIs instead attach to a shared
    /// `codex app-server` that writes every rollout, so: the client whose arguments name the
    /// session (`resume <id>`), else the client that opened the session's server connection
    /// (`codexConnectionDate`), else the only one in the session's folder.
    /// With several left, only their app is known, so a click doesn't jump to the wrong tab.
    static func codexTerminal(file: URL, sessionId: String, cwd: String) -> TerminalLocation? {
        let writers = output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        if let writer = writers.first(where: isInTerminal) { return terminal(pid: writer) ?? TerminalLocation() }

        let clients = processIDs(named: "codex").filter(isInTerminal)
        if let named = clients.first(where: { processArguments(pid: $0)?.arguments.contains(sessionId) == true }) {
            return terminal(pid: named) ?? TerminalLocation()
        }

        // The TUI creates this empty file with the thread; Desktop and phone threads have none.
        let marker = codexDirectory.appendingPathComponent("tui-thread-reference-capabilities/\(sessionId)")
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }

        let folder = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let inFolder = clients.filter {
            processDirectory(pid: $0).map { URL(fileURLWithPath: $0).standardizedFileURL.path } == folder
        }
        guard !inFolder.isEmpty else { return nil }
        if let connected = codexConnectionDate(sessionId: sessionId) {
            if let client = lastStarted(inFolder, before: connected) { return terminal(pid: client) ?? TerminalLocation() }
        } else if inFolder.count == 1 {
            return terminal(pid: inFolder[0]) ?? TerminalLocation()
        }
        let apps = Set(inFolder.map { terminal(pid: $0)?.bundleIdentifier })
        return TerminalLocation(bundleIdentifier: apps.count == 1 ? apps.first ?? nil : nil)
    }

    /// When the client holding the session connected to the shared server. Nothing links a
    /// thread to a client's pid, but the server's log names the connection each thread request
    /// came in on, and a client connects right after it starts (measured 2026-10-31). The
    /// thread's own time won't do: it comes after any dialog the TUI opens with. nil once the
    /// log has rotated the connection out, or if a Codex update changes these lines.
    private static func codexConnectionDate(sessionId: String) -> Date? {
        guard UUID(uuidString: sessionId) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: codexDirectory.path),
              let name = names.filter({ $0.hasPrefix("logs_") && $0.hasSuffix(".sqlite") }).max() else { return nil }
        func query(_ sql: String) -> String {
            output("/usr/bin/sqlite3", ["-readonly", codexDirectory.appendingPathComponent(name).path, sql])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let row = query("""
            select process_uuid || ' ' || feedback_log_body from logs
            where thread_id = '\(sessionId)' and feedback_log_body like '%app_server.connection_id=%'
            order by ts desc, ts_nanos desc limit 1
            """)
        guard let server = row.split(separator: " ").first,
              let label = row.range(of: #"app_server\.connection_id=\d+"#, options: .regularExpression),
              let connection = row[label].split(separator: "=").last else { return nil }
        let seconds = query("""
            select ts + ts_nanos / 1000000000.0 from logs
            where process_uuid = '\(server.replacingOccurrences(of: "'", with: "''"))'
              and feedback_log_body like 'app-server request: initialize connection_id=ConnectionId(\(connection))%'
            order by ts, ts_nanos limit 1
            """)
        return TimeInterval(seconds).map(Date.init(timeIntervalSince1970:))
    }

    /// The client that started last before `date`, within a few seconds. nil when two started
    /// too close together to tell which one it was.
    private static func lastStarted(_ clients: [pid_t], before date: Date) -> pid_t? {
        let started = clients.compactMap { pid in startDate(pid: pid).map { (pid: pid, date: $0) } }
            .filter { (0...10).contains(date.timeIntervalSince($0.date)) }
            .sorted { $0.date > $1.date }
        guard let last = started.first else { return nil }
        if started.count > 1, last.date.timeIntervalSince(started[1].date) < 1 { return nil }
        return last.pid
    }

    private static var codexDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// argv and environment of a process owned by this user (KERN_PROCARGS2).
    private static func processArguments(pid: pid_t) -> (arguments: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })

        // Layout: argc, the executable path, NUL padding, then argv and envp as NUL-terminated
        // strings; an empty string ends envp.
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            if index == start { break }
            strings.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        let count = min(argc, strings.count)
        return (Array(strings[..<count]), Array(strings[count...]))
    }

    /// Whether the process has a controlling terminal; a server or an app's helper has none.
    private static func isInTerminal(_ pid: pid_t) -> Bool {
        processInfo(pid: pid).map { $0.e_tdev != UInt32.max } == true
    }

    /// The process's controlling terminal as a device path; nil without one.
    private static func tty(pid: pid_t) -> String? {
        guard let device = processInfo(pid: pid)?.e_tdev, device != UInt32.max,
              let name = devname(dev_t(bitPattern: device), S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    private static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static func startDate(pid: pid_t) -> Date? {
        processInfo(pid: pid).map {
            Date(timeIntervalSince1970: TimeInterval($0.pbi_start_tvsec) + TimeInterval($0.pbi_start_tvusec) / 1_000_000)
        }
    }

    private static func processInfo(pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func processDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    private static func processIDs(named name: String) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        return pids.prefix(min(count, pids.count)).filter { pid in
            var buffer = [CChar](repeating: 0, count: 64)
            return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == name
        }
    }

    // MARK: - Antigravity CLI and app

    /// The process running a conversation: it holds `presence/<conversation id>.lock` open while
    /// it runs (`agy`, or the app's `language_server` for the conversation open in it). nil once
    /// it exits.
    static func geminiProcess(conversationId: String, host: GeminiHost) -> pid_t? {
        guard UUID(uuidString: conversationId) != nil else { return nil }
        let lock = host.presence.appendingPathComponent("\(conversationId).lock")
        guard FileManager.default.fileExists(atPath: lock.path) else { return nil }
        return output("/usr/sbin/lsof", ["-a", "-c", host.processName, "-t", "--", lock.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }.first
    }

    /// Every conversation the host runs now, with its process: the presence locks its processes
    /// hold, in one lsof (`-F pn`: a `p<pid>` line, then an `n<path>` line per file).
    static func geminiLiveConversations(host: GeminiHost) -> [String: pid_t] {
        let presence = host.presence
        guard FileManager.default.fileExists(atPath: presence.path) else { return [:] }
        var live: [String: pid_t] = [:]
        var pid: pid_t?
        for line in output("/usr/sbin/lsof", ["-a", "-c", host.processName, "-F", "pn", "+d", presence.path]).split(separator: "\n") {
            if line.hasPrefix("p") {
                pid = pid_t(line.dropFirst())
            } else if line.hasPrefix("n"), line.hasSuffix(".lock"), let pid {
                live[URL(fileURLWithPath: String(line.dropFirst())).deletingPathExtension().lastPathComponent] = pid
            }
        }
        return live
    }

    static func application(containing executable: String) -> SessionAppDestination? {
        guard let range = executable.range(of: ".app/") else { return nil }
        let appPath = String(executable[..<range.lowerBound]) + ".app"
        guard let identifier = Bundle(path: appPath)?.bundleIdentifier else { return nil }
        for destination in [SessionAppDestination.codex, .claude, .vscode, .antigravity, .cursor, .windsurf, .zed, .terminal] {
            if destination.bundleIdentifiers.contains(identifier) { return destination }
        }
        return nil
    }

    private static func output(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
