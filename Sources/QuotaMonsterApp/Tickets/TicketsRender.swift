import AppKit
import Foundation
import QuotaMonsterCore

/// `--render-tickets <png>`：用合成資料把工單頁離屏畫成 2x 的圖（深色）。
///
/// `--scenario ten|few|batches|unknown|many|noboard|none|loading`（預設 ten）、
/// `--size <寬>x<高>`（預設是視窗的預設尺寸）。畫的是出貨用的同一個 `TicketsPageView`。
@MainActor
enum TicketsRender {

    static func run(path: String) {
        let arguments = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let j = arguments.firstIndex(of: flag) else { return nil }
            return arguments.count > j + 1 ? arguments[j + 1] : ""
        }
        let name = value(after: "--scenario") ?? "ten"
        guard let demo = TicketsDemo.scenario(name) else {
            print("--scenario 認得的情境：\(TicketsDemo.names.joined(separator: "|"))")
            exit(2)
        }
        var size = MainWindow.size
        if let text = value(after: "--size") {
            let parts = text.split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { print("--size 要寫成 寬x高"); exit(2) }
            size = NSSize(width: parts[0], height: parts[1])
        }
        let view = TicketsPageView(page: demo.page, state: demo.state, unit: .standard,
                                   initialSelection: demo.selected)
        guard RenderPreferences.snapshot(view, size: size, dark: true, path: path) != nil else {
            exit(1)
        }
        print("工單頁（\(name)，合成資料）已渲染 → \(path)  (\(Int(size.width))×\(Int(size.height))pt)")
    }
}

/// 編出來的看板資料。跟真的看板檔走同一支解析（`BoardSession.parse`）。
enum TicketsDemo {

    struct Scenario {
        var page: BoardPage?
        var state: TicketsPageState
        var selected: String?
    }

