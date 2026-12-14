import Foundation

/// What the brief is told about its user's own work, in
/// `~/Library/Application Support/com.charles.whitehousenotch/brief.json`. Read once, when the
/// brief first needs it: a change takes the app's next start. Every key is optional. Without the
/// file, or with one that is not a JSON object, the brief runs on its defaults; a key of the
/// wrong shape keeps its default and the other keys still count.
///
///     {
///       "departments": { "treasury": ["ledger-reports", "对账"], "press": ["quill-docs"] },
///       "closedWorkspaces": ["old-client-site"],
///       "routineTitles": { "每周一 9 点 · 财务周报": "weekly-finance-report" },
///       "shelves": [
///         { "taskId": "weekly-finance-report", "folder": "~/Notes/Reports", "vault": "~/Notes" }
///       ]
///     }
struct BriefConfig: Decodable, Equatable {
    /// Department id (`treasury`, `labor`, `education`, `commerce`, `dni`, `ostp`, `press`,
    /// `archives`) → the keywords that file a session under it: a session goes to the first
    /// department one of whose keywords is in its folder or title, capitals and all. A department
    /// named here has these keywords instead of its defaults; one left out keeps its defaults.
    var departments: [String: [String]] = [:]
    /// A session whose folder path has one of these in it is left out of the brief: work that has
    /// ended. None by default.
    var closedWorkspaces: [String] = []
    /// A scheduled task's session title → the task's id in the scheduler. Sessions with that
    /// title are the task's runs, and the task is listed under the title. None by default: a
    /// task is then listed under its own name.
    var routineTitles: [String: String] = [:]
    /// Where scheduled tasks leave what they write for reading. None by default.
    var shelves: [Shelf] = []

    struct Shelf: Decodable, Equatable {
        /// The task's id in the scheduler.
        let taskId: String
        /// The folder of notes or reports the task writes to. `~` is the home folder.
        let folder: String
        /// The Obsidian vault the folder is in, for `[[links]]` and `![[embeds]]`. Left out for
        /// a folder of plain Markdown.
        let vault: String?
    }

    /// A `--demo` copy runs on the defaults, whatever the user's own file says: its brief is a
    /// made-up studio's (`DemoBrief`), filed the way a new user's sessions are.
    static let shared: BriefConfig = {
        if DemoMode.isActive { return BriefConfig() }
        #if DEBUG
        // `--white-house-config <file>`: that file in place of the user's, for a check that must
        // come out the same on every Mac (`tools/verify.sh`).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--white-house-config"), i + 1 < args.count {
            return load(from: URL(fileURLWithPath: args[i + 1]))
        }
        #endif
        return load(from: file)
    }()

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.charles.whitehousenotch/brief.json")
    }

    static func load(from file: URL) -> BriefConfig {
        guard let data = try? Data(contentsOf: file) else { return BriefConfig() }
        return (try? JSONDecoder().decode(BriefConfig.self, from: data)) ?? BriefConfig()
    }

    init() {}

    private enum CodingKeys: String, CodingKey { case departments, closedWorkspaces, routineTitles, shelves }

    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        // An empty keyword is in every text: it would file everything under one department, or
        // close every workspace.
        if let own = try? keys.decode([String: [String]].self, forKey: .departments) {
            departments = own.mapValues { $0.filter { !$0.isEmpty } }
        }
        if let own = try? keys.decode([String].self, forKey: .closedWorkspaces) {
            closedWorkspaces = own.filter { !$0.isEmpty }
        }
        if let own = try? keys.decode([String: String].self, forKey: .routineTitles) { routineTitles = own }
        if let own = try? keys.decode([Shelf].self, forKey: .shelves) { shelves = own }
    }
}
