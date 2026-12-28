import Foundation
import QuotaMonsterCore

/// `--render-panel --demo-sections <情境>` 的合成資料。
///
/// ⚠️ 只有**資料**是編的：分區照走 `PanelSections`、畫面照走出貨的那幾個 view。
/// 名稱、專案、headline、來源、ctx 全部是編的，不是任何一個真的 session。
/// 額度區仍然是這台機器當下的讀數。
enum DemoSections {

    static let states = ["mixed", "expanded", "calm", "crowded", "finished",
                         "arrived", "arrived-empty", "look", "running",
                         "pinned", "pinned-five", "pinned-tall", "pinned-idle"]

    /// 那個情境打開時展開哪一區。
    static func expansion(_ state: String) -> PanelListLayout.Expansion {
        switch state {
        case "expanded": .idle
        case "look":     .look
        case "running":  .running
        default:         .nothing
        }
    }

    /// 面板打開那一刻看到的列。nil ＝ 這個情境不模擬凍結。
    ///
    /// `arrived`／`arrived-empty` 先用 `calm` 打開、再換成現在的列，
    /// 才畫得出「＋N 個剛出現」（「需要你」區有列、與整區是空的兩種版位）。
    static func openedWith(_ state: String, now: Date) -> [SessionListItem]? {
        state.hasPrefix("arrived") ? items("calm", now: now) : nil
    }

