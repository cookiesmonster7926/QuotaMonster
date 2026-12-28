import Foundation

/// 選單列圖示的 tooltip。
///
/// 三個數字的定義不一樣，字也分開寫：
/// - 「N 個 session 在等你」＝`GlyphState.blockedSessions`，註冊表的等待（等權限、被問問題）。
///   圖示的警示只看這一個。
/// - 「N 個回覆在等你決定」＝「等你」裡不是註冊表等待的列（回覆第一行寫「需要你決定」）。
/// - 「N 個可以看」＝「可以看」那一區。
/// 後兩個只出現在這裡與面板，不點亮圖示。
public enum GlyphTooltip {

    public struct Replies: Equatable, Sendable {
        public let decide: Int
        public let look: Int
        public init(decide: Int, look: Int) {
            self.decide = decide
            self.look = look
        }
    }

    /// 哪一列算哪一種問 `PanelSections` —— 與面板分區同一支。釘選的照算、先放著的不算。
    public static func replies(_ rows: [PanelRowSummary]) -> Replies {
        let sections = PanelSections(rows)
        return Replies(decide: sections.waiting.count { !$0.needsHuman },
                       look: sections.lookCount)
    }

    public static func text(_ state: GlyphState, replies: Replies) -> String {
        var parts: [String] = []
        if let f = state.fiveHourRemaining { parts.append("5 小時剩 \(Int(f * 100))%") }
        if let d = state.sevenDayRemaining { parts.append("7 天剩 \(Int(d * 100))%") }
        parts.append("\(state.runningAgents) 隻 agent 在跑")
        if state.blockedSessions > 0 { parts.append("⚠︎ \(state.blockedSessions) 個 session 在等你") }
        if replies.decide > 0 { parts.append("\(replies.decide) 個回覆在等你決定") }
        if replies.look > 0 { parts.append("\(replies.look) 個可以看") }
        if state.freshness == .expired { parts.append("（讀數已過期）") }
        return parts.joined(separator: " · ")
    }
}
