#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks use stand-ins for names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`, `ClaudeCodeManager`). No network, Keychain or iPad is touched: the T world
check answers its own requests and the Sidecar check runs without `--live`.
With names (`run_standalone_checks.py ClipboardChecks`), only those run.
"""
import json
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

root = Path(__file__).resolve().parent.parent
L = "func L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String { korean }\n"
DEMO = "enum DemoMode { static let isActive = false }\n"
LOG = "func debugLog(_ message: @autoclosure () -> String) {}\n"

# Keep the real undo timers, replacing the CLI commit with an in-memory completion.
cards = (root / "ClangNotch/Core/Autoloop/AutoloopManager.swift").read_text()
undo = cards[cards.index("    func withdraw(_ card:"):cards.index("    /// Runs every pending")]

view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
hover = view[view.index("    func handleHover("):view.index("    /// What moving away")]
hover = hover.replace("= Task {", "= Task { [self] in")

# The listing of project folders and their transcripts, as the app has it.
claude = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
listing = claude[claude.index("    /// A transcript in a project folder with the two dates"):claude.index("    private func findActiveSessionFiles(")]
moved_to = claude[claude.index("    nonisolated static func movedTo("):claude.index("    /// The newest title line, read backwards")]
listing = "enum ClaudeCodeManager {\n" + listing.replace("nonisolated private static func transcripts", "nonisolated static func transcripts") + "}\n"

# The session list's checks read its labels in Chinese, and need a transcript's name only as a stand-in.
sessions_stand_ins = ("func L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String { chinese ?? english }\n"
                      + LOG + listing.replace("enum ClaudeCodeManager {\n", "enum ClaudeCodeManager {\n"
                                              "    static func latestTitle(in file: URL) -> String? { nil }\n" + moved_to, 1)
                      + "enum CodexManager { static func threadName(fromTitle title: String) -> String? { nil } }\n")

tap = (root / "tools/tap.swift").read_text()
tap_index = next(line.strip() for line in tap.splitlines() if line.strip().startswith("return ") and "hits[nth]" in line)
tap_return = next(line.strip().split(" { key")[0][3:] for line in tap.splitlines() if line.strip().endswith("{ key(36) }"))
tap_checks = f"""
func tapHit(_ hits: [Int], nth: Int) -> Int? {{ {tap_index} }}
func tapReturn(_ args: [String]) -> Bool {{ {tap_return} }}
"""

remote = (root / "ClangNotch/Core/Helpers/RemoteSessionFollower.swift").read_text()
stream = ("enum RemoteSessionFollower {\n" + remote[remote.index("    enum Sink:"):remote.index("    enum Event {")]
          + "}\n" + remote[remote.index("final class RemoteFollowerStream:"):])

clipboard = (root / "ClangNotch/Core/Clipboard/ClipboardManager.swift").read_text()
clipboard_init = clipboard[clipboard.index("    private init()"):clipboard.index("    // MARK: - Lifecycle")]
clipboard_copy = clipboard[clipboard.index("    func copyToClipboard"):clipboard.index("    func remove(")]
clipboard_fixture = """
import AppKit
@MainActor final class ClipboardFixture {
    struct AppSettings { static let shared = AppSettings(); let enableClipboardHistory = false }
    enum CommandLine { static let arguments = ["test", "--white-house-sample"] }
    final class Board {
        var changeCount = 0
        func clearContents() { changeCount += 1 }
        func setString(_ text: String, forType: NSPasteboard.PasteboardType) {}
        func setData(_ data: Data, forType: NSPasteboard.PasteboardType) {}
        func writeObjects(_ urls: [NSURL]) {}
    }
    let pasteboard = Board()
    var lastChangeCount = 0
    static let imageFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    func start() {}
""" + clipboard_init.replace("private init", "init") + clipboard_copy + "}\n"

# The real manager on a pasteboard and in a folder of its own.
clipboard_own = (clipboard.replace("private let pasteboard = NSPasteboard.general", "let pasteboard = NSPasteboard.withUniqueName()")
                 .replace("private func poll()", "func poll()").replace("private var taking", "var taking").replace("import AppKit", "import AppKit\nimport ImageIO", 1)
                 .replace("""let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("com.charles.whitehousenotch/Clipboard", isDirectory: true)""",
                          "FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)"))
assert "NSPasteboard.general" not in clipboard_own and "cachesDirectory" not in clipboard_own

# The settings pages as they are, and every name standing on one: a switch's, a picker's, a section's,
# with those of the small views the page is made of. 关于 has none here, its updates are upstream's.
pages = (root / "ClangNotch/Views/Settings/AgentSettingsView.swift").read_text()
VIEW = re.compile(r"^(?:private )?struct (\w+)(?:<.*>)?: View \{\n(.*?)^\}", re.MULTILINE | re.DOTALL)
views = {found[1]: found[2] for file in (root / "ClangNotch/Views").rglob("*.swift") for found in VIEW.finditer(file.read_text())}
TEXT = r'"((?:[^"\\]|\\.)*)"'
LABEL = rf"L\({TEXT},\s*{TEXT},\s*{TEXT}\)"
NAME = re.compile(rf"(?:Toggle|Picker|LabeledContent|Field|Volume|Group|foldRow)\({LABEL}"
                  rf"|header: \{{\s*Text\({LABEL}\)|^ *Text\({LABEL}\)\n(?! *\.)", re.MULTILINE)


def names(view, seen):
    """The names on a view, each in the three languages."""
    seen.add(view)
    for found in NAME.finditer(views[view]):
        yield [text for text in found.groups() if text is not None]
    for inner in re.findall(r"\b([A-Z]\w+)\(", views[view]):
        if inner in views and inner not in seen:
            yield from names(inner, seen)


settings_names = [[page, language, name] for page, tab in re.findall(r"case \.(\w+): +(\w+SettingsTab)\(", pages) if page != "about"
                  for label in names(tab, set()) for language, name in zip(("ko", "en", "zh"), label)
                  if name not in ("사용", "Enabled", "启用") and "\\(" not in name]
settings_search = ("import SwiftUI\n" + pages[pages.index("enum SettingsPage:"):pages.index("/// Which page is shown and the back/forward")]
                   + "func L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String {\n"
                     "    SettingsSearchChecks.language == \"ko\" ? korean : SettingsSearchChecks.language == \"en\" ? english : chinese ?? english\n}\n"
                   + "let settingsNames: [[String]] = " + json.dumps(settings_names, ensure_ascii=False) + "\n")

session_page = (root / "ClangNotch/Views/ClaudeCode/SessionDetailView.swift").read_text()
steps_fold = session_page[session_page.index("struct StepsFold {"):session_page.index("/// Copies a reply as written")]

checks = [
    ("StepsFoldChecks", [], steps_fold),
    ("ClipboardChecks", ["ClangNotch/Models/ClipboardModels.swift"], clipboard_own[:clipboard_own.index("// MARK: - Demo")] + L + DEMO + """
struct AppSettings { static let shared = AppSettings(); let enableClipboardHistory = false }
"""),
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift", "ClangNotch/Core/Network/SpeedTestManager.swift"],
     L + "enum DemoMode { static let isActive = true }"),
    ("SidecarChecks", ["ClangNotch/Core/Sidecar/SidecarClient.swift",
                       "ClangNotch/Core/Sidecar/SidecarManager.swift"], L + DEMO),
    # Defines `debugLog` itself.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                          "ClangNotch/Core/Attention/AttentionGate.swift",
                          "ClangNotch/Core/Permission/ComposerSender.swift",
                          "ClangNotch/Models/ClipboardModels.swift",
                          "ClangNotch/Models/GeminiModels.swift",
                          "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                          "ClangNotch/Models/AgentInputModels.swift"], L + DEMO + clipboard_fixture + """
@MainActor final class ClipboardManager {
    static let shared = ClipboardManager()
    func lend() async -> Bool { true }
    func ownWrite() {}
}
"""),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift", "ClangNotch/Core/Hooks/AgentSettingsFile.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift", "ClangNotch/Core/Hooks/AgentSettingsFile.swift"], ""),
    ("GeminiChecks", ["ClangNotch/Core/Gemini/GeminiHooks.swift", "ClangNotch/Core/Hooks/AgentSettingsFile.swift",
                      "ClangNotch/Core/Gemini/GeminiTranscript.swift",
                      "ClangNotch/Core/Gemini/GeminiTurns.swift", "ClangNotch/Core/Gemini/GeminiSummaries.swift",
                      "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                      "ClangNotch/Models/GeminiModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift",
                      "ClangNotch/Models/AgentInputModels.swift"], L),
    ("AgentSettingsFileChecks", ["ClangNotch/Core/Hooks/AgentSettingsFile.swift", "ClangNotch/Core/Permission/PermissionHooks.swift",
                                 "ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/ClaudeCode/StatuslineBridge.swift",
                                 "ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift",
                                 "ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/Hooks/AgentSettingsFile.swift"], ""),
    ("SettingsSearchChecks", [], settings_search),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    ("HookHTTPServerChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift"], LOG),
    ("PermissionTextChecks", ["ClangNotch/Core/Permission/PermissionText.swift"], L),
    ("PermissionRiskChecks", ["ClangNotch/Core/Permission/PermissionRisk.swift",
                              "ClangNotch/Core/Permission/PermissionText.swift"], L),
    ("AutoloopCardChecks", ["ClangNotch/Core/Autoloop/AutoloopManager.swift", "ClangNotch/Core/Autoloop/PlanCard.swift",
                            "ClangNotch/Core/Autoloop/DecisionRecord.swift", "ClangNotch/Core/WhiteHouse/Overnight.swift",
                            "ClangNotch/Core/Helpers/FolderEvents.swift"], L + LOG + DEMO
     + "enum CardOrigin { static func link(title: String, createdAt: String?, about: String?) -> URL? { nil } }\n"),
    ("CardOriginChecks", ["ClangNotch/Core/Autoloop/CardOrigin.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], """
enum SessionAppResolver {
    static func claudeDesktopSession(conversationId: String) -> String? { nil }
    static func claudeDesktopSessionIsOpen(_ session: String) -> Bool { session == CardOriginChecks.openSession }
}
enum SessionAppLauncher {
    static func claudeLink(session: String) -> URL? { URL(string: "claude://code/continue?session=\\(session)") }
}
"""),
    ("NotchDropdownModelChecks", [], "extension HoverFixture {\n" + hover + "}\n"),
    ("DecisionRecordChecks", ["ClangNotch/Core/Autoloop/DecisionRecord.swift"], ""),
    ("HandoffChecks", ["ClangNotch/Core/WhiteHouse/Handoffs.swift"], ""),
    ("PlanCardChecks", ["ClangNotch/Core/Autoloop/PlanCard.swift"], ""),
    ("CodexAnswerRouteChecks", ["ClangNotch/Core/Codex/CodexAnswerRoute.swift", "ClangNotch/Core/Codex/CodexAppIPC.swift"], ""),
    ("AttentionChecks", ["ClangNotch/Core/Attention/AttentionGate.swift", "ClangNotch/Core/Attention/NewestFirst.swift",
                         "ClangNotch/Models/AgentInputModels.swift"], ""),
    ("UnseenFinishesChecks", ["ClangNotch/Core/Attention/UnseenFinishes.swift", "ClangNotch/Core/Attention/AttentionGate.swift",
                              "ClangNotch/Core/Settings/SessionRetention.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                              "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/AgentInputModels.swift"], L),
    ("CodexActivityScanChecks", ["ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], stream),
    ("BriefLedgerChecks", ["ClangNotch/Core/WhiteHouse/BriefLedger.swift", "ClangNotch/Core/WhiteHouse/Overnight.swift",
                           "ClangNotch/Models/CodexModels.swift",
                           "ClangNotch/Core/Gemini/GeminiTranscript.swift",
                           "ClangNotch/Core/Gemini/GeminiSummaries.swift", "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift",
                           "ClangNotch/Models/JSONLLineBuffer.swift", "ClangNotch/Models/GeminiModels.swift",
                           "ClangNotch/Models/CodexActivityScan.swift",
                           "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/AgentInputModels.swift"], L + """
enum ClaudeCodeManager {
    struct Transcript {
        let url: URL
        let modified: Date
    }
    struct ProjectFolder { let transcripts: [Transcript] }