    static func items(_ state: String, now: Date) -> [SessionListItem]? {
        var serial = 0

        func item(_ title: String, _ project: String, _ status: SessionStatus,
                  headline: TurnHeadline? = nil, origin: SessionOrigin = .unknown,
                  ctx: (percent: Int, tokens: Int)? = nil, agents: [String] = [],
                  done: Int = 0,
                  idle: TimeInterval? = nil, finished: TimeInterval? = nil,
                  tickets: RowTicketProgress? = nil) -> SessionListItem {
            serial += 1
            let id = "demo-\(serial)"
            let session = LiveSession(session: ClaudeSession(
                pid: Int32(80_000 + serial), sessionId: id, cwd: "/demo/\(project)",
                startedAt: now.addingTimeInterval(-TimeInterval(serial) * 700), status: status))
            func agent(_ i: Int, _ what: String, _ state: AgentRunState) -> AgentNode {
                AgentNode(meta: AgentMeta(agentId: "\(id)-\(i)", agentType: "general-purpose",
                                          description: what, spawnDepth: 1),
                          runState: state)
            }
            let nodes = agents.enumerated().map { agent($0.offset, $0.element, .running) }
                + (0..<done).map { agent(agents.count + $0, "示範：做完的子工作", .finished) }
            let tree = nodes.isEmpty ? nil : AgentTree(sessionId: id, agents: nodes, workflows: [])
            return SessionListItem(
                session: session, title: title, tree: tree,
                context: ctx.map {
                    StatusLinePayload(sessionId: id, capturedAt: now,
                                      numbersAnchoredAt: nil, fiveHourDropped: false,
                                      contextUsedPercent: $0.percent,
                                      totalInputTokens: $0.tokens)
                },
                finish: finished.map {
                    SessionFinish(sessionId: id, finishedAt: now.addingTimeInterval(-$0),
                                  ranFor: 312)
                },
                headline: headline, origin: origin, idleSeconds: idle, tickets: tickets)
        }

        func decide(_ t: String) -> TurnHeadline { TurnHeadline(kind: .decide, text: t) }
        func look(_ t: String) -> TurnHeadline { TurnHeadline(kind: .look, text: t) }
        let day: TimeInterval = 86_400

        switch state {
        case "arrived-empty":
            return [item("示範：登入流程", "demo-auth", .waiting(.inputNeeded), origin: .rex,
                         ctx: (34, 136_000))]
        case "mixed", "expanded", "arrived", "look":
            return [
                item("示範：付款頁重構", "demo-shop", .idle,
                     headline: decide("付款頁要先重構還是先補測試？我建議先把金額計算的測試補齊再動版面"),
                     origin: .rex, ctx: (46, 184_000), idle: 240),
                item("示範：匯出報表", "demo-report", .waiting(.permissionPrompt),
                     origin: .herdr, ctx: (62, 248_000),
                     agents: ["示範：整理欄位對照", "示範：比對舊版輸出"]),
                item("示範：登入流程", "demo-auth", .busy, origin: .rex, ctx: (90, 360_000),
                     agents: ["示範：掃過期權杖路徑"], done: 4,
                     tickets: RowTicketProgress(done: 9, total: 10, running: 2)),
                item("示範：資料清理腳本", "demo-etl", .busy, origin: .herdr, ctx: (5, 21_000),
                     tickets: RowTicketProgress(done: 3, total: 7, running: nil)),
                item("示範：文件翻譯", "demo-docs", .busy, origin: .desktopApp,
                     ctx: (12, 121_000)),
                item("示範：首頁動畫", "demo-web", .idle, headline: TurnHeadline(kind: .noNeed,
                     text: "已收尾"), origin: .rex, idle: 90),
                item("示範：API 速率限制", "demo-api", .idle, origin: .desktopApp,
                     idle: 2 * 3600),
                item("示範：搜尋排序", "demo-search", .idle, origin: .herdr, idle: 9 * 3600),
                item("示範：通知設定頁", "demo-app", .idle, idle: 2 * day),
                item("示範：舊版匯入器", "demo-import", .idle, origin: .rex, idle: 4 * day),
                item("示範：效能基準", "demo-bench", .idle, idle: 6 * day),
                item("示範：一次性資料搬移，名稱故意寫得很長看它怎麼被截", "demo-migration-archive",
                     .idle, origin: .herdr, idle: 12 * day),
                // 可以看：有寫「需要你看」的兩列，與只是剛做完、沒寫字的一列。
                item("示範：版面草稿", "demo-layout", .idle,
                     headline: look("三個版面草稿放在桌面，請看版面與用詞"), origin: .rex, idle: 720),
                item("示範：週末資料整理，名稱故意寫得很長看後面那句還在不在", "demo-weekend", .idle,
                     headline: look("清理後的欄位對照表"), origin: .herdr, idle: 3600),
                item("示範：文件目錄重排", "demo-toc", .idle, idle: 7200, finished: 7200),
                item("示範：不知道閒置多久", "demo-misc", .idle, origin: .desktopApp),
            ]
        case "calm":
            return [item("示範：登入流程", "demo-auth", .busy, origin: .rex,
                         ctx: (34, 136_000))]
        case "pinned":
            return items("mixed", now: now)
        case "pinned-idle":
            // 閒置那一列在清單上；「不知道」與「已關閉」不在，見 `pins`。
            return [item("示範：登入流程", "demo-auth", .busy, origin: .rex, ctx: (90, 360_000)),
                    item(idleTitle, "demo-backup", .idle, ctx: (33, 132_000), idle: 5400)]
        case "crowded", "running", "pinned-five", "pinned-tall":
            var out: [SessionListItem] = []
            let origins: [SessionOrigin] = [.rex, .herdr, .desktopApp, .terminal]
            // 九個裡三個是可以看，其餘六個在等你。
            for i in 1...9 {
                let headline: TurnHeadline? = i % 3 == 1
                    ? decide("第 \(i) 件事要不要現在做，還是排到下一輪一起處理？")
                    : i % 3 == 2 ? look("第 \(i) 份草稿放在桌面，請看版面與用詞") : nil
                let kind = i % 3 == 2 ? "可以看" : "等你"
                out.append(item("示範：\(kind)的工作 \(i)", "demo-need-\(i)",
                                headline == nil ? .waiting(.inputNeeded) : .idle,
                                headline: headline, origin: origins[i % 4],
                                ctx: (30 + i * 9, (30 + i * 9) * 4_000),
                                agents: i == 3 ? ["示範：等回覆時停住的子工作"] : [], idle: 300))
            }
            for i in 1...12 {
                out.append(item("示範：執行中的工作 \(i)", "demo-run-\(i)", .busy,
                                origin: origins[i % 4], ctx: (i * 8, i * 32_000),
                                agents: i % 4 == 1 ? ["示範：子工作 A", "示範：子工作 B"] : [],
                                tickets: i == 2 ? RowTicketProgress(done: 4, total: 12, running: 3)
                                                : nil))
            }
            for i in 1...30 {
                out.append(item("示範：閒置的工作 \(i)", "demo-idle-\(i)", .idle,
                                origin: origins[i % 4],
                                idle: i % 10 == 0 ? nil : TimeInterval(i) * 0.4 * day))
            }
            guard state.hasPrefix("pinned") else { return out }
            // 釘選用的四列（第五個是已關閉的，不在清單上，見 `pins`）。
            out += [
                item(pinnedTitles[0], "demo-main", .busy, ctx: (90, 360_000),
                     agents: ["示範：子工作 A", "示範：子工作 B", "示範：子工作 C"], done: 12,
                     tickets: RowTicketProgress(done: 9, total: 10, running: 3)),
                item(pinnedTitles[1], "demo-report", .waiting(.permissionPrompt),
                     ctx: (62, 248_000), agents: ["示範：比對舊版輸出", "示範：整理欄位"], done: 1,
                     tickets: RowTicketProgress(done: 4, total: 12, running: nil)),
                item(pinnedTitles[2], "demo-auth", .idle, ctx: (71, 284_000), done: 6,
                     idle: 240, finished: 240),
                item(pinnedTitles[4], "demo-api", .idle,
                     headline: decide("超過上限要排隊還是直接拒絕？"), ctx: (27, 108_000),
                     done: 3, idle: 1320, tickets: RowTicketProgress(done: 2, total: 5,
                                                                    running: nil)),
            ]
            if state == "pinned-tall" {
                out.insert(item("示範：派了二十個 agent 的那一張", "demo-fanout",
                                .waiting(.inputNeeded), ctx: (55, 220_000),
                                agents: (1...20).map { "示範：子工作 \($0)" }), at: 0)
            }
            return out
        case "finished":
            // 剛完成的故意排在輸入最前面：畫面上它們要落在等權限那一列之後。
            var out = [
                item("示範：首頁動畫", "demo-web", .idle, origin: .rex, ctx: (38, 152_000),
                     idle: 40, finished: 40),
                item("示範：文件翻譯", "demo-docs", .idle, origin: .desktopApp,
                     ctx: (55, 220_000), idle: 420, finished: 420),
                item("示範：匯出報表", "demo-report", .waiting(.permissionPrompt),
                     origin: .herdr, ctx: (62, 248_000)),
                item("示範：登入流程", "demo-auth", .busy, origin: .rex, ctx: (90, 360_000),
                     agents: ["示範：掃過期權杖路徑"]),
                item("示範：資料清理腳本", "demo-etl", .busy, origin: .herdr, ctx: (5, 21_000)),
            ]
            let ages: [TimeInterval] = [2 * 3600, 9 * 3600, 2 * day, 4 * day, 12 * day]
            for (i, age) in ages.enumerated() {
                out.append(item("示範：閒置的工作 \(i + 1)", "demo-idle-\(i + 1)", .idle,
                                idle: age))
            }
            return out
        default:
            return nil
        }
    }
}

