import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 用量頁的狀態：點日子、換專案、翻頁、五種狀態、0 用量收合、重算次數。資料全部是編的。
@Suite("用量頁的狀態")
@MainActor
struct UsagePageModelTests {

    typealias F = UsageFixture

    func model(_ book: UsageBook? = F.book(), _ status: UsagePageStatus = .ready) -> UsagePageModel {
        let model = UsagePageModel()
        model.show(book: book, status: status, now: F.now)
        return model
    }

    func page(_ model: UsagePageModel) throws -> UsagePage {
        guard case .page(let page, _) = model.screen else { throw F.NotAPage(screen: "\(model.screen)") }
        return page
    }

    func cell(_ page: UsagePage, _ date: Date) throws -> UsageHeatCell {
        try #require(page.heatmap.columns.flatMap { $0 }.first { $0.date == date })
    }

    // ── 五種狀態 ───────────────────────────────────────────────

    @Test("沒有結果時照狀態選畫面", arguments: [
        (UsagePageStatus.preparing, UsageScreen.preparing),
        (.ready, .preparing),
        (.stale(reason: "甲"), .unavailable(reason: "甲")),
        (.unavailable(reason: "乙"), .unavailable(reason: "乙")),
        (.logsMissing, .logsMissing),
    ])
    func screenWithoutBook(_ status: UsagePageStatus, _ screen: UsageScreen) {
        #expect(model(nil, status).screen == screen)
    }

    @Test("有結果就畫結果；沒更新成的附一行小字")
    func screenWithBook() throws {
        guard case .page(_, let none) = model().screen else { Issue.record("不是頁面"); return }
        #expect(none == nil)
        for status in [UsagePageStatus.stale(reason: "讀寫失敗"), .unavailable(reason: "讀寫失敗")] {
            guard case .page(_, let notice) = model(F.book(), status).screen else {
                Issue.record("不是頁面"); return
            }
            #expect(notice?.contains("讀寫失敗") == true)
            #expect(notice?.contains("上一次") == true)
        }
        guard case .page(_, let missing) = model(F.book(), .logsMissing).screen else {
            Issue.record("不是頁面"); return
        }
        #expect(missing?.contains("找不到紀錄資料夾") == true)
    }

    @Test("一筆紀錄都沒有：不畫一整頁的 0")
    func emptyBook() {
        #expect(model(F.empty, .ready).screen == .noRecords)
        #expect(model(F.empty, .logsMissing).screen == .logsMissing)
        #expect(model(F.empty, .stale(reason: "丙")).screen == .unavailable(reason: "丙"))
    }

    // ── 換專案、點日子、翻頁 ───────────────────────────────────

    @Test("左欄換專案：回到最近那一段、最近有用量的那天")
    func pickingResets() throws {
        let m = model()
        m.turnOlder()
        m.pick(try cell(try page(m), F.day(-150)))
        #expect(m.selection.heatPage == 1)
        #expect(m.selection.selectedDay == F.day(-150))

        m.pick(.project(F.beta))
        #expect(m.selection == UsageSelection(scope: .project(F.beta)))
        #expect(try page(m).scope == .project(F.beta))
        #expect(try page(m).heatmap.page == 0)
        #expect(try page(m).dayCard?.date == F.day(-3))
    }

    @Test("從單日卡跳到專案：留在同一天、同一段")
    func jumpKeepsDay() throws {
        let m = model()
        m.pick(try cell(try page(m), F.day(-5)))
        m.jump(to: .project(F.alpha))
        #expect(try page(m).scope == .project(F.alpha))
        #expect(try page(m).dayCard?.date == F.day(-5))
    }

