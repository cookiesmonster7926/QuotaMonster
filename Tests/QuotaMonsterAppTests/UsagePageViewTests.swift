import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 畫面到狀態的接線：經由行程內的可及性樹**真的按下去**，看模型哪一格變了。
/// 視窗放在螢幕外、不帶到前景；資料是編的。
@Suite("用量頁的接線", .serialized)
@MainActor
struct UsagePageViewTests {

    typealias F = UsageFixture
    typealias Host = SettingsPageTests.Host

    func model(_ book: UsageBook? = F.book(), _ status: UsagePageStatus = .ready) -> UsagePageModel {
        let model = UsagePageModel()
        model.show(book: book, status: status, now: F.now)
        return model
    }

    func host(_ model: UsagePageModel, size: NSSize = NSSize(width: 1200, height: 724)) -> Host {
        Host(UsagePageView(model: model), size: size)
    }

    func card(_ model: UsagePageModel) throws -> UsageDayCard {
        guard case .page(let page, _) = model.screen else { throw F.NotAPage(screen: "\(model.screen)") }
        return try #require(page.dayCard)
    }

    /// 畫面上標成「已選取」的按鈕。
    func selected(_ host: Host) -> Set<String> {
        Set(host.controls.filter(\.selected).map(\.id))
    }

    /// 可及性樹裡所有的說明文字（含不是按鈕的圖表）。
    func labels(_ host: Host) -> [String] {
        var out: [String] = []
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 40, let node = element as? NSObject else { return }
            if node.responds(to: NSSelectorFromString("accessibilityLabel")),
               let label = node.value(forKey: "accessibilityLabel") as? String {
                out.append(label)
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                for child in children { walk(child, depth + 1) }
            }
        }
        walk(host.root, 0)
        return out
    }

    @Test("標起來的是畫面實際在看的專案與日子")
    func highlights() {
        let m = model()
        let h = host(m)
        defer { h.close() }
        #expect(selected(h) == ["usage.project.all", "usage.day.3/16"])
        h.press("usage.project.beta")
        h.press("usage.day.3/14")
        #expect(selected(h) == ["usage.project.beta", "usage.day.3/14"])
    }

    @Test("日期照建帳本時的時區；圖表整張一句摘要")
    func summaries() {
        let m = model()
        #expect(m.calendar.timeZone == F.calendar.timeZone)
        let h = host(m)
        defer { h.close() }
        let all = labels(h)
        #expect(all.contains("每日用量，近 30 天，最高 7,000 萬 token，在 3/16"))
        #expect(all.contains("一天裡什麼時候用，近 30 天，用最多的是 10 時到 11 時"))
        #expect(all.contains("3 月 16 日 週一的時段，用最多的是 10 時到 11 時"))
        #expect(all.contains("3 月 16 日　7,000 萬 token"))
    }

    @Test("左欄按了換專案；「其他 N 個」展開")
    func sidebar() {
        let m = model()
        let h = host(m)
        defer { h.close() }
        #expect(h.ids.contains("usage.project.alpha"))
        #expect(!h.ids.contains("usage.project.gamma"))
        #expect(h.press("usage.project.beta"))
        #expect(m.selection.scope == .project(F.beta))
        #expect(h.press("usage.project.all"))
        #expect(m.selection.scope == .all)

        #expect(h.press("usage.project.others"))
        #expect(m.showsIdle)
        #expect(h.ids.contains("usage.project.gamma"))
        #expect(h.press("usage.project.delta"))
        #expect(m.selection.scope == .project(F.delta))
    }

    @Test("熱圖的日子按了換單日卡；左右翻頁，到底的那顆按不動")
    func heatmap() throws {
        let m = model()
        let h = host(m)
        defer { h.close() }
        #expect(try card(m).date == F.day(-3))
        #expect(h.press("usage.day.3/14"))
        #expect(try card(m).date == F.day(-5))
        // 還沒到的日子沒有按鈕。
        #expect(!h.ids.contains("usage.day.3/20"))

        #expect(h.press("usage.heat.newer"))
        #expect(m.selection.heatPage == 0)
        #expect(h.press("usage.heat.older"))
        #expect(m.selection.heatPage == 1)
        #expect(h.press("usage.heat.newer"))
        #expect(m.selection.heatPage == 0)
    }

    @Test("單日卡裡的專案按了跳過去，日子不動")
    func dayCardProject() throws {
        let m = model()
        let h = host(m)
        defer { h.close() }
        #expect(h.press("usage.day.3/14"))
        #expect(h.press("usage.top.alpha"))
        #expect(m.selection.scope == .project(F.alpha))
        #expect(try card(m).date == F.day(-5))
    }

    @Test("五種狀態的畫面：有結果才有左欄與熱圖")
    func states() {
        let shown: [(UsageBook?, UsagePageStatus, Bool)] = [
            (F.book(), .ready, true), (F.book(), .stale(reason: "甲"), true),
            (nil, .preparing, false), (nil, .unavailable(reason: "甲"), false),
            (nil, .logsMissing, false), (F.empty, .ready, false),
        ]
        for (book, status, page) in shown {
            let h = host(model(book, status))
            #expect(h.ids.contains("usage.project.all") == page, "\(status)")
            #expect(h.ids.contains("usage.heat.older") == page, "\(status)")
            h.close()
        }
    }

    @Test("畫面開著時換輸入，跟著重畫")
    func follows() {
        let m = model(nil, .preparing)
        let h = host(m)
        defer { h.close() }
        #expect(!h.ids.contains("usage.project.all"))
        m.show(book: F.book(), status: .ready, now: F.now)
        Host.settle()
        #expect(h.ids.contains("usage.project.alpha"))
    }

    /// 可及性樹裡的停留說明（`.help`）。
    func helps(_ host: Host) -> [String] {
        var out: [String] = []
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 40, let node = element as? NSObject else { return }
            if node.responds(to: NSSelectorFromString("accessibilityHelp")),
               let help = node.value(forKey: "accessibilityHelp") as? String {
                out.append(help)
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                for child in children { walk(child, depth + 1) }
            }
        }
        walk(host.root, 0)
        return out
    }

    @Test("單位傳得到熱圖與每日用量：VoiceOver 唸的與停留說明都跟著換")
    func unitReachesTheViews() {
        for unit in TokenUnit.allCases {
            let m = UsagePageModel()
            m.show(book: F.book(), status: .ready, now: F.now, unit: unit)
            let h = host(m)
            defer { h.close() }
            let spoken = labels(h), hovered = helps(h)
            let day = unit == .kmb ? "3 月 16 日　70.0M token" : "3 月 16 日　7,000 萬 token"
            #expect(spoken.contains(day), "\(unit)")
            #expect(hovered.contains(day), "\(unit)：\(hovered)")
            let peak = unit == .kmb ? "最高 70.0M token" : "最高 7,000 萬 token"
            #expect(spoken.contains { $0.hasPrefix("每日用量") && $0.contains(peak) }, "\(unit)")
            // 整棵樹裡沒有任何一句還是另一套單位。
            let wrong = (spoken + hovered).filter {
                unit == .kmb ? $0.contains(/[0-9] [萬億]/) : $0.contains(/[0-9]\.[0-9][KMB]/)
            }
            #expect(wrong.isEmpty, "\(unit)：\(wrong)")
        }
    }

    @Test("重畫不重算")
    func redrawDoesNotRebuild() throws {
        let m = model()
        let h = host(m)
        defer { h.close() }
        _ = try h.picture()
        h.window.setContentSize(NSSize(width: 760, height: 480))
        Host.settle()
        _ = try h.picture()
        h.press("usage.project.others")
        #expect(m.builds == 1)
    }

    @Test("98 個專案全列得出來")
    func manyProjects() throws {
        let m = try #require(UsageDemo.model("crowded"))
        guard case .page(let page, _) = m.screen else { Issue.record("不是頁面"); return }
        #expect(page.projects.count == 98)
        let collapsed = UsageSidebarRows(page.projects, selected: .all, expanded: false)
        #expect(collapsed.hidden > 0)
        #expect(collapsed.shown.count + collapsed.hidden == 98)
        #expect(UsageSidebarRows(page.projects, selected: .all, expanded: true).shown.count == 98)
    }

    @Test("每個合成情境都認得，畫出預期的那一種")
    func demoScenarios() throws {
        var screens: [String: String] = [:]
        for name in UsageDemo.scenarios {
            switch try #require(UsageDemo.model(name)).screen {
            case .page(_, let notice): screens[name] = notice == nil ? "page" : "notice"
            case .preparing: screens[name] = "preparing"
            case .noRecords: screens[name] = "noRecords"
            case .unavailable: screens[name] = "unavailable"
            case .logsMissing: screens[name] = "logsMissing"
            }
        }
        #expect(screens == [
            "all": "page", "project": "page", "older": "page", "loading": "preparing",
            "failed": "unavailable", "stale": "notice", "empty": "logsMissing",
            "norecords": "noRecords", "crowded": "notice", "crowded-project": "page",
            "samenames": "page", "samenames-project": "page", "partial": "notice",
            "behind": "notice", "behind-project": "notice", "long-behind": "notice",
        ])
        #expect(UsageDemo.model("nope") == nil)
    }
}