    static func projectFolders(in projectsDir: URL) -> [ProjectFolder] {
        fatalError("BriefLedgerChecks only reads individual fixture files")
    }
}
"""),
    ("ScheduledTasksChecks", ["ClangNotch/Core/WhiteHouse/ScheduledTasks.swift", "ClangNotch/Models/AgentInputModels.swift"], ""),
    ("WhoseTurnChecks", ["ClangNotch/Models/AgentInputModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift",
                         "ClangNotch/Models/JSONLLineBuffer.swift",
                         "ClangNotch/Models/CodexModels.swift", "ClangNotch/Models/GeminiModels.swift"], L),
    ("ReplyBlockChecks", ["ClangNotch/Models/ReplyBlock.swift"], ""),
    ("ProjectListingChecks", [], listing),
    ("SessionListChecks", ["ClangNotch/Models/AgentInputModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift",
                           "ClangNotch/Models/CodexModels.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                           "ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Core/Codex/CodexAppIPC.swift",
                           "ClangNotch/Core/Codex/CodexAnswerRoute.swift", "ClangNotch/Core/Settings/SessionRetention.swift",
                           "ClangNotch/Core/Sessions/SessionFolder.swift", "ClangNotch/Core/Sessions/SessionSearch.swift",
                           "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift"],
     sessions_stand_ins),
    ("ReadingsChecks", ["ClangNotch/Core/WhiteHouse/Readings.swift", "ClangNotch/Core/WhiteHouse/BriefConfig.swift"], DEMO),
    ("OvernightChecks", ["ClangNotch/Core/WhiteHouse/Overnight.swift"], ""),
    ("BillWithdrawalsChecks", ["ClangNotch/Core/WhiteHouse/BillWithdrawals.swift",
                               "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                               "ClangNotch/Models/CodexModels.swift",
                               "ClangNotch/Models/AgentInputModels.swift"], L + DEMO + LOG + """
struct AutoloopCard { let id: Int; let title: String }
@MainActor final class AutoloopManager {
    static let shared = AutoloopManager()
    nonisolated static let undoWindow: TimeInterval = 0.5
    nonisolated static let defaultWithdrawResult = ""
    struct PendingWithdrawal: Equatable { let result: String; let deadline: Date }
    enum Receipt { case sending }
    var receipts: [Int: Receipt] = [:]
    var withdrawing: [Int: PendingWithdrawal] = [:]
    var withdrawCompletions: [Int: @MainActor (Bool) -> Void] = [:]
    private func commitWithdrawal(_ id: Int) {
        guard withdrawing.removeValue(forKey: id) != nil else { return }
        withdrawCompletions.removeValue(forKey: id)?(true)
    }
""" + undo + """
}
struct BriefSession { let id: String; let title: String; let question: String? }
struct PermissionRequestItem {
    struct Text { let full: String }
    let toolName: String
    let text: Text
}
enum SessionAsk {
    case claudeQuestion(ClaudeInputRequest, sessionId: String, answerable: Bool)
    case claudeNextStep(ClaudeInputRequest, sessionId: String, answerable: Bool, sending: Bool = false)
    case codexQuestion(CodexInputRequest, sessionId: String, answerable: Bool)
    case permission(PermissionRequestItem?)
    case text
}
@MainActor final class ClaudeCodeManager {
    static let shared = ClaudeCodeManager()
    var withdrawn: Set<String> = []
    var relisted: [String] = []
    func setInputRequest(id: String, withdrawn hidden: Bool) {
        if hidden { withdrawn.insert(id) } else { withdrawn.remove(id) }
    }
    func relist(conversation: String) { relisted.append(conversation) }
    var putAway: [String: Date] = [:]
    func setPutAway(_ conversation: String, at: Date?) { putAway[conversation] = at }
}
@MainActor final class CodexManager {
    static let shared = CodexManager()
    func setInputRequest(id: String, withdrawn: Bool) {}
    var putAway: [String: Date] = [:]
    func setPutAway(_ thread: String, at: Date?) { putAway[thread] = at }
}
@MainActor final class GeminiManager {
    static let shared = GeminiManager()
    var putAway: [String: Date] = [:]
    func setPutAway(_ conversation: String, at: Date?) { putAway[conversation] = at }
}
@MainActor final class UnseenFinishes {
    static let shared = UnseenFinishes()
    var seen: [String] = []
    func see(_ ids: [String], _ why: String, inBrief: Bool = false) { seen += ids }
}
@MainActor final class Overnight {
    static let shared = Overnight()
    var seen: [String] = []
    func markSeen(_ ids: [String], at: Date) { seen += ids }
}
"""),
    ("FuzzChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift", "ClangNotch/Core/Permission/PermissionText.swift",
                    "ClangNotch/Core/Permission/PermissionRisk.swift", "ClangNotch/Core/Update/AppVersion.swift"], L + LOG + tap_checks),
]

if sys.argv[1:]:
    checks = [check for check in checks if check[0] in sys.argv[1:]]
    assert len(checks) == len(sys.argv[1:]), "No check of that name"


def run(check, folder):
    """Compiles one check and runs it. Its output, and whether it passed."""
    name, sources, stand_ins = check
    stub = Path(folder) / f"{name}StandIns.swift"
    stub.write_text("import Foundation\n" + stand_ins)
    # Named for this run: `UserDefaults.standard` goes by the program's name, and two runs at once under
    # one name write over each other's settings.
    binary = Path(folder) / f"{name}-{Path(folder).name}"
    for command in (["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                     *(["-DDEBUG"] if name == "BillWithdrawalsChecks" else []),
                     *[str(root / source) for source in sources],
                     str(root / "tests" / f"{name}.swift"), str(stub), "-o", str(binary)],
                    [str(binary)]):
        done = subprocess.run(command, check=False, capture_output=True, text=True)
        if done.returncode != 0:
            return f"{name}: {command[0]} exited with {done.returncode}\n{done.stdout}{done.stderr}", False
    return done.stdout + done.stderr, True


# What the checks saved stays behind as files of their own names, written by the system after they are
# gone (218 of them by 2026-12-24): each run clears the ones that are over an hour old.
preferences = Path.home() / "Library/Preferences"
for pattern in ("clangnotch-bill-withdrawals-*.plist", "*-clangnotch-*-checks-*.plist"):
    for old in preferences.glob(pattern):
        try:
            if time.time() - old.stat().st_mtime > 3600:
                old.unlink()
        except FileNotFoundError:   # another run cleared it
            pass

# The checks share nothing, and most of the time is the compiler's: four at a time.
with (
    tempfile.TemporaryDirectory(prefix="clangnotch-standalone-checks-") as folder,
    ThreadPoolExecutor(max_workers=4) as pool,
):
    results = list(pool.map(lambda check: run(check, folder), checks))
for text, _ in results:
    print(text, end="" if text.endswith("\n") else "\n")
if not all(passed for _, passed in results):
    sys.exit(1)
