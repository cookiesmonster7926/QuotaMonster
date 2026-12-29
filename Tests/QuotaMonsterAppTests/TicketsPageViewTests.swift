import AppKit
import Observation
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 工單頁的接線：真的把頁面放進螢幕外的視窗，經由可及性樹看與按。資料全部是編的。
@Suite("工單頁 —— 畫面接線", .serialized)
@MainActor
struct TicketsPageViewTests {

    typealias Host = SettingsPageTests.Host

    @Observable
    @MainActor
    final class Model {
        var page: BoardPage?
        var state: TicketsPageState
        init(_ page: BoardPage?, _ state: TicketsPageState = .ready) {
            self.page = page
            self.state = state
        }
    }

    struct Wrapper: View {
        let model: Model
        var body: some View { TicketsPageView(page: model.page, state: model.state) }
    }

    static let wide = NSSize(width: 1200, height: 724)
    static let narrow = NSSize(width: 760, height: 480)

    /// `ago` 分鐘前開始、跑 2 分鐘的 `count` 張。
    static func session(_ id: String, ago: Double, count: Int = 1,
                        minutes: Double? = 2) -> BoardSession {
        TicketsLayoutTests.session(id, (0..<count).map { i in
            TicketsLayoutTests.ticket("\(id)\(i)", .completed, ago: ago - Double(i) * 0.1,
                                      minutes: minutes)
        })
    }

    static func page(_ sessions: [BoardSession]) -> BoardPage { TicketsLayoutTests.page(sessions) }

