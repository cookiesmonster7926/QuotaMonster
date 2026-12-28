import Testing
import Foundation
@testable import QuotaMonsterCore

private extension Array {
    /// 越界時讓那一條測試失敗，不要整個測試行程當掉。
    func item(_ i: Int) throws -> Element { try #require(indices.contains(i) ? self[i] : nil) }
}

/// 工單頁的測試資料全部是編的。時區固定 +8；`base` 是某一天的本地 00:00。
private enum P {
    typealias F = BoardFixture

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }()

    static let base: Date = calendar.date(from: DateComponents(year: 2031, month: 3, day: 10))!

    /// `base` 之後第幾分鐘。
    static func at(_ minute: Double) -> Date { base.addingTimeInterval(minute * 60) }
    static func ms(_ minute: Double) -> Double { at(minute).timeIntervalSince1970 * 1000 }

    static func ticket(_ id: String, _ from: Double, _ to: Double?,
                       _ overrides: [String: Any] = [:]) -> [String: Any] {
        var o: [String: Any] = ["startTime": ms(from)]
        if let to { o["endTime"] = ms(to) }
        for (k, v) in overrides { o[k] = v }
        return F.ticket(id, o)
    }

    static func session(_ id: String = F.id, at minute: Double, _ tickets: [[String: Any]],
                        project: Any = "alpha", branch: Any = "feat/demo") -> BoardSession {
        let data = F.file(id, at: ms(minute), tickets: tickets,
                          overrides: ["origin": ["project": project, "branch": branch]])
        return BoardSession.parse(data, fileSessionId: id)!
    }

    /// `live` 不給＝看板上看到的就是這些。
    static func page(_ sessions: [BoardSession], now minute: Double,
                     live: [BoardSession]?? = .none, home: String? = nil) -> BoardPage {
        BoardPage(history: sessions, live: live ?? sessions, now: at(minute),
                  calendar: calendar, homeFolderName: home)
    }

    static let plot = BoardPlot(width: 420, labelWidth: 34)

    static func detail(_ sessions: [BoardSession], now minute: Double) throws -> BoardDetail {
        try #require(page(sessions, now: minute)
            .detail(sessionId: sessions[0].sessionId, plot: plot))
    }

    /// 十張一批：00:13 起、每張 10 分鐘，最後一張 01:03 派、還在跑。七張超標。
    static var ten: [[String: Any]] {
        let starts: [Double] = [13, 13, 13, 23, 23, 33, 33, 43, 53, 63]
        let calls = [70, 30, 70, 30, 70, 30, 70, 70, 70, 70]
        return starts.indices.map { i in
            let running = i == starts.count - 1
            return ticket(String(format: "t%02d", i + 1), starts[i],
                          running ? nil : starts[i] + 10,
                          ["calls": calls[i], "tokens": i % 2 == 0 ? 100_000 : 200_000,
                           "model": "claude-sonnet-5-x",
                           "status": running ? "running" : "completed"])
        }
    }
}

@Suite("BoardPage")
struct BoardPageTests {

    typealias F = BoardFixture

    @Test("一批十張：頂上四格")
    func tiles() throws {
        let d = try P.detail([P.session(at: 73, P.ten)], now: 73)
        #expect(d.project == "alpha")
        #expect(d.branch == "feat/demo")
        #expect(d.completedText == "9 / 10 張完成")
        #expect(d.spanText == "60 分鐘")
        #expect(d.spanNote == "各張工時加起來 100 分鐘")
        #expect(d.overText == "7 張")
        #expect(d.overNote == "上限 60 次")
        #expect(d.tokens == 1_500_000)
        #expect(!d.tokensIsPartial)
    }

