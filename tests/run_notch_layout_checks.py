"""Compile the production sizing/state machine without launching app managers."""
import re
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
notch = root / "ClangNotch/Views/Notch"
main = (notch / "ClangNotchContentView.swift").read_text()
# The notch's view is one type over several files (ClangNotchContentView+….swift): a member is
# looked up in all of them.
view = main + "".join(path.read_text() for path in sorted(notch.glob("ClangNotchContentView+*.swift")))
# Compile the exact production enum, not a test reimplementation of its policy.
mode = main[main.index("enum NotchMode:"):main.index("struct ClangNotchContentView:")]

def declaration(signature, source, indent):
    """Where the one declaration with this signature starts. The view's members are named here
    without `private`: one that another file of the type reads has none."""
    pattern = "^" + re.escape(indent) + "(?:private )?" + re.escape(signature)
    found = [match.start() for match in re.finditer(pattern, source, re.MULTILINE)]
    assert len(found) == 1, f"{signature!r} is declared {len(found)} times"
    return found[0]

def block(signature, source=view, indent="    "):
    start = declaration(signature, source, indent)
    closing = "\n" + indent + "}"
    return source[start:source.index(closing, start) + len(closing)] + "\n"

def line(signature, source=view):
    start = declaration(signature, source, "    ")
    return source[start:source.index("\n", start) + 1]

# Keep the actual views, sizing and timers; agent state and navigation are stubbed.
dropdowns = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()
questions = "".join(block(signature, source=dropdowns, indent="") for signature in [
    "struct DropdownButton:", "struct DismissPill:", "private struct DismissPillOption:", "@MainActor enum Unsent",
])
questions += '''
@MainActor final class CodexQuestionLayoutFixture {
    let notchVM: NotchViewModel
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    var showQuestionNotice = false
    var questionExpanded = false
    var questionDismissOpen = false
    var askingSessionOrigin: (label: String, host: String?)? { nil }
    func clearQuestionNotice() {}
    func putAwayQuestion() {}
    var showPermissionNotice = false
    var showBillNotice = false
    var decisionWaits = false
    var claudeQuestionAnswer: (([String: Any]) -> Void)? = nil
    var codexQuestionAnswer: (([String: Any]) -> Void)? = nil
    var askingSessionOpenTitle = "Go"
    init(notchVM: NotchViewModel) { self.notchVM = notchVM }
    func goToAskingSession() {}
    func isAnswered(_ request: ClaudeInputRequest) -> Bool { false }
    func isAnswered(_ request: CodexInputRequest) -> Bool { false }
    // The 다음 단계 드롭다운 has its own view; this fixture checks the plain question.
    func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View { EmptyView() }
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat { 0 }
    func resetClosedJellyReveal() {}
    // Nothing else holds the dropdown here, so restoring it means closing it.
    func restorePeek() { notchVM.close() }
'''
for signature in ["var showDecisionNotice:", "var questionScale:", "var questionDown:", "let codexGlowColor"]:
    questions += line(signature)
questions += block("func forThisQuestion(").replace("== questionDown", "== self.questionDown")
for signature in ["var questionNoticeColor:",
                  "var questionContent:", "var plainQuestionContent:",
                  "struct QuestionOptionsView:"]:
    questions += (block(signature).replace("{ goToAskingSession() }", "{ self.goToAskingSession() }")
                  .replace("isAnswered: isAnswered(", "isAnswered: self.isAnswered("))
questions += (block("var questionHeader:")
              .replace("putAwayQuestion()", "self.putAwayQuestion()")
              .replace("clearQuestionNotice()", "self.clearQuestionNotice()")
              .replace("$questionDismissOpen", "Binding(get: { self.questionDismissOpen }, set: { self.questionDismissOpen = $0 })"))
for signature in ["func triggerCodexInputNotice(", "func triggerClaudeInputNotice(",
                  "func showInputNotice(",
                  "func dismissQuestionNotice("]:
    questions += block(signature).replace("private func", "func", 1)
questions += "}\n"
questions += '''
@MainActor final class NotchChromeFixture {
    struct State {
        var isLocked = false
        var activePlaceName: String?
        var closedNotchLowBattery: Int?
    }
    let notchVM = NotchViewModel()
    var anyAIActive = false
    var keyboardLockManager = State()
    var tetherMonitor = State()
    var batteryManager = State()
    var doneFlash: Int?
    struct NowPlaying { var isShowing = false }
    var nowPlayingMonitor = NowPlaying()
    var closedTally = AttentionTally()
'''
for signature in ["var baseNotchActive:", "var closedNotchShows:"]:
    questions += block(signature).replace("private var", "var", 1)
questions += "}\n"

# Whom the message box counts, over sessions listed by hand.
questions += '''
struct SessionDetailTarget: Equatable {
    let agent: AgentKind
    let sessionId: String
}
@MainActor final class TallyFixture {
    struct Manager<State> {
        var sessionsWaitingOnYou: [FixtureSession] = []
        var sessionStates: [String: State] = [:]
    }
    struct Settings {
        var showSourceClaudeCode = true
        var showSourceCodex = true
        var showSourceGemini = true
        var showPermissionIndicator = true
    }
    struct Unseen {
        struct Row {
            let agent: AgentKind
            let end: TurnEnd
        }
        var rows: [String: Row] = [:]
    }
    var claudeCodeManager = Manager<ClaudeCodeState>()
    var codexManager = Manager<CodexState>()
    var geminiManager = Manager<GeminiState>()
    var settings = Settings()
    var unseen = Unseen()
'''
for signature in ["var waitingOnYou:", "var sessionsForYou:", "var closedTally:"]:
    questions += block(signature)