    /// 可及性樹裡每個有 identifier 的東西唸什麼。
    static func spoken(_ host: Host) -> [String: String] {
        var out: [String: String] = [:]
        func text(_ node: NSObject, _ key: String) -> String? {
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
        }
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 40, let node = element as? NSObject else { return }
            if let id = text(node, "accessibilityIdentifier"), !id.isEmpty {
                let label = text(node, "accessibilityLabel") ?? ""
                out[id] = label.isEmpty ? text(node, "accessibilityValue") ?? "" : label
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                for child in children { walk(child, depth + 1) }
            }
        }
        walk(host.root, 0)
        return out
    }

    /// 右邊現在畫的是哪個專案，以及左欄哪一列是選取狀態。
    static func shown(_ host: Host) -> (project: String, selected: [String]) {
        let tile = spoken(host)["tickets.tile.completed"] ?? ""
        return (String(tile.prefix { $0 != "，" }),
                host.controls.filter(\.selected).map(\.id))
    }

    @Test("沒有資料時各狀態畫自己的畫面，沒有左欄")
    func stateScreens() {
        for (state, id) in [(TicketsPageState.loading, "loading"), (.noBoard, "noboard"),
                            (.noTickets, "none")] {
            let host = Host(TicketsPageView(page: nil, state: state), size: Self.wide)
            defer { host.close() }
            #expect(host.ids.filter { $0.hasPrefix("tickets.") } == ["tickets.screen.\(id)"])
        }
    }

    @Test("預設看第一列；按另一列就換過去")
    func clickSelects() {
        let model = Model(Self.page([Self.session("a", ago: 10), Self.session("b", ago: 50)]))
        let host = Host(Wrapper(model: model), size: Self.wide)
        defer { host.close() }
        #expect(Self.shown(host).project == "demo-a")
        #expect(Self.shown(host).selected == ["tickets.session.a"])

        #expect(host.press("tickets.session.b"))
        Host.settle()
        #expect(Self.shown(host).project == "demo-b")
        #expect(Self.shown(host).selected == ["tickets.session.b"])
    }

    @Test("資料更新時選取不跳，不管有沒有按過；選到的不見了退回第一列")
    func updatesKeepSelection() {
        let model = Model(Self.page([Self.session("a", ago: 10), Self.session("b", ago: 50)]))
        let host = Host(Wrapper(model: model), size: Self.wide)
        defer { host.close() }
        #expect(Self.shown(host).project == "demo-a")

        // b 有新工單，排到最前面
        model.page = Self.page([Self.session("a", ago: 10), Self.session("b", ago: 3)])
        Host.settle()
        #expect(model.page?.rows.first?.id == "b")
        #expect(Self.shown(host).project == "demo-a")

        // 中間有一刻沒資料（重讀中）也不丟
        model.page = nil
        model.state = .loading
        Host.settle()
        model.page = Self.page([Self.session("a", ago: 10), Self.session("b", ago: 3)])
        model.state = .ready
        Host.settle()
        #expect(Self.shown(host).project == "demo-a")

        model.page = Self.page([Self.session("b", ago: 3), Self.session("c", ago: 30)])
        Host.settle()
        #expect(Self.shown(host).project == "demo-b")
        #expect(Self.shown(host).selected == ["tickets.session.b"])
    }

    @Test("資料更新時右邊的捲動位置不跳")
    func updatesKeepScroll() throws {
        let model = Model(Self.page([Self.session("a", ago: 10, count: 40)]))
        let host = Host(Wrapper(model: model), size: Self.wide)
        defer { host.close() }
        let scroll = try #require(host.views(NSScrollView.self)
            .max { $0.frame.width < $1.frame.width })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        Host.settle()
        let before = scroll.contentView.bounds.origin.y
        #expect(before > 300)

        model.page = Self.page([Self.session("a", ago: 10, count: 41)])
        Host.settle()
        let after = try #require(host.views(NSScrollView.self)
            .max { $0.frame.width < $1.frame.width })
        #expect(after === scroll)
        #expect(abs(after.contentView.bounds.origin.y - before) < 1)
    }

    @Test("窄視窗收掉模型與 token，工單的線還在")
    func narrowDropsColumns() {
        let page = Self.page([Self.session("a", ago: 10)])
        for (size, full) in [(Self.wide, true), (Self.narrow, false)] {
            let host = Host(TicketsPageView(page: page, state: .ready), size: size)
            defer { host.close() }
            #expect(host.ids.contains("tickets.header.model") == full)
            #expect(host.ids.contains("tickets.header.token") == full)
            #expect(host.ids.contains("tickets.header.time"))
            #expect(host.ids.contains("tickets.line.a0"))
        }
    }

    @Test("每張工單唸一句；圖例與舊紀錄說明照畫面上有的")
    func linesLegendAndNote() {
        let old = Host(TicketsPageView(
            page: Self.page([Self.session("a", ago: 10, minutes: nil)]), state: .ready),
            size: Self.wide)
        defer { old.close() }
        #expect(Self.spoken(old)["tickets.line.a0"] == "範例工單 a0，完成，不知道花多久，10 次呼叫")
        #expect(old.ids.filter { $0.hasPrefix("tickets.legend.") }.sorted()
                == ["tickets.legend.completed", "tickets.legend.startOnly"])
        #expect(old.ids.contains("tickets.timeline.missingEnd"))
        #expect(!old.ids.contains("tickets.boardMissing"))

        let timed = Host(TicketsPageView(
            page: Self.page([Self.session("a", ago: 10)]), state: .noBoard), size: Self.wide)
        defer { timed.close() }
        #expect(timed.ids.filter { $0.hasPrefix("tickets.legend.") } == ["tickets.legend.completed"])
        #expect(!timed.ids.contains("tickets.timeline.missingEnd"))
        #expect(timed.ids.contains("tickets.boardMissing"))
    }

    @Test("左欄每一列唸得出時間與還在跑；token 只是下限時格子寫「至少」")
    func sidebarAndTiles() {
        var running = TicketsLayoutTests.session("a", [
            TicketsLayoutTests.ticket("1", .running, ago: 4, minutes: nil, tokens: 30_000),
            TicketsLayoutTests.ticket("2", .completed, ago: 9, minutes: 2, tokens: nil),
        ])
        running.branch = "feat/sample"
        let page = Self.page([running, Self.session("b", ago: 50)])
        let host = Host(TicketsPageView(page: page, state: .ready), size: Self.wide)
        defer { host.close() }
        let spoken = Self.spoken(host)
        #expect(spoken["tickets.session.a"]?.contains("還在跑") == true)
        #expect(spoken["tickets.session.a"]?.hasSuffix(page.rows[0].timeText) == true)
        #expect(spoken["tickets.session.b"]?.contains("還在跑") == false)
        #expect(spoken["tickets.session.b"]?.hasSuffix(page.rows[1].timeText) == true)
        #expect(spoken["tickets.tile.tokens"] == "工單 token，至少 3 萬")
    }

    @Test("單位傳得到上面的 token 格與時間軸右邊那一欄")
    func unitReachesTheTileAndTheColumn() throws {
        let page = Self.page([TicketsLayoutTests.session("a", [
            TicketsLayoutTests.ticket("1", .completed, ago: 9, minutes: 2, tokens: 64_290_000),
        ])])
        /// 只留右緣那一欄、四格以下的部分：裡面會變的只有每張工單的 token 字。
        func column(_ unit: TokenUnit) throws -> (tile: String?, column: Data) {
            let host = Host(TicketsPageView(page: page, state: .ready, unit: unit), size: Self.wide)
            defer { host.close() }
            let rep = try #require(NSBitmapImageRep(data: try host.picture()))
            let scale = CGFloat(rep.pixelsWide) / Self.wide.width
            let area = CGRect(x: (Self.wide.width - 110) * scale, y: 130 * scale,
                              width: 110 * scale, height: 160 * scale)
            let part = NSBitmapImageRep(cgImage: try #require(rep.cgImage?.cropping(to: area)))
            return (Self.spoken(host)["tickets.tile.tokens"],
                    try #require(part.representation(using: .png, properties: [:])))
        }
        let wan = try column(.wanYi), again = try column(.wanYi), kmb = try column(.kmb)
        #expect(wan.tile == "工單 token，6,429 萬")
        #expect(kmb.tile == "工單 token，64.3M")
        #expect(wan.column == again.column, "同一套單位畫兩次要一樣，下一行的比較才算數")
        #expect(wan.column != kmb.column, "時間軸那一欄沒跟著換")
    }

    @Test("換到另一個 session 從頭看起")
    func switchingScrollsToTop() throws {
        let page = Self.page([Self.session("a", ago: 10, count: 40),
                              Self.session("b", ago: 200, count: 40)])
        let host = Host(TicketsPageView(page: page, state: .ready), size: Self.wide)
        defer { host.close() }
        func detailScroll() throws -> NSScrollView {
            try #require(host.views(NSScrollView.self).max { $0.frame.width < $1.frame.width })
        }
        let scroll = try detailScroll()
        let top = scroll.contentView.bounds.origin.y
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top + 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        Host.settle()
        #expect(try detailScroll().contentView.bounds.origin.y > top + 300)

        #expect(host.press("tickets.session.b"))
        Host.settle()
        #expect(abs(try detailScroll().contentView.bounds.origin.y - top) < 1)
    }

    @Test("合成情境每一個都建得出來，名單外的回 nil")
    func demoScenarios() throws {
        for name in TicketsDemo.names { _ = try #require(TicketsDemo.scenario(name)) }
        #expect(TicketsDemo.scenario("nope") == nil)
        func lines(_ name: String) throws -> [BoardLine] {
            let demo = try #require(TicketsDemo.scenario(name))
            let page = try #require(demo.page)
            let id = try #require(demo.selected)
            let detail = try #require(page.detail(
                sessionId: id, plot: BoardPlot(width: 400, labelWidth: 30)))
            return detail.batches.flatMap(\.lines)
        }
        #expect(try lines("ten").count == 10)
        #expect(try lines("few").count == 3)
        #expect(try lines("many").count == 55)
        #expect(try lines("unknown").allSatisfy { $0.end == nil })
    }
}