    @Test("一批十張：時間軸的位置、刻度、每列")
    func timeline() throws {
        let d = try P.detail([P.session(at: 73, P.ten)], now: 73)
        #expect(d.batches.count == 1)
        let b = try d.batches.item(0)
        #expect(b.rangeText == "00:13 – 01:13")
        #expect(b.dayText == nil)
        #expect(b.lengthText == "60 分鐘")
        #expect(b.lines.map(\.id) == ["t01", "t02", "t03", "t04", "t05",
                                      "t06", "t07", "t08", "t09", "t10"])
        // 5 分鐘 = 36.8 點 < 34+12；10 分鐘放得下。最右那條只畫格線
        #expect(b.ticks.map(\.label) == ["00:20", "00:30", "00:40", "00:50", "01:00", nil])
        #expect(abs(try b.ticks.item(0).position - 7.0 / 60) < 1e-9)
        #expect(abs(try b.ticks.item(5).position - 57.0 / 60) < 1e-9)

        let first = try b.lines.item(0)
        #expect(first.name == "工單 t01")
        #expect(first.state == .completedOverLimit)
        #expect(first.start == 0)
        #expect(abs(try #require(first.end) - 10.0 / 60) < 1e-9)
        #expect(first.model == "Sonnet")
        #expect(first.minutesText == "10 分")
        #expect(first.calls == 70)
        #expect(first.callsText == "70")
        #expect(first.isOverLimit)
        #expect(first.tokens == 100_000)

        let second = try b.lines.item(1)
        #expect(second.state == .completed)
        #expect(!second.isOverLimit)

        let running = try b.lines.item(9)
        #expect(running.state == .running)
        #expect(running.isOverLimit)
        #expect(running.end == 1)
        #expect(running.minutesText == "10 分")
    }

    @Test("超標只看呼叫數，不看 token；剛好等於上限不算")
    func overByCallsOnly() throws {
        let s = P.session(at: 20, [P.ticket("a", 0, 5, ["calls": 60, "tokens": 900_000])])
        let d = try P.detail([s], now: 20)
        #expect(d.overText == "0 張")
        #expect(try d.batches.item(0).lines.item(0).state == .completed)
        let t = P.session(at: 20, [P.ticket("a", 0, 5, ["calls": 61, "tokens": 1])])
        let e = try P.detail([t], now: 20)
        #expect(e.overText == "1 張")
        #expect(try e.batches.item(0).lines.item(0).state == .completedOverLimit)
    }

    @Test("失敗、不知道的狀態")
    func otherStates() throws {
        let s = P.session(at: 20, [
            P.ticket("a", 0, 5, ["status": "failed", "calls": 99]),
            P.ticket("b", 1, 5, ["status": "unknown"]),
        ])
        let d = try P.detail([s], now: 20)
        let lines = try d.batches.item(0).lines
        #expect(lines.map(\.state) == [.failed, .unknown])
        #expect(lines.map(\.isOverLimit) == [true, false])
    }

    @Test("三批：最新的在最上面，各有刻度；剛好 30 分鐘切開")
    func threeBatches() throws {
        let s = P.session(at: 200, [
            P.ticket("a", 0, 10), P.ticket("b", 39.5, 50),   // 空 29.5 分：同一批
            P.ticket("c", 80, 90),                           // 空 30 分：另一批
            P.ticket("d", 150, 152), P.ticket("e", 151, 160),
        ])
        let d = try P.detail([s], now: 200)
        #expect(d.batches.map { $0.lines.map(\.id) } == [["d", "e"], ["c"], ["a", "b"]])
        #expect(d.batches.map(\.lengthText) == ["10 分鐘", "10 分鐘", "50 分鐘"])
        #expect(d.batches.map(\.rangeText) == ["02:30 – 02:40", "01:20 – 01:30", "00:00 – 00:50"])
        // 從頭到尾與工時只算最新一批
        #expect(d.spanText == "10 分鐘")
        #expect(d.spanNote == "最新一批・各張工時加起來 11 分鐘")
        // 每批 0–1 各自算
        let middle = try d.batches.item(1).lines.item(0)
        #expect(middle.start == 0)
        #expect(middle.end == 1)
    }

    @Test("長的那張撐住整批：空檔看整批最晚的結束")
    func gapFromBatchEnd() throws {
        let s = P.session(at: 200, [
            P.ticket("long", 0, 100), P.ticket("short", 5, 6), P.ticket("later", 50, 60),
        ])
        #expect(try P.detail([s], now: 200).batches.count == 1)
    }

    @Test("跨午夜：時刻照本地、日期寫兩天")
    func acrossMidnight() throws {
        let s = P.session(at: 30, [P.ticket("a", -14, -13), P.ticket("b", 1, 2),
                                   P.ticket("c", 4, 5)])
        let d = try P.detail([s], now: 30)
        #expect(d.batches.count == 1)
        let b = try d.batches.item(0)
        #expect(b.rangeText == "23:46 – 00:05")
        #expect(b.dayText == "3/9 – 3/10")
        #expect(b.ticks.compactMap(\.label) == ["23:50", "23:55", "00:00"])
        // 00:05 那條在最右邊：只畫格線
        #expect(b.ticks.count == 4)
    }

    @Test("每張的起訖：還在跑與不知道結束只寫開始；不全在今天才帶日期")
    func lineTimes() throws {
        func texts(now: Double, _ tickets: [[String: Any]]) throws -> [String] {
            try P.detail([P.session(at: now, tickets)], now: now).batches.item(0).lines.map(\.timeText)
        }
        #expect(try texts(now: 70, [
            P.ticket("a", 13, 23), P.ticket("b", 24, 24.5), P.ticket("c", 25, nil),
            P.ticket("d", 30, nil, ["status": "running"]),
        ]) == ["00:13 – 00:23", "00:24", "00:25 開始", "00:30 開始"])
        #expect(try texts(now: 20, [
            P.ticket("a", -20, -10), P.ticket("b", -5, 10), P.ticket("c", 12, nil),
        ]) == ["3/9 23:40 – 23:50", "3/9 23:55 – 3/10 00:10", "3/10 00:12 開始"])
        #expect(try texts(now: 600, [P.ticket("a", -200, -190)]) == ["3/9 20:40 – 20:50"])
    }

    @Test("不是今天的批寫日期，跨年加年份")
    func otherDays() throws {
        let s = P.session(at: 0, [P.ticket("a", -2000, -1990)])
        #expect(try P.detail([s], now: 600).batches.item(0).dayText == "3/8")
        let year = 366.0 * 24 * 60
        #expect(try P.detail([s], now: year).batches.item(0).dayText == "2031/3/8")
    }

    @Test("全部不知道何時結束：只有起點、長度不知道")
    func allUnknownEnd() throws {
        let s = P.session(at: 50, [P.ticket("a", 0, nil), P.ticket("b", 10, nil)])
        let d = try P.detail([s], now: 500)
        #expect(d.spanText == "—")
        #expect(d.spanNote == "各張工時加起來 —")
        let b = try d.batches.item(0)
        #expect(b.lengthText == "—")
        #expect(b.lines.map(\.end) == [nil, nil])
        #expect(b.lines.map(\.start) == [0, 1])
        #expect(b.lines.map(\.minutesText) == ["—", "—"])
        #expect(d.completedText == "2 / 2 張完成")
    }

    @Test("有的不知道結束：長度與工時寫「至少」，不到一分鐘的下限寫「—」")
    func partialEnd() throws {
        let s = P.session(at: 50, [P.ticket("a", 0, 10), P.ticket("b", 5, nil)])
        let d = try P.detail([s], now: 50)
        #expect(d.spanText == "至少 10 分鐘")
        #expect(d.spanNote == "各張工時加起來至少 10 分鐘")

        let tiny = P.session(at: 50, [P.ticket("a", 0, 0.5), P.ticket("b", 0, nil)])
        let e = try P.detail([tiny], now: 50)
        #expect(e.spanText == "—")
        #expect(e.spanNote == "各張工時加起來 —")
    }

    @Test("不到一分鐘")
    func underAMinute() throws {
        let s = P.session(at: 5, [P.ticket("a", 0, 0.9)])
        let d = try P.detail([s], now: 5)
        #expect(d.spanText == "不到 1 分鐘")
        #expect(d.spanNote == "各張工時加起來不到 1 分鐘")
        let b = try d.batches.item(0)
        #expect(try b.lines.item(0).minutesText == "不到 1 分")
        #expect(b.rangeText == "00:00")
        #expect(abs(try #require(try b.lines.item(0).end) - 0.9) < 1e-9)
    }

    @Test("過期的檔裡 running 是不知道，只畫起點；剛好 2 分鐘還算在跑")
    func staleRunning() throws {
        let s = P.session(at: 10, [P.ticket("a", 0, nil, ["status": "running"])])
        let fresh = P.page([s], now: 12)
        #expect(try fresh.rows.item(0).isRunning)
        let drawn = try #require(fresh.detail(sessionId: F.id, plot: P.plot))
        #expect(try drawn.batches.item(0).lines.item(0).state == .running)

        let old = P.page([s], now: 12.5)
        #expect(try !old.rows.item(0).isRunning)
        let line = try #require(old.detail(sessionId: F.id, plot: P.plot))
            .batches.item(0).lines.item(0)
        #expect(line.state == .unknown)
        #expect(line.end == nil)
        #expect(line.minutesText == "—")
    }

    @Test("新不新鮮只看 sync 回傳的那一份：紀錄的 at 再新也不算")
    func freshnessFromLiveOnly() throws {
        let running = [P.ticket("a", 0, nil, ["status": "running"])]
        let record = P.session(at: 10, running)
        for live in [[BoardSession](), nil] as [[BoardSession]?] {
            let page = P.page([record], now: 10, live: .some(live))
            #expect(try !page.rows.item(0).isRunning)
            #expect(page.panelLine(sessionId: F.id) == nil)
        }
        // 反過來：紀錄的 at 很舊（內容沒變），看板上的心跳是新的
        let heartbeat = P.session(at: 100, running)
        let page = P.page([record], now: 100, live: .some([heartbeat]))
        #expect(try page.rows.item(0).isRunning)
        #expect(page.panelLine(sessionId: F.id)?.running == 1)
    }

    @Test("看板丟掉的舊工單還在紀錄裡：列得出來，但不能說還在跑")
    func droppedByBoard() throws {
        let record = P.session(at: 10, [P.ticket("old", 0, nil, ["status": "running"])])
        let live = P.session(at: 100, [P.ticket("new", 90, nil, ["status": "running"])])
        let d = try #require(P.page([record], now: 100, live: .some([live]))
            .detail(sessionId: F.id, plot: P.plot))
        #expect(d.batches.flatMap(\.lines).map(\.state) == [.running, .unknown])
        #expect(d.completedText == "0 / 2 張完成")
    }

    @Test("結束早於開始、開始或結束是壞數字")
    func badTimes() throws {
        var s = P.session(at: 20, [P.ticket("a", 10, nil), P.ticket("b", 11, nil),
                                   P.ticket("c", 12, nil)])
        s.tickets[0].endMs = P.ms(5)
        s.tickets[1].endMs = 1e300
        s.tickets[2].startMs = 1e300
        let d = try P.detail([s], now: 20)
        #expect(d.batches.count == 1)
        let b = try d.batches.item(0)
        #expect(b.lines.map(\.id) == ["a", "b"])
        #expect(b.lines.map(\.end) == [nil, nil])
        #expect(d.completedText == "3 / 3 張完成")
    }

    @Test("現在早於開始：停在起點")
    func nowBeforeStart() throws {
        let s = P.session(at: 0, [P.ticket("a", 10, nil, ["status": "running"])])
        let line = try P.detail([s], now: 1).batches.item(0).lines.item(0)
        #expect(line.start == 0)
        #expect(line.end == 0)
        #expect(line.minutesText == "不到 1 分")
    }

    @Test("呼叫、token、模型不知道")
    func unknownValues() throws {
        let s = P.session(at: 20, [
            P.ticket("a", 0, 1, ["calls": NSNull(), "tokens": NSNull(), "model": NSNull()]),
            P.ticket("b", 0, 1, ["tokens": 5000, "model": "mystery-1", "unnamed": true]),
        ])
        let d = try P.detail([s], now: 20)
        let a = try d.batches.item(0).lines.item(0)
        #expect(a.callsText == "—")
        #expect(a.calls == nil)
        #expect(a.tokens == nil)
        #expect(a.model == "—")
        let b = try d.batches.item(0).lines.item(1)
        #expect(b.model == "mystery-1")
        #expect(b.name == "（名字不明）")
        #expect(d.tokens == 5000)
        #expect(d.tokensIsPartial)

        let none = P.session(at: 20, [P.ticket("a", 0, 1, ["tokens": NSNull()])])
        let e = try P.detail([none], now: 20)
        #expect(e.tokens == nil)
        #expect(!e.tokensIsPartial)
    }

    @Test("模型短名")
    func modelNames() {
        let names = ["claude-opus-9", "sonnet", "claude-haiku-9", "Fable"]
        #expect(names.map(BoardStamp.modelName) == ["Opus", "Sonnet", "Haiku", "Fable"])
        #expect(BoardStamp.modelName("") == "—")
    }

    @Test("大到轉不成整數的上限不會當掉")
    func hugeLimit() throws {
        var s = P.session(at: 20, [P.ticket("a", 0, 1)])
        for limit in [1e12, 1e300] {
            s.callLimit = limit
            #expect(try P.detail([s], now: 20).overNote == "上限 —")
        }
    }

    @Test("沒有工單的 session 不列、沒有內容")
    func empty() {
        let s = P.session(at: 20, [])
        let page = P.page([s], now: 20)
        #expect(page.rows.isEmpty)
        #expect(page.detail(sessionId: F.id, plot: P.plot) == nil)
        #expect(page.panelLine(sessionId: F.id) == nil)
        #expect(P.page([], now: 0).rows.isEmpty)
        #expect(page.detail(sessionId: "nobody", plot: P.plot) == nil)
    }

    @Test("兩百張")
    func twoHundred() throws {
        let tickets = (0..<200).map { P.ticket("t\($0 + 1000)", Double($0), Double($0) + 2) }
        let d = try P.detail([P.session(at: 300, tickets)], now: 300)
        #expect(d.completedText == "200 / 200 張完成")
        #expect(d.batches.count == 1)
        let b = try d.batches.item(0)
        #expect(b.lines.count == 200)
        #expect(d.spanText == "201 分鐘")
        #expect(b.lines.allSatisfy { $0.start >= 0 && ($0.end ?? 2) <= 1 })
        // 201 分鐘放在 420 點上：30 分鐘一格
        #expect(b.ticks.count == 7)
    }

    @Test("左欄：還在跑的在最前，其餘照最後活動新到舊")
    func rows() throws {
        let ids = (1...4).map { "00000000-0000-4000-8000-00000000000\($0)" }
        let yesterday = P.session(ids[0], at: 0, [P.ticket("a", -15, -14)])
        let older = P.session(ids[1], at: 0, [P.ticket("a", -3000, -2999, ["calls": 61])],
                              project: NSNull(), branch: NSNull())
        let today = P.session(ids[2], at: 0, [P.ticket("a", 40, 50)], project: "demo-home")
        // 最早派、但還在跑
        let running = P.session(ids[3], at: 100, [
            P.ticket("a", -5000, -4999), P.ticket("b", -4000, nil, ["status": "running"]),
        ])
        let page = P.page([yesterday, older, today, running], now: 100, home: "demo-home")
        #expect(page.rows.map(\.id) == [ids[3], ids[2], ids[0], ids[1]])
        #expect(page.rows.map(\.project) == ["alpha", "家目錄", "alpha", "不知道哪個專案"])
        #expect(page.rows.map(\.branch) == ["feat/demo", "feat/demo", "feat/demo", "沒有分支"])
        #expect(page.rows.map(\.timeText) == ["01:40", "00:50", "昨天 23:46", "3/7"])
        #expect(page.rows.map(\.countText) == ["1 / 2", "1 / 1", "1 / 1", "1 / 1"])
        #expect(page.rows.map(\.overText) == [nil, nil, nil, "超標 1"])
        #expect(page.rows.map(\.isRunning) == [true, false, false, false])
        #expect(try page.rows.item(1).lastActivity == P.at(50))
    }

    @Test("還在跑的排在最前，即使別人的時間更晚（時鐘不準）")
    func runningFirst() {
        let ahead = P.session(F.id, at: 100, [P.ticket("a", 90, 140)])
        let running = P.session(F.other, at: 100,
                                [P.ticket("a", 50, nil, ["status": "running"])])
        #expect(P.page([ahead, running], now: 100).rows.map(\.id) == [F.other, F.id])
    }

    @Test("看板的心跳不算活動")
    func heartbeatIsNotActivity() throws {
        let idle = P.session(F.id, at: 500, [P.ticket("a", 0, 1)])
        let later = P.session(F.other, at: 100, [P.ticket("a", 90, 91)])
        let page = P.page([idle, later], now: 500)
        #expect(page.rows.map(\.id) == [F.other, F.id])
        #expect(try page.rows.item(1).lastActivity == P.at(1))
    }

    @Test("面板一行")
    func panel() {
        let s = P.session(at: 10, [
            P.ticket("a", 0, 1), P.ticket("b", 2, nil, ["status": "running"]),
            P.ticket("c", 2, nil, ["status": "running"]),
        ])
        #expect(P.page([s], now: 10).panelLine(sessionId: F.id)?.text == "完成 1／3・2 張在跑")
        // 過期：不說在跑
        let stale = P.page([s], now: 13).panelLine(sessionId: F.id)
        #expect(stale?.running == nil)
        #expect(stale?.text == "完成 1／3")
        // 剛好 24 小時還在，超過就沒有
        #expect(P.page([s], now: 10 + 1440).panelLine(sessionId: F.id) != nil)
        #expect(P.page([s], now: 11 + 1440).panelLine(sessionId: F.id) == nil)
        let done = P.session(at: 10, [P.ticket("a", 0, 1)])
        #expect(P.page([done], now: 10).panelLine(sessionId: F.id)?.text == "完成 1／1")
    }

    @Test("刻度間距：放得下的最小值；寬度不合理就不畫")
    func tickStep() {
        func minutes(_ span: Double, _ width: Double, _ label: Double = 34) -> Double? {
            BoardTimeline.tickStep(spanMs: span * 60_000,
                                   plot: BoardPlot(width: width, labelWidth: label))
                .map { $0 / 60_000 }
        }
        #expect(minutes(57, 420) == 10)
        #expect(minutes(19, 420) == 5)
        #expect(minutes(3, 420) == 1)
        #expect(minutes(57, 2000) == 5)
        #expect(minutes(10_000, 420) == 1440)
        #expect(minutes(100_000, 420) == 11_520)
        #expect(minutes(57, 46) == 60)
        #expect(minutes(57, 45) == nil)
        #expect(minutes(57, 0) == nil)
        #expect(minutes(57, .nan) == nil)
        #expect(minutes(57, .infinity) == nil)
        #expect(minutes(57, 420, 0) == nil)
        #expect(minutes(0, 420) == nil)
    }

    @Test("寬度放不下時沒有刻度，線照畫")
    func noTicks() throws {
        let page = P.page([P.session(at: 20, [P.ticket("a", 0, 10)])], now: 20)
        let d = try #require(page.detail(sessionId: F.id,
                                         plot: BoardPlot(width: 0, labelWidth: 34)))
        #expect(try d.batches.item(0).ticks == [])
        #expect(try d.batches.item(0).lines.count == 1)
    }

    @Test("刻度對齊本地時間的整點，不是 UTC")
    func localAlignment() throws {
        var calendar = P.calendar
        calendar.timeZone = TimeZone(secondsFromGMT: 5 * 3600 + 1800)!
        let s = P.session(at: 500, [P.ticket("a", 0, 400)])
        // base 在 +5:30 是前一天 21:30
        let d = try #require(BoardPage(history: [s], live: [s], now: P.at(500), calendar: calendar)
            .detail(sessionId: F.id, plot: P.plot))
        #expect(try d.batches.item(0).ticks.compactMap(\.label)
                == ["22:00", "23:00", "00:00", "01:00", "02:00", "03:00"])
    }
}