extension DemoSections {
    /// 最擠那組釘的五個，照釘的先後。第四個不在清單上（已關閉）。
    static let pinnedTitles = [
        "示範：商店後台整個改版與所有子畫面的派工主線", "示範：報表匯出與排程寄送的主線，名稱很長",
        "示範：登入流程重寫", "示範：舊版主線（搬移）", "示範：API 速率限制",
    ]

    static let idleTitle = "示範：週末備份整理"
    /// 這一個當作「讀不到」（真的接上之後是整份清單讀不到）。
    static let unreadableTitle = "示範：夜間批次的主線"

    /// 那個情境釘了哪幾個。沒有釘選的情境是空的。
    static func pins(_ state: String, now: Date) -> PinBoard {
        let titles = switch state {
        case "pinned": ["示範：登入流程", "示範：匯出報表", "示範：版面草稿"]
        case "pinned-five", "pinned-tall": pinnedTitles
        case "pinned-idle": [idleTitle, unreadableTitle, pinnedTitles[3]]
        default: [String]()
        }
        let listed = items(state, now: now) ?? []
        var board = PinBoard()
        for (index, title) in titles.enumerated() {
            let pinned = listed.first { $0.title == title }
                .map { PinnedSession($0.session, title: title, configDir: nil) }
                ?? PinnedSession(sessionId: "demo-gone-\(index)",
                                 process: ProcessIdentity(pid: Int32(79_999 - index),
                                                          startedAt: now),
                                 configDir: nil, title: title, project: "demo-old")
            _ = board.pin(pinned)
        }
        return board
    }
}

extension PanelListState {
    /// `--demo-sections` 的釘選。渲染指令與測試走同一支。
    func showDemoPins(_ state: String, now: Date) {
        pins = DemoSections.pins(state, now: now)
        unreadablePins = Set(pins.pins.filter { $0.title == DemoSections.unreadableTitle }
            .map(\.sessionId))
    }
}
