import Foundation

/// Clearing a next-step box in the notch was kept only in memory, apart from the brief's
/// 撤案: a relaunch brought the box back, and each place still showed what the other had let
/// go of. Both now go through `BillWithdrawals`.
@main
struct BillWithdrawalsChecks {
    @MainActor static func main() async throws {
        let suite = "clangnotch-bill-withdrawals-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let claude = ClaudeCodeManager.shared
        func relaunched() -> BillWithdrawals { BillWithdrawals(defaults: defaults) }

        // 连通知一起清除 and the Agents tab's X: gone at once, everywhere, for good.
        let store = relaunched()
        store.withdraw(requestId: "box", billId: "claude:a", title: "会话", undoable: false)
        let cleared = Date()
        precondition(claude.withdrawn == ["box"], "Clearing has to take the request out of the notch")
        precondition(store.hidesRequest("box") && store.hidesSession("claude:a", fingerprint: "req:box"),
                     "One record has to hide it in the notch and in the brief")
        precondition(relaunched().hidesRequest("box"), "A cleared request must not come back with a relaunch: save the record")
        precondition(UnseenFinishes.shared.seen == ["a"], "Whoever puts its question away knows the conversation finished")
        precondition(!store.hidesRequest("box2") && !store.hidesSession("claude:a", fingerprint: "req:box2"),
                     "The same session's next question has to show")

        // The question the turn closed on goes with its box; what is said later doesn't.
        precondition(relaunched().hidesText("claude:a", lastSaid: cleared.addingTimeInterval(-60)),
                     "The closing question must not put a cleared session back on the desk")
        precondition(!store.hidesText("claude:a", lastSaid: cleared.addingTimeInterval(60)), "A later question has to show")
        precondition(!store.hidesText("claude:b", lastSaid: cleared.addingTimeInterval(-60)), "Another session is untouched")

        // 恢复: back in the notch too, and its session is read again however long it was quiet.
        store.restore(store.records[0])
        precondition(claude.withdrawn.isEmpty && claude.relisted == ["a"], "恢复 has to bring the request back to the notch")
        precondition(!relaunched().hidesRequest("box"), "恢复 has to be saved")

        // 撤案 in the notch: 撤销 in place first, and the request stays until the window has passed.
        store.withdraw(requestId: "undo", billId: "claude:a", title: "会话", undoable: true)
        precondition(store.undoable["undo"] != nil && !store.hidesRequest("undo") && claude.withdrawn.isEmpty,
                     "Inside the undo window the notch keeps the request: hiding it lets its hook go")
        precondition(store.hidesSession("claude:a", fingerprint: "req:undo"), "The brief lets go of it at once")
        precondition(relaunched().hidesRequest("undo"), "Quitting inside the window must not lose the 撤案")
        store.undoRequest("undo")
        precondition(store.undoable.isEmpty && store.records.isEmpty, "撤销 has to take the record back")

        // Withdrawn again right after 撤销: the first window's end must not cut the second short.
        try await Task.sleep(for: .seconds(AutoloopManager.undoWindow * 0.6))
        store.withdraw(requestId: "undo", billId: "claude:a", title: "会话", undoable: true)
        try await Task.sleep(for: .seconds(AutoloopManager.undoWindow * 0.6))
        precondition(store.undoable["undo"] != nil && claude.withdrawn.isEmpty, "Each 撤案 has its own undo window")
        try await Task.sleep(for: .seconds(AutoloopManager.undoWindow))
        precondition(store.undoable.isEmpty && store.hidesRequest("undo") && claude.withdrawn == ["undo"],
                     "After its window the request leaves the notch")
        store.undoRequest("undo")

        // 撤案 in the brief reaches the notch as well.
        let request = ClaudeInputRequest.wrapUp(id: "brief", input: ["ask": "要提交吗？"])!
        store.withdraw(session: BriefSession(id: "claude:c", title: "会话", question: "要提交吗？"),
                       ask: .claudeNextStep(request, sessionId: "s", answerable: true))
        precondition(store.banner != nil && store.undoable["brief"] != nil, "The brief's 撤案 has the same undo window")
        try await Task.sleep(for: .seconds(AutoloopManager.undoWindow * 1.5))
        precondition(claude.withdrawn == ["brief"], "The brief's 撤案 has to take the request out of the notch")

        // Older releases used the same id for every tool-less notification.
        store.withdraw(session: BriefSession(id: "claude:d", title: "会话", question: nil),
                       ask: .claudeQuestion(ClaudeInputRequest(id: "notification", input: nil), sessionId: "s", answerable: false))
        precondition(!store.hidesRequest("notification"), "A request without an id of its own can't be hidden by id")

        let notice = ClaudeInputRequest(id: "notification:" + UUID().uuidString, input: nil)
        store.withdraw(session: BriefSession(id: "claude:d", title: "会话", question: nil),
                       ask: .claudeQuestion(notice, sessionId: "s", answerable: false))
        precondition(store.undoable[notice.id] == nil, "An ephemeral notice must not become a saved tool withdrawal")
        precondition(!store.hidesSession("claude:d", fingerprint: "req:notification:" + UUID().uuidString))

        // Withdrawn requests stay in the state for 恢复 and are out of what waits.
        var state = ClaudeCodeState()
        state.inputRequests = [request]
        precondition(state.isAwaitingInput)
        state.inputRequests[0].withdrawn = true
        precondition(!state.isAwaitingInput && state.pendingInputRequests.isEmpty && state.inputRequests.count == 1,
                     "A withdrawn request is kept but doesn't count as waiting")

        // A copy that only looks (started on the brief's samples, as verify's are) shares the
        // installed app's defaults: it reads them and writes nothing back, or its whole list
        // would drop what the app withdrew in the meantime.
        let looking = BillWithdrawals(defaults: defaults, writes: false)
        precondition(looking.hidesRequest("brief"), "A copy that only looks still reads what is withdrawn")
        looking.withdraw(requestId: "look", billId: "claude:e", title: "会话", undoable: false)
        looking.restore(looking.records.first { $0.requestId == "brief" }!)
        precondition(!relaunched().hidesRequest("look") && relaunched().hidesRequest("brief"),
                     "A copy that only looks must not write the withdrawals: pass writes: false only for it")
        for id in [42, -42] {
            let card = AutoloopCard(id: id, title: "周报")
            store.withdraw(card: card, reason: nil)
            store.undoCard(id)
            try await Task.sleep(for: .seconds(AutoloopManager.undoWindow * 0.6))
            store.withdraw(card: card, reason: nil)
            try await Task.sleep(for: .seconds(AutoloopManager.undoWindow * 0.6))
            precondition(store.records.first { $0.cardId == id }?.state == .pending, "Old timer closed card \(id)")
            try await Task.sleep(for: .seconds(AutoloopManager.undoWindow))
            precondition(store.records.first { $0.cardId == id }?.state == .resolved)
        }
        print("BillWithdrawalsChecks: all passed")
    }
}
