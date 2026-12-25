import Foundation

/// A setting typed into the search as it stands on its page finds that page. The names are the pages'
/// own (`run_standalone_checks.py`): 64 of 88 weren't found, Claude Code among them (2026-12-25).
@main
enum SettingsSearchChecks {
    nonisolated(unsafe) static var language = "zh"

    static func main() {
        precondition(settingsNames.count > 200, "The names on the settings pages weren't read")
        let missed = settingsNames.filter { name in
            language = name[1]
            return !SettingsPage.found(name[2]).contains { $0.rawValue == name[0] }
        }
        precondition(missed.isEmpty, "The settings search doesn't find, add a word to `SettingsPage.keywords`:\n"
                     + missed.map { $0.joined(separator: " ") }.joined(separator: "\n"))

        language = "zh"
        // Said in more words than the page has.
        precondition(SettingsPage.found("开机自动启动") == [.general])
        precondition(SettingsPage.found(" SSH ") == [.agents])
        precondition(SettingsPage.found("天气预报").isEmpty)
        // A word added to one page took the other out of the list.
        precondition(Set(SettingsPage.found("电量低")) == [.notch, .features])
        print("Settings search checks passed")
    }
}
