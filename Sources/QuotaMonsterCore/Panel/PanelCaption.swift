import Foundation

/// 分區清單上的字。畫法在 App 層，「寫什麼」在這裡。
public enum PanelCaption {

    public static let needsYou = "等你"
    public static let look = "可以看"
    public static let running = "執行中"
    public static let idle = "閒置"
    /// 在等你的列，header 右側取代 IDLE 的那三個字。
    public static let waitingBadge = "等你回覆"

    /// 名稱底下那一行。nil ＝ 不畫。
    ///
    /// - 在等你（等權限、被問問題）：說在等什麼、有幾隻 agent 跟著停住。**不看 headline** ——
    ///   那是上一句回覆，現在卡住它的是眼前這個。
    /// - 其他：headline 要你決定／要你看就照寫。寫不寫問 `TurnHeadline.shown`
    ///   （與 `PanelSections` 同一支）。
    public static func needLine(session: LiveSession, finish: SessionFinish?,
                                headline: TurnHeadline?, stalledAgents: Int) -> String? {
        if session.needsHuman {
            let what = session.waitingFor == .permissionPrompt
                ? "PERMISSION · 等待你批准一個工具呼叫"
                : "INPUT · 它在問你問題"
            // 說出後果，不只說出存在。
            return stalledAgents > 0 ? "\(what) · \(stalledAgents) 個 agent 跟著停住" : what
        }
        let shown = TurnHeadline.shown(headline,
                                       status: SessionRowStatus(session: session, finish: finish))
        return switch shown?.kind {
        case .decide?: "需要你決定：\(shown!.text)"
        case .look?:   "需要你看：\(shown!.text)"
        default:       nil
        }
    }

    /// 清單區標右側那一行。各區的數字含釘選的列。
    public static func totals(_ sections: PanelSections) -> String {
        "\(sections.waitingCount) \(needsYou) · \(sections.runningCount) 執行 · "
            + "\(sections.lookCount) \(look) · \(sections.idleCount) \(idle)"
    }

    /// 清單底下那一行。nil ＝ 沒有東西在下面。
    public static func moreBelow(_ hidden: Int) -> String? {
        hidden > 0 ? "還有 \(hidden) 個在下面 ▾" : nil
    }

    /// 「等你」區標旁的小字。nil ＝ 不畫。
    ///
    /// 表頭與總計行的數字（`current`）不凍結；區裡有哪幾列（`shown`）在面板開著時不動。
    /// 現在等你、但「等你」區與釘選區都看不到的那幾列用這幾個字說明。
    /// ⚠️ 比的是 id，不是兩邊的數量 —— 一進一出的時候數量相同。
    public static func newlyAppeared(current: PanelSections, shown: PanelSections) -> String? {
        let listed = Set((shown.needsYou + shown.pinned).map(\.id))
        let missing = current.waiting.count { !listed.contains($0.id) }
        return missing > 0 ? "＋\(missing) 個剛出現" : nil
    }

    /// header 右側的徽章字。nil ＝ 沒有徽章（剛完成的那一格畫勾）。
    ///
    /// 在等你的列，註冊表那一格是 IDLE（`SessionRowStatus`）—— 那是錯的字。
    public static func badge(_ status: SessionRowStatus, needsHuman: Bool) -> String? {
        status.badge.map { needsHuman ? waitingBadge : $0 }
    }

    /// 可以看的精簡列：「需要你看」後面的字。nil ＝ 那一列沒寫（只是剛做完）。
    public static func lookNote(headline: TurnHeadline?, status: SessionRowStatus) -> String? {
        let shown = TurnHeadline.shown(headline, status: status)
        return shown?.kind == .look ? shown?.text : nil
    }

    /// 工單進度那一行。在跑幾張不知道就只寫前半。
    public static func tickets(_ progress: RowTicketProgress) -> String {
        let done = "工單 \(progress.done)／\(progress.total)"
        return progress.running.map { "\(done) · \($0) 張在跑" } ?? done
    }

    /// 「可以看・閒置」那一行與執行中那一行的展開字樣。
    public static func expandToggle(_ expanded: Bool) -> String {
        expanded ? "收合 ▾" : "展開 ▸"
    }

    /// 閒置那一半的括號。沒有超過門檻的就整句不寫；不知道閒置多久的不算在內。
    public static func stale(_ summary: PanelSections.IdleSummary) -> String? {
        guard summary.stale > 0 else { return nil }
        let days = Int(PanelSections.staleAfter / 86_400)
        return "（其中 \(summary.stale) 個超過 \(days) 天）"
    }

    /// 精簡列右側的「閒置多久」。不知道 → 「—」，不是 0。
    public static func idleAge(_ seconds: TimeInterval?) -> String {
        // ⚠️ `isFinite` 要先問：`max(0, .nan)` 回 0，會把不知道畫成「不到 1 分」。
        guard let seconds, seconds.isFinite,
              let s = Int(exactly: max(0, seconds).rounded(.towardZero))
        else { return "—" }
        return s < 60 ? "不到 1 分" : s < 3600 ? "\(s / 60) 分"
            : s < 86_400 ? "\(s / 3600) 小時" : "\(s / 86_400) 天"
    }

    /// 閒置了幾秒。nil ＝ 不知道。
    ///
    /// 有完成標記就從講完那一刻算；沒有的話，只有註冊表說 idle 的那一格才知道
    /// （`statusUpdatedAt`＝變成 idle 的時刻）。在跑或在等你的不是閒置。
    public static func idleSeconds(session: LiveSession, finish: SessionFinish?,
                                   now: Date) -> TimeInterval? {
        let since: Date?
        if let finish {
            since = finish.finishedAt
        } else if session.needsHuman || session.isWorking {
            since = nil
        } else {
            since = session.session.statusUpdatedAt
        }
        return since.map { max(0, now.timeIntervalSince($0)) }
    }
}

extension ContextGauge {
    /// ctx 那一行百分比右邊的三格。空字串 ＝ 那一格留空白（版面照佔）。
    public struct PanelCells: Equatable, Sendable {
        public let tokens: String
        public let separator: String
        public let window: String
    }

    /// 例如「36 萬」「/」「40 萬」。不知道的那一邊留空白 —— 有的那一格不換位置，
    /// 上下列才對得齊。兩邊都有才畫斜線。
    public var panelCells: PanelCells {
        PanelCells(tokens: tokenLabel ?? "",
                   separator: tokenLabel != nil && windowLabel != nil ? "/" : "",
                   window: windowLabel ?? "")
    }
}

extension PanelCaption {
    /// 簡易版面的 session 那一行。
    public static func simpleLine(_ sections: PanelSections) -> String {
        let total = sections.waitingCount + sections.lookCount
            + sections.runningCount + sections.idleCount
        let line = "\(total) 個 session · \(sections.runningCount) 執行 · "
            + "\(sections.idleCount) \(idle) · \(sections.waitingCount) \(needsYou)"
        return sections.lookCount > 0 ? "\(line) · \(sections.lookCount) \(look)" : line
    }
}
