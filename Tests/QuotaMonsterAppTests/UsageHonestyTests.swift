import Foundation
import SwiftUI
import Testing
@testable import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 資料不完整或太舊時畫面寫什麼，以及正式接法 `MainFeeds.live` 有沒有接對。
/// 全部在暫存的家目錄裡、資料是編的、不開視窗。
@Suite("用量 —— 不完整要照實說、正式接法的接線")
@MainActor
struct UsageHonestyTests {

    private static let at = Date(timeIntervalSince1970: 1_000_000)
    private static let setAside = "以前的帳本有一部分讀不懂，已另存"

    private static func book(_ ledger: TokenLedger = TokenLedger()) -> UsageBook {
        UsageBook(ledger: ledger, calendar: UsageDemo.calendar, home: "/tmp/demo", projectID: { $0 })
    }

    private static func status(_ failure: UsageLedgerFailure) -> UsagePageStatus {
        UsagePageStatus(UsageLedgerState<UsageBook>.stale(book(), updatedAt: at, failure))
    }

    // MARK: - 寫什麼

    @Test("每一種狀況寫的字")
    func words() {
        func gaps(_ files: Int, _ folders: Int, _ aside: Bool) -> UsagePageStatus {
            Self.status(.incomplete(files: files, folders: folders, ledgerSetAside: aside))
        }
        #expect(gaps(3, 0, false) == .incomplete(note: "有 3 個紀錄檔讀不到，數字偏少"))
        #expect(gaps(0, 2, false) == .incomplete(note: "有 2 個紀錄資料夾讀不到，數字偏少"))
        #expect(gaps(3, 2, false) == .incomplete(note: "有 3 個紀錄檔、2 個資料夾讀不到，數字偏少"))
        #expect(gaps(0, 0, true) == .incomplete(note: Self.setAside))
        #expect(gaps(1, 0, true) == .incomplete(note: "有 1 個紀錄檔讀不到，數字偏少；\(Self.setAside)"))
        #expect(Self.status(.overdue) == .incomplete(note: "超過 30 分鐘沒更新，看到的是舊資料"))
        #expect(Self.status(.afterSetAside(.io))
                == .incomplete(note: "更新失敗（讀寫失敗），看到的是舊資料；\(Self.setAside)"))
        #expect(Self.status(.afterSetAside(.overdue))
                == .incomplete(note: "超過 30 分鐘沒更新，看到的是舊資料；\(Self.setAside)"))
        #expect(Self.status(.afterSetAside(.projectsMissing))
                == .incomplete(note: "找不到紀錄資料夾，看到的是舊資料；\(Self.setAside)"))
        #expect(UsagePageStatus(UsageLedgerState<UsageBook>.unavailable(.afterSetAside(.io)))
                == .unavailable(reason: "讀寫失敗；\(Self.setAside)"))
    }

    @Test("用量頁：提示列原樣寫那句話；一筆紀錄都沒有時不畫一整頁的 0、也不說「還沒有紀錄」")
    func page() {
        let note = "有 3 個紀錄檔讀不到，數字偏少"
        let model = UsagePageModel()
        model.show(book: UsageDemo.book(), status: .incomplete(note: note),
                   now: UsageDemo.now, unit: .standard)
        guard case .page(_, let notice) = model.screen else { Issue.record("不是頁面"); return }
        #expect(notice == note + "。")
        model.show(book: Self.book(), status: .incomplete(note: note), now: UsageDemo.now, unit: .standard)
        #expect(model.screen == .unavailable(reason: note))
    }

    @Test("面板：數字照畫，那一行原樣寫（重點在前面，截尾也看得到）；高度不變")
    func panel() {
        let note = "有 3 個紀錄檔讀不到，數字偏少；\(Self.setAside)"
        let summary = UsageDemo.book().panelSummary(now: UsageDemo.now, unit: .standard)
        let content = PanelUsageContent(summary: summary, status: .incomplete(note: note))
        #expect(content.note == note)
        #expect(content.todayText == summary.todayText)
        #expect(content.weekText == summary.weekText)
        #expect(content.bars == summary.bars)
        let ready = PanelUsageSection(summary: summary, status: .ready, open: {})
        let long = PanelUsageSection(summary: summary, status: .incomplete(note: note), open: {})
        func size(_ section: PanelUsageSection) -> CGSize {
            NSHostingView(rootView: section.content.frame(width: 380)).fittingSize
        }
        #expect(size(long) == size(ready))
    }

    // MARK: - 正式接法

    /// 暫存的家目錄，裡面放紀錄檔。
    private struct Home {
        let url: URL
        var logs: URL { url.appendingPathComponent(".claude/projects/demo") }
        var ledger: URL { url.appendingPathComponent("ledger") }

        init() throws {
            url = try monitorHome()
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        }

        @discardableResult
        func log(_ name: String, id: String, at time: String = "2001-09-09T23:30:00.000Z",
                 cwd: String = "/srv/demo/alpha") throws -> URL {
            let file = logs.appendingPathComponent("\(name).jsonl")
            let line = """
            {"type":"assistant","timestamp":"\(time)","cwd":"\(cwd)","requestId":"req_\(id)",\
            "message":{"id":"msg_\(id)","model":"claude-sonnet-demo",\
            "usage":{"input_tokens":1,"output_tokens":2}}}

            """
            try Data(line.utf8).write(to: file)
            return file
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private func settle(_ feeds: MainFeeds) async throws {
        try await monitorWait { feeds.usage.state.value != nil && !feeds.usage.isRunning }
    }

    @Test("切日與小時照注入的時區；換時區後指紋變了，紀錄檔沒動也重算")
    func daysFollowTheZone() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.log("a", id: "a")           // UTC 23:30 ＝ 台北隔天 07:30
        let zone = Locked(try #require(TimeZone(identifier: "Asia/Taipei")))
        let clock = MonitorClock()
        let feeds = MainFeeds.live(home: home.url, ledgerStore: home.ledger, boardHome: home.url,
                                   zone: { zone.value }, now: { clock.now })
        feeds.usage.start()
        defer { feeds.stop() }
        try await settle(feeds)
        func bucket() throws -> (day: Double, hour: Int?) {
            let day = try #require(feeds.usage.state.value?.days.values.first)
            return (day.dayStart.timeIntervalSince1970, day.hours.firstIndex { $0 > 0 })
        }
        var found = try bucket()
        #expect(found.day == 1_000_051_200)  // 09-10 00:00 +08:00
        #expect(found.hour == 7)

        zone.mutate { $0 = TimeZone(identifier: "UTC") ?? $0 }
        clock.advance(900)
        feeds.usage.poll()
        try await settle(feeds)
        found = try bucket()
        #expect(found.day == 999_993_600)    // 09-09 00:00 UTC
        #expect(found.hour == 23)
    }

    @Test("不指定時區就是本機的")
    func defaultZoneIsLocal() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.log("a", id: "a")
        let feeds = MainFeeds.live(home: home.url, ledgerStore: home.ledger, boardHome: home.url)
        feeds.usage.start()
        defer { feeds.stop() }
        try await settle(feeds)
        #expect(feeds.usage.state.value?.calendar.timeZone == TimeZone.current)
    }

    @Test("家目錄有傳下去：在家目錄開工的那一個寫「家目錄」，不寫帳號名")
    func homeIsPassedOn() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.log("a", id: "a", cwd: home.url.path)
        let feeds = MainFeeds.live(home: home.url, ledgerStore: home.ledger, boardHome: home.url)
        feeds.usage.start()
        defer { feeds.stop() }
        try await settle(feeds)
        #expect(feeds.usage.state.value?.projects.values.map(\.name) == ["家目錄"])
    }

    @Test("端到端：一個紀錄檔打不開，畫面上說少了一個")
    func unreadableFileEndToEnd() async throws {
        let home = try Home()
        let locked = try home.log("locked", id: "a")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
            home.remove()
        }
        try home.log("fine", id: "b")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let feeds = MainFeeds.live(home: home.url, ledgerStore: home.ledger, boardHome: home.url)
        feeds.usage.start()
        defer { feeds.stop() }
        try await settle(feeds)
        #expect(UsagePageStatus(feeds.usage.state)
                == .incomplete(note: "有 1 個紀錄檔讀不到，數字偏少"))
    }

    @Test("端到端：帳本讀不懂，畫面上說已另存，不寫路徑")
    func damagedLedgerEndToEnd() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.log("a", id: "a")
        try FileManager.default.createDirectory(at: home.ledger, withIntermediateDirectories: true)
        try Data("garbage\n".utf8).write(to: home.ledger.appendingPathComponent("ledger.tsv"))
        let feeds = MainFeeds.live(home: home.url, ledgerStore: home.ledger, boardHome: home.url)
        feeds.usage.start()
        defer { feeds.stop() }
        try await settle(feeds)
        #expect(UsagePageStatus(feeds.usage.state) == .incomplete(note: Self.setAside))
    }
}
