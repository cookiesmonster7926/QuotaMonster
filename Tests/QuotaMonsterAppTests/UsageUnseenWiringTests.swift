import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 沒看過的日子：資料時刻有沒有傳到用量頁與面板、畫面上寫什麼。
/// 監看器是假的（`MainWindowTests.Rig`）、資料是編的、不開視窗上螢幕。
@Suite("用量 —— 沒看過的日子", .serialized)
@MainActor
struct UsageUnseenWiringTests {

    typealias F = UsageFixture
    typealias Rig = MainWindowTests.Rig
    typealias Host = SettingsPageTests.Host

    private static func page(_ model: UsagePageModel?) throws -> UsagePage {
        guard case .page(let page, _) = model?.screen else {
            throw F.NotAPage(screen: "\(String(describing: model?.screen))")
        }
        return page
    }

    @Test("跨日後那一輪卡住：視窗與面板的今天都是「—」；回來了、今天沒用就是 0")
    func theDataTimeReachesBothSides() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        rig.held.mutate { $0 = true }
        rig.advance(86_400)
        rig.feeds.usage.poll()
        rig.window.show(tab: .usage)
        let panel = rig.shell.panelUsage
        panel.open()
        panel.placed(fits: true)
        #expect(try Self.page(rig.window.pages?.usage).today.value == "—", "視窗沒拿到資料時刻")
        #expect(panel.summary?.todayText == "—", "面板沒拿到資料時刻")

