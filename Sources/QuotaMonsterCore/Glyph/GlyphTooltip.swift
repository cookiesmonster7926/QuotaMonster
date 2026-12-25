import Foundation

/// 選單列圖示的 tooltip。
///
/// 兩個數字的定義不一樣，字也分開寫：
/// - 「N 個 session 在等你」＝`GlyphState.blockedSessions`，註冊表的等待（等權限、被問問題）。
///   圖示的警示只看這一個。
/// - 「N 個回覆在等你看」＝回覆第一行要你決定／要你看、而註冊表不在等待的列。只出現在這裡
///   與面板，不點亮圖示。
public enum GlyphTooltip {

    /// 回覆第一行要你決定／要你看、而且不是註冊表等待中的列數。
    /// 哪一句算數問 `TurnHeadline.shown` —— 與面板分區同一支。
    public static func repliesToRead(_ rows: [PanelRowSummary]) -> Int {
        rows.count { row in
            guard !row.needsHuman else { return false }
            switch TurnHeadline.shown(row.headline, status: row.status)?.kind {
            case .decide?, .look?: return true
            default:               return false
            }
        }
    }

    public static func text(_ state: GlyphState, repliesToRead: Int) -> String {
        var parts: [String] = []
        if let f = state.fiveHourRemaining { parts.append("5 小時剩 \(Int(f * 100))%") }
        if let d = state.sevenDayRemaining { parts.append("7 天剩 \(Int(d * 100))%") }
        parts.append("\(state.runningAgents) 隻 agent 在跑")
        if state.blockedSessions > 0 { parts.append("⚠︎ \(state.blockedSessions) 個 session 在等你") }
        if repliesToRead > 0 { parts.append("\(repliesToRead) 個回覆在等你看") }
        if state.freshness == .expired { parts.append("（讀數已過期）") }
        return parts.joined(separator: " · ")
    }
}
