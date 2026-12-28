import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 工單頁的版面判斷。工單、時間全部是編的。
@Suite("工單頁 —— 版面判斷")
@MainActor
struct TicketsLayoutTests {

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()
    /// 2001-09-09 01:46:40 UTC
    static let now = Date(timeIntervalSince1970: 1_000_000_000)
    static var nowMs: Double { now.timeIntervalSince1970 * 1000 }

    static func ticket(_ id: String, _ status: BoardTicketStatus, ago: Double, minutes: Double?,
                       calls: Int? = 10, tokens: Int? = 1000) -> BoardTicket {
        let start = nowMs - ago * 60_000
        return BoardTicket(id: id, description: "範例工單 \(id)", isUnnamed: false,
                           type: "general-purpose", model: "claude-sonnet-x", status: status,
                           calls: calls, tokens: tokens, wroteFiles: false, startMs: start,
                           endMs: minutes.map { start + $0 * 60_000 })
    }

    static func session(_ id: String, _ tickets: [BoardTicket], atAgo: Double = 0) -> BoardSession {
        BoardSession(sessionId: id, atMs: nowMs - atAgo * 1000, project: "demo-\(id)",
                     branch: "feat/sample", callLimit: 60, tokenLimit: 200_000, tickets: tickets)
    }

    static func page(_ sessions: [BoardSession]) -> BoardPage {
        BoardPage(history: [], live: sessions, now: now, calendar: calendar)
    }

    static func batches(_ tickets: [BoardTicket]) -> [BoardBatch] {
        page([session("a", tickets)])
            .detail(sessionId: "a", plot: BoardPlot(width: 400, labelWidth: 30))!.batches
    }

    // ── 狀態選畫面 ─────────────────────────────────────────────

    @Test("沒有任何列時照狀態選畫面")
    func screenWithoutRows() {
        #expect(TicketsScreen(state: .loading, page: nil) == .loading)
        #expect(TicketsScreen(state: .noBoard, page: nil) == .noBoard)
        #expect(TicketsScreen(state: .noTickets, page: nil) == .noTickets)
        #expect(TicketsScreen(state: .ready, page: nil) == .loading)
        #expect(TicketsScreen(state: .ready, page: Self.page([])) == .noTickets)
        #expect(TicketsScreen(state: .noBoard, page: Self.page([])) == .noBoard)
    }

    @Test("有列就畫內容；看板讀不到時另外註明")
    func screenWithRows() {
        let page = Self.page([Self.session("a", [Self.ticket("1", .completed, ago: 9, minutes: 3)])])
        #expect(TicketsScreen(state: .ready, page: page) == .content(boardMissing: false))
        #expect(TicketsScreen(state: .loading, page: page) == .content(boardMissing: false))
        #expect(TicketsScreen(state: .noBoard, page: page) == .content(boardMissing: true))
    }

    // ── 選取 ───────────────────────────────────────────────────

    @Test("選到的還在就留著，不見了退回第一列")
    func selection() {
        #expect(TicketsSelection.resolve("b", ids: ["a", "b"]) == "b")
        #expect(TicketsSelection.resolve("gone", ids: ["a", "b"]) == "a")
        #expect(TicketsSelection.resolve(nil, ids: ["a", "b"]) == "a")
        #expect(TicketsSelection.resolve("a", ids: []) == nil)
    }

    // ── 欄位收合 ───────────────────────────────────────────────

    @Test("寬的時候欄位全開，多的寬度都給時間軸")
    func wideColumns() {
        let c = TicketsColumns(width: 869)
        #expect(c.showsModelAndToken)
        #expect(c.name == 200 && c.tail == 226 && c.track == 419)
        let wide = TicketsColumns(width: 1269)
        #expect(wide.name == 200 && wide.track == 819)
    }

    @Test("時間軸剩不到 240 就收掉模型與 token")
    func threshold() {
        #expect(TicketsColumns(width: 690).showsModelAndToken)
        #expect(TicketsColumns(width: 690).track == 240)
        let slim = TicketsColumns(width: 689)
        #expect(!slim.showsModelAndToken)
        #expect(slim.tail == 114 && slim.name == 200 && slim.track == 351)
    }

    @Test("最窄視窗：名字欄縮、時間軸留 150，三欄加起來不超過可用寬度")
    func narrowest() {
        let c = TicketsColumns(width: 429)
        #expect(c.name == 141 && c.track == 150)
        for width in stride(from: 300.0, through: 1400.0, by: 7) {
            let c = TicketsColumns(width: width)
            #expect(c.name + c.track + c.tail + 2 * TicketsColumns.gap <= width)
            #expect(c.track >= 0 && c.name >= 120 && c.name <= 200)
        }
    }

