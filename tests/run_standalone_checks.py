#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks use stand-ins for names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`, `ClaudeCodeManager`). No network, Keychain or iPad is touched: the T world
check answers its own requests and the Sidecar check runs without `--live`.
"""
import subprocess
import sys
import tempfile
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
hover = view[view.index("    private func handleHover("):view.index("    /// What moving away")]
hover = hover.replace("private func handleHover", "func handleHover").replace("= Task {", "= Task { [self] in")

# The listing of project folders and their transcripts, as the app has it.
claude = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
listing = claude[claude.index("    /// A transcript in a project folder with the two dates"):claude.index("    private func findActiveSessionFiles(")]
listing = "enum ClaudeCodeManager {\n" + listing.replace("nonisolated private static func transcripts", "nonisolated static func transcripts") + "}\n"

# The session list's checks read its labels in Chinese, and need a transcript's name only as a stand-in.
sessions_stand_ins = ("func L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String { chinese ?? english }\n"
                      + LOG + listing.replace("enum ClaudeCodeManager {\n", "enum ClaudeCodeManager {\n"
                                              "    static func latestTitle(in file: URL) -> String? { nil }\n", 1)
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

checks = [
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
                          "ClangNotch/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Models/AgentInputModels.swift"], L + DEMO + clipboard_fixture),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift"], ""),
    ("GeminiChecks", ["ClangNotch/Core/Gemini/GeminiHooks.swift", "ClangNotch/Core/Gemini/GeminiTranscript.swift",
                      "ClangNotch/Core/Gemini/GeminiTurns.swift", "ClangNotch/Core/Gemini/GeminiSummaries.swift",
                      "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift",
                      "ClangNotch/Models/GeminiModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift",
                      "ClangNotch/Models/AgentInputModels.swift"], L),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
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
    ("CardOriginChecks", ["ClangNotch/Core/Autoloop/CardOrigin.swift"], """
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
    ("AttentionChecks", ["ClangNotch/Core/Attention/AttentionGate.swift", "ClangNotch/Core/Attention/NewestFirst.swift"], ""),
    ("UnseenFinishesChecks", ["ClangNotch/Core/Attention/UnseenFinishes.swift", "ClangNotch/Core/Attention/AttentionGate.swift",
                              "ClangNotch/Core/Settings/SessionRetention.swift", "ClangNotch/Models/JSONLLineBuffer.swift",
                              "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/AgentInputModels.swift"], L),
    ("CodexActivityScanChecks", ["ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], stream),
    ("BriefLedgerChecks", ["ClangNotch/Core/WhiteHouse/BriefLedger.swift", "ClangNotch/Core/WhiteHouse/Overnight.swift",
                           "ClangNotch/Models/CodexModels.swift",
                           "ClangNotch/Core/Gemini/GeminiTranscript.swift",
                           "ClangNotch/Core/Gemini/GeminiSummaries.swift", "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift",
                           "ClangNotch/Models/GeminiModels.swift",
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
    ("ScheduledTasksChecks", ["ClangNotch/Core/WhiteHouse/ScheduledTasks.swift"], ""),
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
                               "ClangNotch/Models/ClaudeCodeModels.swift",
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
    case claudeNextStep(ClaudeInputRequest, sessionId: String, answerable: Bool)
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
}
@MainActor final class CodexManager {
    static let shared = CodexManager()
    func setInputRequest(id: String, withdrawn: Bool) {}
}
@MainActor final class UnseenFinishes {
    static let shared = UnseenFinishes()
    var seen: [String] = []
    func see(_ ids: [String], _ why: String) { seen += ids }
}
"""),
    ("FuzzChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift", "ClangNotch/Core/Permission/PermissionText.swift",
                    "ClangNotch/Core/Permission/PermissionRisk.swift", "ClangNotch/Core/Update/AppVersion.swift"], L + LOG + tap_checks),
]

def run(check, folder):
    """Compiles one check and runs it. Its output, and whether it passed."""
    name, sources, stand_ins = check
    stub = Path(folder) / f"{name}StandIns.swift"
    stub.write_text("import Foundation\n" + stand_ins)
    binary = Path(folder) / name
    for command in (["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                     *(["-DDEBUG"] if name == "BillWithdrawalsChecks" else []),
                     *[str(root / source) for source in sources],
                     str(root / "tests" / f"{name}.swift"), str(stub), "-o", str(binary)],
                    [str(binary)]):
        done = subprocess.run(command, check=False, capture_output=True, text=True)
        if done.returncode != 0:
            return f"{name}: {command[0]} exited with {done.returncode}\n{done.stdout}{done.stderr}", False
    return done.stdout + done.stderr, True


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