    @Test("未來與還沒開始記的日子點了沒反應；用了 0 的可以點")
    func clickableDays() throws {
        let m = model()
        let cells = try page(m).heatmap.columns.flatMap { $0 }
        let future = try #require(cells.first { $0.state == .future })
        m.pick(future)
        #expect(m.selection.selectedDay == nil)
        let unused = try #require(cells.first { $0.state == .unused })
        m.pick(unused)
        #expect(m.selection.selectedDay == unused.date)
        #expect(try page(m).dayCard?.total == 0)

        m.turnOlder()
        let before = try #require(try page(m).heatmap.columns.flatMap { $0 }
            .first { $0.state == .beforeRecords })
        m.pick(before)
        #expect(m.selection.selectedDay == unused.date)
    }

    @Test("翻頁到底就不動")
    func paging() throws {
        let m = model()
        m.turnNewer()
        #expect(m.selection.heatPage == 0)
        m.turnOlder()
        #expect(try page(m).heatmap.page == 1)
        #expect(try page(m).heatmap.canGoOlder == false)
        m.turnOlder()
        #expect(m.selection.heatPage == 1)
        m.turnNewer()
        #expect(try page(m).heatmap.page == 0)
    }

    @Test("選的專案不見了就退回全部，之後回來也不會自己跳過去")
    func vanishedProject() throws {
        let m = model()
        m.pick(.project(F.beta))
        m.show(book: F.book(without: F.beta), status: .ready, now: F.now)
        #expect(m.selection.scope == .all)
        m.show(book: F.book(), status: .ready, now: F.now)
        #expect(try page(m).scope == .all)
    }

    // ── 重算次數 ───────────────────────────────────────────────

    @Test("只有輸入或三個狀態變了才重算")
    func builds() throws {
        let m = model()
        #expect(m.builds == 1)
        _ = m.screen
        _ = m.screen
        m.toggleIdle()
        m.pick(.all)
        m.turnNewer()
        let cells = try page(m).heatmap.columns.flatMap { $0 }
        m.pick(try #require(cells.first { $0.state == .future }))
        #expect(m.builds == 1)

        m.pick(.project(F.alpha))
        #expect(m.builds == 2)
        m.pick(.project(F.alpha))
        m.jump(to: .project(F.alpha))
        #expect(m.builds == 2)
        m.turnOlder()
        #expect(m.builds == 3)
        m.turnOlder()
        #expect(m.builds == 3)
        m.pick(try cell(try page(m), F.day(-150)))
        #expect(m.builds == 4)
        m.pick(try cell(try page(m), F.day(-150)))
        #expect(m.builds == 4)
        m.show(book: F.book(), status: .ready, now: F.now)
        #expect(m.builds == 5)
    }

    // ── 0 用量收合 ─────────────────────────────────────────────

    @Test("近 30 天是 0 的收成一行，點了展開")
    func idleProjects() throws {
        let m = model()
        let rows = try page(m).projects
        var side = UsageSidebarRows(rows, selected: .all, expanded: false)
        #expect(side.shown.map(\.name) == ["alpha", "beta"])
        #expect(side.idle == 2)
        #expect(side.hidden == 2)
        side = UsageSidebarRows(rows, selected: .all, expanded: true)
        #expect(side.shown.count == 4)
        #expect(side.idle == 2)
        #expect(side.hidden == 0)
        // 選到的那個就算是 0 也看得到。
        side = UsageSidebarRows(rows, selected: .project(F.delta), expanded: false)
        #expect(side.shown.map(\.name) == ["alpha", "beta", "delta"])
        #expect(side.hidden == 1)

        #expect(m.showsIdle == false)
        m.toggleIdle()
        #expect(m.showsIdle)
    }

    // ── 文字 ───────────────────────────────────────────────────

    @Test("停留說明：日期＋數量；不知道的不寫 0")
    func texts() throws {
        let cal = F.calendar
        let p = try page(model())
        let used = try cell(p, F.day(-3))
        #expect(UsageText.day(used.date, cal) == "3 月 16 日")
        #expect(UsageText.cell(used, cal, .wanYi) == "3 月 16 日　7,000 萬 token")
        let m = model()
        m.turnOlder()
        let before = try #require(try page(m).heatmap.columns.flatMap { $0 }
            .last { $0.state == .beforeRecords })
        #expect(UsageText.cell(before, cal, .wanYi).hasSuffix("還沒開始記"))
        #expect(UsageText.bar(UsageDailyBar(date: F.day(-3), total: nil, segments: []), cal, .wanYi)
                == "3/16　還沒開始記")
        #expect(UsageText.bar(UsageDailyBar(date: F.day(-3), total: 0, segments: []), cal, .wanYi)
                == "3/16　0 token")
        #expect(UsageText.hour(14, amountText: "1 萬") == "14 時到 15 時　1 萬 token")
        #expect(UsageText.dailySummary(p.daily, cal, .wanYi).contains("最高"))
        #expect(UsageText.dailySummary(p.daily, cal, .wanYi).contains("3/16"))
        #expect(UsageText.hoursSummary(p.hours, of: "一天裡什麼時候用").contains("10 時"))
        let zero = UsageHours(totals: [Int](repeating: 0, count: 24),
                              heights: [Double](repeating: 0, count: 24),
                              amountTexts: [String](repeating: "0", count: 24))
        #expect(UsageText.hoursSummary(zero, of: "那天的時段") == "那天的時段，沒有用量")
    }

    @Test("單位：頁面與停留說明照傳進來的；換了專案、翻了頁還是同一套")
    func unit() throws {
        let cal = F.calendar
        let m = UsagePageModel()
        m.show(book: F.book(), status: .ready, now: F.now, unit: .kmb)
        #expect(m.unit == .kmb)
        #expect(try page(m).month.value == "100.0M")
        m.pick(.project(F.alpha))
        #expect(try page(m).month.value == "80.0M")
        let used = try cell(try page(m), F.day(-3))
        #expect(UsageText.cell(used, cal, .kmb) == "3 月 16 日　50.0M token")
        #expect(UsageText.bar(UsageDailyBar(date: F.day(-3), total: 12_000, segments: []), cal, .kmb)
                == "3/16　12.0K token")
        #expect(UsageText.dailySummary(try page(m).daily, cal, .kmb).contains("最高 50.0M token"))

        m.show(book: F.book(), status: .ready, now: F.now, unit: .wanYi)
        #expect(m.unit == .wanYi)
        #expect(try page(m).month.value == "8,000 萬")
    }

    // ── 版面 ───────────────────────────────────────────────────

    @Test("預設大小照樣張：並排、24 點的格子、剛好一個畫面")
    func defaultLayout() {
        for height: CGFloat in [677, 724] {
            let layout = UsageLayout(size: CGSize(width: 937, height: height))
            #expect(!layout.stacked)
            #expect(layout.tileColumns == 4)
            #expect(layout.dayCardWidth == 257)
            #expect(layout.heatCardWidth == 630)
            #expect(layout.cellWidth == 24)
            #expect(layout.contentHeight == height)
            #expect(layout.dayHoursHeight == 55)
        }
        let tight = UsageLayout(size: CGSize(width: 937, height: 677))
        #expect(tight.cellHeight == 24)
        #expect(tight.shareSpacing < 9.2)
    }

    @Test("最小視窗：上下排、格子縮小但 21 週都在、整頁可捲")
    func smallLayout() {
        let layout = UsageLayout(size: CGSize(width: 497, height: 480))
        #expect(layout.stacked)
        #expect(layout.tileColumns == 2)
        #expect(layout.cellWidth >= 15)
        #expect(layout.gridWidth <= layout.heatCardWidth - 32)
        #expect(layout.contentHeight > 480)
    }

    @Test("大視窗：格子跟著變大，內容剛好填滿高度")
    func largeLayout() {
        let layout = UsageLayout(size: CGSize(width: 1337, height: 1000))
        #expect(!layout.stacked)
        #expect(layout.cellWidth > 34)
        #expect(layout.contentHeight == 1000)
        #expect(layout.dayCardWidth > 257)
        #expect(layout.dayHoursHeight > 100)
        #expect(layout.shareSpacing == 21)
    }

    @Test("任何大小熱圖都不超出卡片", arguments: [400.0, 677, 1200])
    func gridAlwaysFits(_ height: Double) {
        for width in stride(from: 497.0, through: 2400, by: 7) {
            let layout = UsageLayout(size: CGSize(width: width, height: height))
            #expect(layout.gridWidth <= layout.heatCardWidth - 32 + 0.01, "寬 \(width)")
            #expect(layout.heatCardWidth + (layout.stacked ? 0 : 14 + layout.dayCardWidth)
                    <= width - 36 + 0.01, "寬 \(width)")
            #expect(layout.cellHeight > 0 && layout.cellWidth <= layout.cellHeight * 1.35 + 0.01,
                    "寬 \(width)")
        }
    }
}