    // ── 線 ─────────────────────────────────────────────────────

    @Test("起訖相同的線有最小寬度，靠右緣時往左收，不超出去")
    func minimumBar() {
        let middle = TicketsBar(start: 0.5, end: 0.5, track: 400)
        #expect(middle.x == 200 && middle.width == 4 && !middle.isStartOnly)
        let edge = TicketsBar(start: 1, end: 1, track: 400)
        #expect(edge.x == 396 && edge.width == 4)
        let normal = TicketsBar(start: 0.25, end: 0.75, track: 400)
        #expect(normal.x == 100 && normal.width == 200)
    }

    @Test("不知道何時結束的只畫起點記號，整顆都在時間軸裡")
    func startOnly() {
        let first = TicketsBar(start: 0, end: nil, track: 400)
        #expect(first.isStartOnly && first.x == 0 && first.width == TicketsBar.markerSize)
        let last = TicketsBar(start: 1, end: nil, track: 400)
        #expect(last.x == 400 - TicketsBar.markerSize)
        let middle = TicketsBar(start: 0.5, end: nil, track: 400)
        #expect(middle.x == 200 - TicketsBar.markerSize / 2)
    }

    @Test("壞的數字或寬度是 0 不會畫到外面")
    func badNumbers() {
        for bar in [TicketsBar(start: .nan, end: .infinity, track: 400),
                    TicketsBar(start: 3, end: -2, track: 400),
                    TicketsBar(start: 0.5, end: 0.9, track: 0)] {
            #expect(bar.x >= 0 && bar.width >= 0 && bar.x.isFinite && bar.width.isFinite)
            #expect(bar.x + bar.width <= 400)
        }
    }

    // ── 圖例與說明 ─────────────────────────────────────────────