questions += "}\n"

# Only the battery badge and waveform sizing are used by the closed-header calculation.
battery = (root / "ClangNotch/Views/Battery/BatteryView.swift").read_text()
badge = block("struct ClosedLowBatteryBadge:", source=battery, indent="")
questions += "enum ClosedLowBatteryBadge {\n"
for signature in ["static let wingIconWidth", "private static let iconWidth", "private static let nub"]:
    questions += line(signature, source=badge)
questions += block("static func width(", source=badge) + "}\n"
media = (root / "ClangNotch/Views/Media/NowPlayingViews.swift").read_text()
questions += "enum MediaWaveform {\n" + block("struct Style:", source=media) + "}\n"

questions += '''
struct FixtureSession { let id: String }
@MainActor final class ClosedWingFixture {
    struct Claude {
        var state = ClaudeCodeState()
        var sessionStates: [String: ClaudeCodeState] = [:]
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive || sessionStates.values.contains { $0.isActive } }
        var workingCount: Int { sessionStates.values.filter { $0.standing == .working }.count }
    }
    struct Codex {
        var state = CodexState()
        var sessionStates: [String: CodexState] = [:]
        var pendingInputRequests: [CodexInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive || sessionStates.values.contains { $0.isActive } }
        var workingCount: Int { sessionStates.values.filter { $0.standing == .working }.count }
    }
    struct Gemini {
        var hasAnySessionActivity = false
        var workingCount = 0
        var wingState: GeminiState?
    }
    struct Settings {
        var showSourceCodex = true
        var showSourceClaudeCode = true
        var showSourceGemini = true
        var compactWings = true
        var showPermissionIndicator = true
        var nowPlayingMiniWhileWorking = true
    }
    struct Tether {
        var activePlaceName: String?
        var connectedLabel = ""
    }
    var claudeCodeManager = Claude()
    var codexManager = Codex()
    var geminiManager = Gemini()
    var settings = Settings()
    var keyboardLockManager = NotchChromeFixture.State()
    var batteryManager = NotchChromeFixture.State()
    var tetherMonitor = Tether()
    var nowPlayingMonitor = NotchChromeFixture.NowPlaying()
    var closedTally = AttentionTally()
    let notchVM = NotchViewModel()
    var closedDisplayedLabel = ""
    struct DoneFlash { let source: AgentKind }
    var doneFlash: DoneFlash?
'''
for signature in ["static let wingLabelCap", "static let besideIconSize",
                  "let claudeGlowColor", "let claudeBrightColor", "let codexGlowColor",
                  "let codexBrightColor", "let codexIndicatorColor"]:
    questions += line(signature)
for signature in ["struct WingTool {", "static func wingCountWidth(", "static func signWidth(",
                  "var claudeHasRealActivity:", "var claudeHasActivity:", "var codexHasRealActivity:",
                  "var geminiHasRealActivity:", "func glow(", "var isClaudeQuestionWait:",
                  "var isCodexQuestionWait:", "var hasPermissionNeeded:", "var showsDone:"]:
    questions += block(signature)
questions += '''
    func layout() -> (leftVisible: Bool, claudeOnRight: Bool, leftWidth: CGFloat, rightWidth: CGFloat, batteryWings: Bool,
                      wholeRight: CGFloat) {
'''
# Run the exact closed-header decisions and width calculations, without its view rendering.
questions += block("var closedHeader:").split("{", 1)[1].split("        if !hasAnyContent {", 1)[0]
questions += '''
        return (hasLeftWing, showsTrailWing && trailAgent == .claude, leftWingWidth, baseRightWingWidth, showsBatteryWings,
                rightWingWidth)
    }
}
'''
with tempfile.TemporaryDirectory(prefix="clangnotch-layout-checks-") as folder:
    temp = Path(folder)
    enum_file = temp / "NotchMode.swift"
    enum_file.write_text("import SwiftUI\nimport AppKit\nfunc L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String { korean }\n" + mode + questions)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Models/NotchSizing.swift"),
        str(root / "ClangNotch/Models/NotchViewModel.swift"),
        str(root / "ClangNotch/Models/CodexModels.swift"),
        str(root / "ClangNotch/Models/AgentInputModels.swift"),
        str(root / "ClangNotch/Models/ClaudeCodeModels.swift"),
        str(root / "ClangNotch/Models/JSONLLineBuffer.swift"),
        str(root / "ClangNotch/Models/GeminiModels.swift"),
        str(root / "ClangNotch/Views/Notch/NotchShape.swift"),
        str(root / "ClangNotch/Views/Notch/DoneCheckmarkView.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift"),
        str(root / "ClangNotch/Views/Notch/WhiteHouseTheme.swift"),
        str(root / "ClangNotch/Views/Notch/ThinScrollers.swift"),
        str(root / "ClangNotch/Views/Notch/NotchGlowLayers.swift"),
        str(root / "ClangNotch/Views/Notch/WingFade.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift"),
        str(root / "ClangNotch/Views/Notch/ClaudeIconHat.swift"),
        str(root / "ClangNotch/Window/NotchDetector.swift"),
        str(root / "ClangNotch/Window/NotchShell.swift"),
        str(root / "ClangNotch/Core/Appearance/NotchTheme.swift"),
        str(root / "ClangNotch/Views/Notch/IdleLandingFade.swift"),
        str(enum_file), str(root / "tests/NotchLayoutChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
