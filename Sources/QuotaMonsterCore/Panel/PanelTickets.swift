import Foundation

/// 面板列上的工單進度。
public enum PanelTickets {

    /// 要多新、算哪幾張照工單頁（`BoardPage.panelLine`）。
    ///
    /// 只看 `live`（`BoardHistory.sync` 回傳的那一份，已經併過存下的紀錄）：
    /// 面板開著時不必把整份歷史載進來。
    ///
    /// - Returns: 看板上有工單的那幾個；其餘不在裡面。
    public static func progress(live: [BoardSession]?, sessionIds: Set<String>, now: Date,
                                calendar: Calendar) -> [String: RowTicketProgress] {
        let asked = live.map { $0.filter { sessionIds.contains($0.sessionId) } }
        let page = BoardPage(history: [], live: asked, now: now, calendar: calendar)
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
