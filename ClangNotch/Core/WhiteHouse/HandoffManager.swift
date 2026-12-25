import Combine
import Foundation

/// Follows the hand-off ledger (`HandoffLedger`) for the brief's cabinet and the notch's
/// session list: what each session has handed to Codex or Gemini, and where each stands.
@MainActor
final class HandoffManager: ObservableObject {
    static let shared = HandoffManager()

    /// The lines to hang under each conversation.
    @Published private(set) var lines: [String: [HandoffLine]] = [:]

    /// Until the ledger can be watched, every few seconds; after that only for what time alone
    /// changes (a settled matter leaves after its day) and for an event the system dropped.
    private var timer: Timer?
    private var events: FolderEvents?
    private var watched: [String] = []
    private var reading = false
    /// Something changed while a read was under way: read once more when it is back.
    private var changedSince = false

    private static let unwatchedInterval: TimeInterval = 5
    private static let watchedInterval: TimeInterval = 600

    private init() {}

    func start() {
        guard timer == nil else { return }
        tick(every: Self.unwatchedInterval)
        refresh()
    }

    /// A handful of small files, read when one of them changes, not on a clock: on a busy day
    /// the ledger changes some eighty times, and it used to be read seventeen thousand.
    func refresh() {
        guard !reading else {
            changedSince = true
            return
        }
        reading = true
        Task.detached(priority: .utility) {
            let lines = HandoffLedger.lines(HandoffLedger.read())
            let folders = [HandoffLedger.folder.path].filter { FileManager.default.fileExists(atPath: $0) }
            await MainActor.run {
                let manager = HandoffManager.shared
                manager.reading = false
                if manager.lines != lines { manager.lines = lines }
                manager.watch(folders)
                if manager.changedSince {
                    manager.changedSince = false
                    manager.refresh()
                }
            }
        }
    }

    private func watch(_ folders: [String]) {
        guard folders != watched else { return }
        watched = folders
        events?.stop()
        events = FolderEvents(folders: folders, latency: 0.5) { _ in
            Task { @MainActor in HandoffManager.shared.refresh() }
        }
        tick(every: events == nil ? Self.unwatchedInterval : Self.watchedInterval)
    }

    private func tick(every seconds: TimeInterval) {
        guard timer?.timeInterval != seconds else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in
            Task { @MainActor in HandoffManager.shared.refresh() }
        }
        timer.tolerance = seconds / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func lines(for conversation: String?) -> [HandoffLine] {
        conversation.flatMap { lines[$0] } ?? []
    }
}