    static let names = ["ten", "few", "batches", "unknown", "many", "noboard", "none", "loading"]

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? c.timeZone
        return c
    }()

    /// 固定的假「現在」，同一個情境每次畫出來都一樣。
    static let now: Date = calendar.date(from: DateComponents(
        year: 2001, month: 3, day: 15, hour: 15, minute: 40)) ?? Date(timeIntervalSince1970: 0)

    static func scenario(_ name: String) -> Scenario? {
        switch name {
        case "ten": ready([ten] + others, selected: "demo-ten")
        case "few": ready([ten, few] + others, selected: "demo-few")
        case "batches": ready([batches] + others, selected: "demo-batches")
        case "unknown": ready([unknown] + others, selected: "demo-unknown")
        case "many": ready([many, unnamedProject, stale] + others, selected: "demo-many")
        case "noboard": Scenario(page: nil, state: .noBoard)
        case "none": Scenario(page: page([]), state: .noTickets)
        case "loading": Scenario(page: nil, state: .loading)
        default: nil
        }
    }

    private static func ready(_ sessions: [Session], selected: String) -> Scenario {
        Scenario(page: page(sessions), state: .ready, selected: selected)
    }

    private static func page(_ sessions: [Session]) -> BoardPage {
        BoardPage(history: sessions.compactMap(\.parsed), live: sessions.filter(\.isLive)
            .compactMap(\.parsed), now: now, calendar: calendar, homeFolderName: "demo")
    }

    // ── 造資料 ─────────────────────────────────────────────────

    struct Ticket {
        var name: String
        /// 幾分鐘前開始。
        var ago: Double
        /// nil ＝ 沒有結束時間。
        var minutes: Double?
        var status = "completed"
        var model = "claude-sonnet-demo"
        var calls: Int? = 27
        var tokens: Int? = 137_000
    }

    struct Session {
        var id: String
        var project: String?
        var branch: String?
        var tickets: [Ticket]
        var isLive = true
        /// 看板檔幾秒前寫的。
        var age: Double = 5

        var parsed: BoardSession? {
            let nowMs = TicketsDemo.now.timeIntervalSince1970 * 1000
            let list: [[String: Any]] = tickets.enumerated().map { index, t in
                let start = nowMs - t.ago * 60_000
                var o: [String: Any] = [
                    "id": "\(id)-\(index)", "description": t.name, "type": "general-purpose",
                    "model": t.model, "status": t.status, "wroteFiles": false, "startTime": start,
                ]
                if let calls = t.calls { o["calls"] = calls }
                if let tokens = t.tokens { o["tokens"] = tokens }
                if let minutes = t.minutes { o["endTime"] = start + minutes * 60_000 }
                return o
            }
            var origin: [String: Any] = [:]
            if let project { origin["project"] = project }
            if let branch { origin["branch"] = branch }
            let object: [String: Any] = [
                "v": 1, "sessionId": id, "at": nowMs - age * 1000, "origin": origin,
                "limits": ["calls": 45, "tokens": 200_000], "tickets": list,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return BoardSession.parse(data, fileSessionId: id)
        }
    }

    private static let ten = Session(
        id: "demo-ten", project: "alpha-service", branch: "feat/sample-board", tickets: [
            Ticket(name: "甲 整理範例資料層", ago: 73, minutes: 13, calls: 52, tokens: 611_000),
            Ticket(name: "乙 匯入流程的樣本", ago: 72, minutes: 9, calls: 29, tokens: 437_000),
            Ticket(name: "丙 兩種版面樣稿", ago: 72, minutes: 7, calls: 33, tokens: 353_000),
            Ticket(name: "丁 登入紀錄歸類", ago: 62, minutes: 6, calls: 23, tokens: 79_000),
            Ticket(name: "戊 補上欄位標題與單位", ago: 58, minutes: 16, calls: 57, tokens: 505_000),
            Ticket(name: "己 排序規則", ago: 49, minutes: 11, calls: 31, tokens: 721_000),
            Ticket(name: "庚 接上範例資料", ago: 38, minutes: 19, calls: 103, tokens: 930_000),
            Ticket(name: "辛 清單版面調整", ago: 37, minutes: 24, calls: 46, tokens: 660_000),
            Ticket(name: "壬 清單修正", ago: 12, minutes: 8, calls: 41, tokens: 87_000),
            Ticket(name: "癸 接第二個來源", ago: 9, minutes: nil, status: "running",
                   calls: 74, tokens: 56_000),
        ])

    private static let few = Session(
        id: "demo-few", project: "demo", branch: nil, tickets: [
            Ticket(name: "查範例套件的說明", ago: 31, minutes: 2,
                   model: "claude-haiku-demo", calls: 7, tokens: 63_000),
            Ticket(name: "查指令列有哪些旗標", ago: 17, minutes: 1,
                   model: "claude-haiku-demo", calls: 5, tokens: 128_000),
            Ticket(name: "查設定檔讀取順序", ago: 8, minutes: 3,
                   model: "claude-haiku-demo", calls: 11, tokens: 22_000),
        ])

    private static let batches = Session(
        id: "demo-batches", project: "gamma-tools", branch: "feat/three-rounds", tickets: [
            Ticket(name: "第一輪：讀規格", ago: 2910, minutes: 12),
            Ticket(name: "第一輪：寫解析器", ago: 2895, minutes: 34, calls: 71),
            Ticket(name: "第一輪：補測試", ago: 2880, minutes: 22, status: "failed", calls: 14),
            Ticket(name: "第二輪：修邊界條件", ago: 1020, minutes: 26, model: "claude-opus-demo"),
            Ticket(name: "第二輪：重跑驗收", ago: 995, minutes: 0.4, calls: 3),
            Ticket(name: "第二輪：沒回來的那張", ago: 990, minutes: nil, status: "unknown",
                   calls: nil, tokens: nil),
            Ticket(name: "第三輪：整體審查", ago: 46, minutes: 18, model: "claude-opus-demo",
                   calls: 49, tokens: 1_284_000),
            Ticket(name: "第三輪：照審查修正", ago: 22, minutes: nil, status: "running",
                   calls: 19, tokens: 76_000),
        ])

    private static let unknown = Session(
        id: "demo-unknown", project: "delta-notes", branch: "main",
        tickets: (1...9).map(unknownTicket), isLive: false, age: 90_000)

    private static func unknownTicket(_ i: Int) -> Ticket {
        let ago: Double = 1700 - Double(i * i) * 2.5
        let calls: Int = i == 4 ? 88 : 11 + i
        let tokens: Int = 40_000 + i * 9_300
        return Ticket(name: "舊紀錄第 \(i) 張", ago: ago, minutes: nil, calls: calls, tokens: tokens)
    }

    private static let many = Session(
        id: "demo-many", project: "epsilon-very-long-project-name-for-layout-check",
        branch: "feat/an-unreasonably-long-branch-name-to-see-truncation", tickets: (0..<55).map(manyTicket))

    /// 一個值一行、寫明型別：較舊的編譯器推不動整串。
    private static func manyTicket(_ i: Int) -> Ticket {
        let batch: Int = i / 20
        let ago: Double = Double(2 - batch) * 1500 + Double(20 - i % 20) * 4 + 6
        let minutes: Double? = i % 11 == 5 ? nil : Double(3 + i % 7 * 3)
        let calls: Int = 8 + i * 13 % 90
        let tokens: Int? = i % 13 == 6 ? nil : 52_000 + i * 21_700
        let name: String = i % 9 == 3 ? "\(i + 1) 一個名字長到一定放不下、要從尾端省略的範例工單敘述"
            : "\(i + 1) 批次處理第 \(i + 1) 份樣本"
        return Ticket(name: name, ago: ago, minutes: minutes,
                      status: i % 17 == 8 ? "failed" : "completed",
                      model: i % 5 == 0 ? "claude-opus-demo" : "claude-sonnet-demo",
                      calls: calls, tokens: tokens)
    }

    /// 看板檔太久沒更新：「還在跑」不能信。
    private static let stale = Session(
        id: "demo-stale", project: "zeta-worker", branch: "fix/retry", tickets: [
            Ticket(name: "等回應的那張", ago: 200, minutes: nil, status: "running"),
        ], age: 3_000)

    private static let unnamedProject = Session(
        id: "demo-noname", project: nil, branch: nil, tickets: [
            Ticket(name: "沒有專案名的一張", ago: 300, minutes: 4),
        ])

    /// 左欄的其他列。
    private static let others: [Session] = [
        other("demo-o1", "demo", nil, done: 2, total: 2, over: 0, ago: 95),
        other("demo-o2", "beta-web", "main", done: 14, total: 17, over: 6, ago: 260),
        other("demo-o3", "alpha-service", "feat/sample-board", done: 31, total: 31, over: 12, ago: 1_130),
        other("demo-o4", "demo", nil, done: 1, total: 1, over: 0, ago: 1_500),
        other("demo-o5", "gamma-tools", "feat/importer", done: 8, total: 8, over: 3, ago: 4_400),
        other("demo-o6", "theta-ios", "main", done: 4, total: 6, over: 0, ago: 7_300),
        other("demo-o7", "kappa-bot", "main", done: 3, total: 3, over: 1, ago: 11_000),
        other("demo-o8", "demo", nil, done: 1, total: 2, over: 0, ago: 20_000),
        other("demo-o9", "lambda-docs", "docs/outline", done: 5, total: 5, over: 0, ago: 600_000),
    ]

    private static func other(_ id: String, _ project: String, _ branch: String?,
                              done: Int, total: Int, over: Int, ago: Double) -> Session {
        Session(id: id, project: project, branch: branch, tickets: (0..<total).map { i in
            Ticket(name: "範例工單 \(i + 1)", ago: ago + Double(total - i), minutes: 1,
                   status: i < done ? "completed" : "failed", calls: i < over ? 63 : 18)
        }, isLive: false, age: ago * 60)
    }
}