/// 編的帳本。`now` 是固定的一天中午，時區固定 UTC。
///
/// alpha、beta 近 30 天有用量；gamma、delta 只有很久以前（近 30 天是 0）。
enum UsageFixture {
    struct NotAPage: Error { let screen: String }

    static let home = "/Users/demo"
    static let alpha = "/Users/demo/code/alpha"
    static let beta = "/Users/demo/code/beta"
    static let gamma = "/Users/demo/code/gamma"
    static let delta = "/Users/demo/code/delta"

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-03-19（週四）12:00 UTC。
    static let now = Date(timeIntervalSince1970: 1_773_921_600)

    static func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    static var empty: UsageBook {
        UsageBook(ledger: TokenLedger(), calendar: calendar, home: home, projectID: { $0 })
    }

    static func book(without removed: String? = nil) -> UsageBook {
        var ledger = TokenLedger()
        var n = 0
        func add(_ cwd: String, _ offset: Int, _ total: Int, model: String = "claude-opus-demo",
                 sub: Bool = false) {
            n += 1
            guard cwd != removed else { return }
            let at = day(offset).addingTimeInterval(10 * 3600)
            ledger.add(TokenRecord(messageID: "msg_\(n)", requestID: "req_\(n)",
                                   timestampMillis: Int64(at.timeIntervalSince1970 * 1000), cwd: cwd,
                                   model: model, isSubagent: sub,
                                   counts: TokenCounts(cacheRead: total)))
        }
        add(alpha, -3, 50_000_000)
        add(beta, -3, 20_000_000, model: "claude-sonnet-demo", sub: true)
        add(alpha, -5, 30_000_000)
        add(gamma, -60, 9_000_000)
        add(delta, -170, 5_000_000)
        return UsageBook(ledger: ledger, calendar: calendar, home: home, projectID: { $0 })
    }
}
