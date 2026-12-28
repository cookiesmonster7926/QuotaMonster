import Foundation

/// 面板列上的工單進度。
public enum PanelTickets {

    /// 要多新、算哪幾張照工單頁（`BoardPage.panelLine`）。
    ///
    /// 只拿 `sessionIds` 那幾個去組：保存的紀錄會一直長，面板開著時每 5 秒算一次。
    ///
    /// - Returns: 看板上有工單的那幾個；其餘不在裡面。
    public static func progress(history: [BoardSession], live: [BoardSession]?,
                                sessionIds: Set<String>, now: Date,
                                calendar: Calendar) -> [String: RowTicketProgress] {
        func asked(_ sessions: [BoardSession]) -> [BoardSession] {
            sessions.filter { sessionIds.contains($0.sessionId) }
        }
        let page = BoardPage(history: asked(history), live: live.map(asked), now: now,
                             calendar: calendar)
        var out: [String: RowTicketProgress] = [:]
        for id in sessionIds {
            guard let line = page.panelLine(sessionId: id) else { continue }
            out[id] = RowTicketProgress(done: line.completed, total: line.total,
                                        running: line.running)
        }
        return out
    }
}

extension PinnedRow.State {
    /// 認得到那個 session，按釘選列才有地方可去。
    public var canJump: Bool { self != .closed && self != .unknown }
}