        rig.held.mutate { $0 = false }
        try await rig.idle()
        #expect(try Self.page(rig.window.pages?.usage).today.value == "0")
        #expect(panel.summary?.todayText == "0")
    }

    @Test("更新失敗的提示寫在用量頁上")
    func theNoticeIsOnThePage() {
        let model = UsagePageModel()
        model.show(book: F.book(), status: .stale(reason: "甲"), now: F.now)
        let host = Host(UsagePageView(model: model), size: NSSize(width: 1200, height: 724))
        defer { host.close() }
        let want = "更新失敗：甲。現在看到的是上一次整理的結果。"
        #expect(Self.spoken(host).contains { $0.contains(want) })
    }

    /// 可及性樹裡的說明與內容（純文字的那種節點，字在 value 不在 label）。
    private static func spoken(_ host: Host) -> [String] {
        var out: [String] = []
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 40, let node = element as? NSObject else { return }
            for key in ["accessibilityLabel", "accessibilityValue"]
            where node.responds(to: NSSelectorFromString(key)) {
                if let text = node.value(forKey: key) as? String { out.append(text) }
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                for child in children { walk(child, depth + 1) }
            }
        }
        walk(host.root, 0)
        return out
    }

    /// `F.book()` 最近一筆在 3/16（`F.now` 的三天前）。
    private func behind() -> UsagePageModel {
        let model = UsagePageModel()
        model.show(book: F.book(), status: .stale(reason: "甲"), now: F.now, updatedAt: F.day(-3),
                   unit: .standard)
        return model
    }

    @Test("熱圖上沒看過的那一天按不下去，念的是「—」不是「還沒開始記」")
    func unseenCell() throws {
        let model = behind()
        let host = Host(UsagePageView(model: model), size: NSSize(width: 1200, height: 724))
        defer { host.close() }
        #expect(host.ids.contains("usage.day.3/16"))
        #expect(!host.ids.contains("usage.day.3/17"))
        #expect(UsagePageViewTests().labels(host).contains("3 月 17 日　—（還沒整理到）"))
        let cell = try #require(try Self.page(model).heatmap.columns.flatMap { $0 }
            .first { $0.state == .unseen })
        model.pick(cell)
        #expect(model.selection.selectedDay == nil)
    }

    @Test("長條、時段、整張圖的說明：沒看過的寫「—」或「沒有資料」")
    func texts() throws {
        let page = try Self.page(behind())
        let calendar = F.calendar
        let last = try #require(page.daily.days.last)
        #expect(UsageText.bar(last, calendar, .standard) == "3/19　—（還沒整理到）")
        // 開始記之前的那一種寫法不變。
        let before = UsageDailyBar(date: F.day(0), total: nil, segments: [], isUnseen: false)
        #expect(UsageText.bar(before, calendar, .standard) == "3/19　還沒開始記")

        let model = UsagePageModel()
        // 60 天後、不知道多舊：界線是帳本最後一筆，30 天全在它之後。
        model.show(book: F.book(), status: .stale(reason: "甲"),
                   now: F.now.addingTimeInterval(60 * 86_400), updatedAt: nil, unit: .standard)
        let old = try Self.page(model)
        #expect(UsageText.dailySummary(old.daily, calendar, .standard) == "每日用量，近 30 天，沒有資料")
        #expect(UsageText.hoursSummary(old.hours, of: "時段") == "時段，沒有資料")
        #expect(UsageText.hour(3, amountText: old.hours.amountTexts[3]) == "3 時到 4 時　—")
        // 近 30 天不知道的專案不可以收進「近 30 天沒有用量」那一疊。
        let rows = UsageSidebarRows(old.projects, selected: .all, expanded: false)
        #expect(rows.idle == 0 && rows.active.count == old.projects.count)
    }

    @Test("面板：7 天全沒看過仍然說資料是舊的，不說讀不到、也不說還沒有紀錄")
    func panelWithNothingSeen() {
        let summary = F.book().panelSummary(now: F.now.addingTimeInterval(60 * 86_400),
                                            updatedAt: nil, unit: .standard)
        let stale = PanelUsageContent(summary: summary, status: .stale(reason: "甲"))
        #expect(stale.todayText == "—" && stale.weekText == "—")
        #expect(stale.note == "資料是舊的：甲")
        #expect(PanelUsageContent(summary: summary, status: .ready).note == nil)
        #expect(PanelUsageContent(summary: summary, status: .logsMissing).note
                == "找不到紀錄資料夾，資料是舊的")
    }

    @Test("30 天全沒看過的長條：每天一個「—」，窄卡片上也不連成一條線")
    func dashesStayApart() throws {
        let model = UsagePageModel()
        model.show(book: F.book(), status: .stale(reason: "甲"),
                   now: F.now.addingTimeInterval(60 * 86_400), updatedAt: nil, unit: .standard)
        // 並排版面最窄時，每日用量卡裡面大約這麼寬。
        let chart = UsageDailyChart(daily: try Self.page(model).daily, calendar: F.calendar,
                                    unit: .standard)
            .frame(width: 212, height: 220)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-dashes-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try #require(RenderPreferences.snapshot(chart, dark: true, path: file.path))
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: file)))
        // 每一列有幾段分開的筆畫；30 段的只會是那一排「—」。
        let runs = (0..<image.pixelsHigh).map { y in
            var count = 0
            var inside = false
            for x in 0..<image.pixelsWide {
                let drawn = (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.15
                if drawn && !inside { count += 1 }
                inside = drawn
            }
            return count
        }
        #expect(runs.contains(30), "最多只分得出 \(runs.max() ?? 0) 段")
    }

    @Test("時段圖：不知道跟「用了 0」畫出來不一樣")
    func unknownHoursAreNotBlank() throws {
        func drawn(_ amount: String) throws -> Data {
            let hours = UsageHours(totals: [Int](repeating: 0, count: 24),
                                   heights: [Double](repeating: 0, count: 24),
                                   amountTexts: [String](repeating: amount, count: 24))
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-hours-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: file) }
            let chart = UsageHoursChart(hours: hours, title: "時段").frame(width: 212, height: 160)
            _ = try #require(RenderPreferences.snapshot(chart, dark: true, path: file.path))
            return try Data(contentsOf: file)
        }
        #expect(try drawn("—") != drawn("0"))
        // 對照：同樣的輸入畫兩次要一樣，不然上面那條永遠會過。
        #expect(try drawn("0") == drawn("0"))
    }
}
