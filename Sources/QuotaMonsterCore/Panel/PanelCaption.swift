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

    /// 回覆要你決定而分在「等你」區（等權限、問問題的另有自己的字）。列上的點與徽章都問這一支。
    public static func awaitsDecision(_ row: PanelRowSummary) -> Bool {
        !row.needsHuman && PanelSections.section(of: row) == .needsYou
    }

    /// 可以看的精簡列：「需要你看」後面的字。nil ＝ 那一列沒寫（只是剛做完）。
    public static func lookNote(headline: TurnHeadline?, status: SessionRowStatus) -> String? {
        let shown = TurnHeadline.shown(headline, status: status)
        return shown?.kind == .look ? shown?.text : nil
    }

    /// 工單進度那一行。沒有在跑的、或不知道有幾張在跑，就只寫前半（工單頁也是 0 就不寫）。
    public static func tickets(_ progress: RowTicketProgress) -> String {
        let done = "工單 \(progress.done)／\(progress.total)"
        guard let running = progress.running, running > 0 else { return done }
        return "\(done) · \(running) 張在跑"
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

/// 簡易版面的兩行。0 的不寫。
extension PanelCaption {
    /// 第一行。`waiting` 單獨給（畫面上是橘色），兩段都有時分隔號在 `rest` 前面。
    /// 兩段都空 ＝ 整行不畫。
    public static func simpleNow(_ sections: PanelSections) -> (waiting: String, rest: String) {
        let waiting = sections.waitingCount > 0 ? "\(sections.waitingCount) \(needsYou)" : ""
        let others = [(sections.runningCount, "執行"), (sections.lookCount, look)]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        let rest = waiting.isEmpty || others.isEmpty ? others : " · \(others)"
        return (waiting, rest)
    }

    /// 第二行。`likely` 是 `agents` 裡推定的那幾個 —— 推定的不可以寫得像確定的。
    public static func simpleTotals(_ sections: PanelSections, agents: Int,
                                    likely: Int) -> String {
        let total = sections.waitingCount + sections.lookCount
            + sections.runningCount + sections.idleCount
        var parts = ["\(total) 個 session"]
        if sections.idleCount > 0 { parts.append("\(sections.idleCount) \(idle)") }
        if agents > 0 {
            let guessed = likely > 0 ? "（其中 \(likely) 個推定）" : ""
            parts.append("\(agents) 個 agent 在跑\(guessed)")
        }
        return parts.joined(separator: " · ")
    }
}

/// 釘選區的字。「不知道」（讀不到）跟「已關閉」「閒置」是不同的事，各寫各的。
extension PanelCaption {
    public static let pinned = "釘選"

    public static func pinCount(_ count: Int) -> String { "\(count) / \(PinBoard.limit)" }

    /// 收掉的那幾個。nil ＝ 全部露出來了。
    public static func morePins(_ hidden: Int, waiting: Int) -> String? {
        guard hidden > 0 else { return nil }
        let urgent = waiting > 0 ? "（其中 \(waiting) 個\(needsYou)）" : ""
        return "還有 \(hidden) 個釘選\(urgent)"
    }

    /// 區標旁「另有 N 個在釘選區」。`PanelSections` 的計數含釘選的、區裡的列不含，差額就是。
    public static func alsoPinned(_ section: PanelSections.Section,
                                  in sections: PanelSections) -> String? {
        let count = switch section {
        case .needsYou: sections.waitingCount - sections.needsYou.count
        case .look:     sections.lookCount - sections.look.count
        case .running:  sections.runningCount - sections.running.count
        case .idle:     sections.idleCount - sections.idle.count
        }
        return count > 0 ? "另有 \(count) 個在\(pinned)區" : nil
    }

    public static func pinState(_ state: PinnedRow.State) -> String {
        switch state {
        case .running: running
        case .waiting: needsYou
        case .done:    "做完了"
        case .idle:    idle
        case .closed:  "已關閉"
        case .unknown: "不知道"
        }
    }

    /// 第二行最前面那句話。nil ＝ 沒有話可說。
    public static func pinSentence(_ state: PinnedRow.State) -> String? {
        switch state {
        case .running, .idle:         nil
        case .done(let note):         note
        case .waiting(.permission):   "等你批准工具呼叫"
        case .waiting(.input):        "在問你問題"
        case .waiting(.decision(let text)):
            text.isEmpty ? "需要你決定" : "決定：\(text)"
        case .closed:                 "位置保留中，按圖釘取消"
        case .unknown:                "讀不到 session 清單"
        }
    }

    /// 「多久」。做完了與閒置數的是停下來多久；執行中與等你數的是開了多久（同一般列）。
    /// nil ＝ 不寫：已關閉、不知道，或沒有那個時間。
    public static func pinAge(_ state: PinnedRow.State, startedAt: Date?,
                              idleSeconds: TimeInterval?, now: Date) -> String? {
        switch state {
        case .running, .waiting:
            return startedAt.map { SessionElapsed.label(startedAt: $0, now: now) }
        case .done:
            guard let idleSeconds else { return nil }
            return idleSeconds < 90 ? "剛剛" : "\(idleAge(idleSeconds))前"
        case .idle:
            return idleSeconds.map { idleAge($0) }
        case .closed, .unknown:
            return nil
        }
    }

    public static func pinTickets(_ progress: RowTicketProgress) -> String {
        "工單 \(progress.done)／\(progress.total)"
    }

    /// 0 的那一半不寫；兩半都是 0 或不知道就整段不寫。
    public static func pinAgents(_ agents: PinnedRow.Agents?) -> String? {
        guard let agents else { return nil }
        let parts = [agents.running > 0 ? "\(agents.running) 跑" : nil,
                     agents.done > 0 ? "\(agents.done) 完" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : "agent " + parts.joined(separator: " ")
    }

    /// 可以看的精簡列：有那句話、又掛電腦標時不畫來源標，寬度讓給標題。
    public static func compactShowsOrigin(note: String?, machine: String?) -> Bool {
        note == nil || machine == nil
    }
}

/// 列上的兩種按鈕。`help` 與 VoiceOver 念同一句。
extension PanelCaption {
    public static let setAside = "先放著"

    public static func pinAction(_ title: String, pinned: Bool) -> String {
        "\(pinned ? "取消釘選" : "釘選")\(title)"
    }

    public static func setAsideAction(_ title: String) -> String { "\(setAside)\(title)" }
}

extension PanelCaption {
    /// 清單整塊是空的時候寫的字。有釘選就不寫：釘選區本身就是內容。
    public static func noSessions(rows: Int, pins: Int) -> String? {
        rows == 0 && pins == 0 ? "目前沒有執行中的 Claude Code session" : nil
    }
}