    @Test("圖例只列畫面上有出現的種類，順序固定")
    func legendOnlyPresent() {
        let done = Self.batches([Self.ticket("1", .completed, ago: 9, minutes: 3)])
        #expect(TicketsLegendKind.present(in: done) == [.completed])
        let all = Self.batches([
            Self.ticket("1", .running, ago: 2, minutes: nil),
            Self.ticket("2", .completed, ago: 9, minutes: 3, calls: 61),
            Self.ticket("3", .failed, ago: 8, minutes: 3),
            Self.ticket("4", .unknown, ago: 7, minutes: nil),
            Self.ticket("5", .completed, ago: 6, minutes: nil),
        ])
        #expect(TicketsLegendKind.present(in: all)
                == [.completed, .overLimit, .running, .failed, .unknown, .startOnly])
    }

    @Test("結束了卻沒有結束時間才說是舊紀錄")
    func missingEndNote() {
        let timed = Self.batches([Self.ticket("1", .completed, ago: 9, minutes: 3)])
        #expect(TicketsText.missingEndNote(timed) == nil)
        for status in [BoardTicketStatus.completed, .failed] {
            let old = Self.batches([Self.ticket("1", status, ago: 9, minutes: nil)])
            #expect(TicketsText.missingEndNote(old)?.contains("舊的紀錄沒有記到結束時間") == true)
        }
        // 不知道狀態的不是「舊紀錄」
        let lost = Self.batches([Self.ticket("1", .unknown, ago: 9, minutes: nil)])
        #expect(TicketsText.missingEndNote(lost) == nil)
    }

    // ── 字 ─────────────────────────────────────────────────────

    @Test("token：不知道寫「—」，只是下限要標「至少」")
    func tokens() {
        #expect(TicketsText.tokens(nil, partial: false) == "—")
        #expect(TicketsText.tokens(12_345, partial: false) == TokenFormat.count(12_345))
        #expect(TicketsText.tokens(12_345, partial: true) == "至少 \(TokenFormat.count(12_345))")
    }

    @Test("每張工單一句：名字、狀態、時間、呼叫數、有沒有超標")
    func sentence() {
        let lines = Self.batches([
            Self.ticket("1", .completed, ago: 20, minutes: 3, calls: 61),
            Self.ticket("2", .completed, ago: 9, minutes: nil, calls: nil),
        ])[0].lines
        #expect(TicketsText.sentence(lines[0]) == "範例工單 1，完成，3 分，61 次呼叫，呼叫超標")
        #expect(TicketsText.sentence(lines[1]) == "範例工單 2，完成，不知道花多久，不知道呼叫幾次")
        let running = Self.batches([Self.ticket("3", .running, ago: 5, minutes: nil, calls: 70)])[0]
        #expect(TicketsText.sentence(running.lines[0]) == "範例工單 3，還在跑，5 分，70 次呼叫，呼叫超標")
    }

    @Test("停在線上看得到名字、長度、這一張的起訖")
    func hover() {
        var line = Self.batches([Self.ticket("1", .completed, ago: 20, minutes: 3)])[0].lines[0]
        line.timeText = "3/9 20:40 – 20:43"
        let text = TicketsText.hover(line)
        #expect(text.contains("範例工單 1"))
        #expect(text.contains("3 分"))
        #expect(text.contains("3/9 20:40 – 20:43"))
    }

    @Test("一批的說明：不是今天才寫日期")
    func batchNote() {
        var batch = Self.batches([Self.ticket("1", .completed, ago: 20, minutes: 3)])[0]
        #expect(TicketsText.batchNote(batch) == "\(batch.rangeText)・\(batch.lengthText)")
        batch.dayText = "1/2"
        #expect(TicketsText.batchNote(batch) == "1/2・\(batch.rangeText)・\(batch.lengthText)")
        batch.lengthText = "—"
        #expect(TicketsText.batchNote(batch) == "1/2・\(batch.rangeText)・長度不知道")
    }

    // ── 刻度 ───────────────────────────────────────────────────

    @Test("刻度照實際畫線寬度與量到的字寬選；字比預設寬就重算")
    func ticksUseMeasuredWidth() throws {
        let page = Self.page([Self.session("a", [
            Self.ticket("1", .completed, ago: 120, minutes: 100),
        ])])
        func labelled(track: CGFloat, measure: @escaping (String) -> CGFloat) throws -> [Double] {
            let detail = try #require(TicketsAxis.detail(page, sessionId: "a", track: track,
                                                         measure: measure))
            return detail.batches[0].ticks.filter { $0.label != nil }.map(\.position)
        }
        for (track, width) in [(CGFloat(400), CGFloat(30)), (150, 30), (400, 90)] {
            let positions = try labelled(track: track) { _ in width }
            #expect(!positions.isEmpty)
            for (a, b) in zip(positions, positions.dropFirst()) {
                #expect((b - a) * Double(track) >= Double(width) + 12 - 0.001)
            }
            // 最後一個字也放得下
            #expect((1 - positions.last!) * Double(track) >= Double(width) - 0.001)
        }
        // 100 分鐘的一批：字窄用 10 分一格，字寬用 30 分一格
        #expect(try labelled(track: 400) { _ in 10 }.count > labelled(track: 400) { _ in 90 }.count)
        // 兩個樣本字量起來窄、實際刻度字寬很多：照實際的
        let wide = try labelled(track: 400) { ["00:00", "12/31"].contains($0) ? 10 : 90 }
        #expect(wide == (try labelled(track: 400) { _ in 90 }))
    }

    @Test("右欄的寬度扣掉卡片內距決定欄寬，刻度照畫線區（不是整欄）選")
    func layoutUsesTrackWidth() throws {
        let page = Self.page([Self.session("a", [
            Self.ticket("1", .completed, ago: 120, minutes: 100),
        ])])
        for width in [CGFloat(461), 901, 1269] {
            let layout = try #require(TicketsAxis.layout(page, sessionId: "a", width: width))
            #expect(layout.columns == TicketsColumns(width: width - 32))
            let positions = layout.detail.batches[0].ticks.filter { $0.label != nil }.map(\.position)
            #expect(positions.count >= 2)
            for (a, b) in zip(positions, positions.dropFirst()) {
                #expect((b - a) * Double(layout.columns.track) >= 40)
            }
        }
        #expect(TicketsAxis.layout(page, sessionId: "gone", width: 901) == nil)
    }

    @Test("整批只有同一刻的起點：刻度沒有東西可標，不畫")
    func noTicksWithoutExtent() {
        let lone = Self.batches([Self.ticket("1", .completed, ago: 9.5, minutes: nil)])[0]
        #expect(!lone.ticks.isEmpty)
        #expect(TicketsAxis.ticks(lone).isEmpty)
        let spread = Self.batches([Self.ticket("1", .completed, ago: 20, minutes: nil),
                                   Self.ticket("2", .completed, ago: 9, minutes: nil)])[0]
        #expect(TicketsAxis.ticks(spread) == spread.ticks)
        let timed = Self.batches([Self.ticket("1", .completed, ago: 9.5, minutes: 3)])[0]
        #expect(TicketsAxis.ticks(timed) == timed.ticks)
    }

    @Test("真的字型量出來的寬度")
    func realLabelWidth() {
        let short = TicketsAxis.labelWidth("1/1")
        let clock = TicketsAxis.labelWidth("00:00")
        #expect(clock > short && clock > 20 && clock < 45)
    }
}
