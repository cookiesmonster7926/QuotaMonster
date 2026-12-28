import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 面板的用量段：寫什麼字、多高、點哪裡都開得了。數字全部是編的；視窗放在螢幕外。
@Suite("面板的用量段", .serialized)
@MainActor
struct PanelUsageSectionTests {

    static func summary(_ unit: TokenUnit = .wanYi) -> UsagePanelSummary {
        UsagePanelSummary(hasRecords: true, today: 64_290_000,
                          todayText: TokenFormat.count(64_290_000, unit: unit),
                          week: 3_820_000_000, weekText: TokenFormat.count(3_820_000_000, unit: unit),
                          bars: [nil, nil, 0, 0.25, 0.5, 1, 0.3, 0, 0.6, 0.4, 0.8, 0.2, 0.9, 0.1])
    }

    static let noRecords = UsagePanelSummary(hasRecords: false, today: nil, todayText: "—",
                                             week: nil, weekText: "—",
                                             bars: [Double?](repeating: nil, count: 14))

    static let statuses: [UsagePageStatus] = [
        .preparing, .ready, .stale(reason: "讀寫失敗"), .unavailable(reason: "帳本位置不對"), .logsMissing,
    ]

    typealias Content = PanelUsageContent

    // ── 寫什麼 ─────────────────────────────────────────────────

    @Test("有資料：數字與長條照給的，不多話")
    func ready() {
        let c = Content(summary: Self.summary(), status: .ready)
        #expect(c.todayText == "6,429 萬")
        #expect(c.weekText == "38.2 億")
        #expect(c.bars == Self.summary().bars)
        #expect(c.note == nil)
    }

    @Test("準備中與讀不到：就算手上有數字也畫「—」、不畫長條，並說原因")
    func nothingToShow() {
        let cases: [(UsagePageStatus, String)] = [
            (.preparing, "第一次整理中"), (.unavailable(reason: "帳本位置不對"), "讀不到：帳本位置不對"),
        ]
        for (status, note) in cases {
            for summary in [nil, Self.summary()] {
                let c = Content(summary: summary, status: status)
                #expect(c.todayText == "—", "\(status)")
                #expect(c.weekText == "—", "\(status)")
                #expect(c.bars.isEmpty, "\(status)")
                #expect(c.note == note)
            }
        }
    }

    @Test("資料是舊的與找不到資料夾：有舊數字就照畫，註明是舊的；沒有就「—」")
    func old() {
        let cases: [(UsagePageStatus, String, String)] = [
            (.stale(reason: "讀寫失敗"), "資料是舊的：讀寫失敗", "讀不到：讀寫失敗"),
            (.logsMissing, "找不到紀錄資料夾，資料是舊的", "找不到紀錄資料夾"),
        ]
        for (status, withData, without) in cases {
            let c = Content(summary: Self.summary(), status: status)
            #expect(c.todayText == "6,429 萬")
            #expect(c.weekText == "38.2 億")
            #expect(c.bars == Self.summary().bars)
            #expect(c.note == withData)
            for summary in [nil, Self.noRecords] {
                let empty = Content(summary: summary, status: status)
                #expect(empty.todayText == "—")
                #expect(empty.weekText == "—")
                #expect(empty.note == without)
            }
        }
    }

    @Test("整理好了但一筆都沒有：「—」，不是 0")
    func emptyBook() {
        for summary in [nil, Self.noRecords] {
            let c = Content(summary: summary, status: .ready)
            #expect(c.todayText == "—")
            #expect(c.weekText == "—")
            #expect(c.bars.compactMap { $0 }.isEmpty)
            #expect(c.note == "還沒有紀錄")
        }
    }

    @Test("念出來的話：今天、這 7 天、原因；不知道的說沒有資料")
    func spoken() {
        #expect(Content(summary: Self.summary(), status: .ready).spoken
                == "用量，今天 6,429 萬 token，這 7 天 38.2 億 token")
        #expect(Content(summary: Self.summary(.kmb), status: .stale(reason: "讀寫失敗")).spoken
                == "用量，今天 64.3M token，這 7 天 3.8B token，資料是舊的：讀寫失敗")
        #expect(Content(summary: nil, status: .preparing).spoken
                == "用量，今天沒有資料，這 7 天沒有資料，第一次整理中")
    }

    // ── 長條 ───────────────────────────────────────────────────

    @Test("長條：還沒開始記的不畫，0 是貼底的細線，最高滿格")
    func bars() throws {
        let rect = CGRect(x: 10, y: 5, width: PanelUsageBars.width, height: 30)
        let drawn = PanelUsageBars.rects([nil, 0, 0.5, 1], in: rect)
        try #require(drawn.count == 3)
        #expect(drawn[0] == CGRect(x: 20, y: 33.5, width: 7, height: 1.5))
        #expect(drawn[1] == CGRect(x: 30, y: 20, width: 7, height: 15))
        #expect(drawn[2] == CGRect(x: 40, y: 5, width: 7, height: 30))
        // 14 根剛好放滿，最後一根不超出去。
        let full = PanelUsageBars.rects([Double?](repeating: 1, count: 14), in: rect)
        #expect(full.last?.maxX == rect.maxX)
    }

    // ── 高度 ───────────────────────────────────────────────────

    @Test("每一種狀態、兩種單位都一樣高，而且內容放得下")
    func height() {
        #expect(PanelUsageSection.height <= 90)
        var natural: Set<CGFloat> = []
        for unit in TokenUnit.allCases {
            for status in Self.statuses {
                for summary in [nil, Self.noRecords, Self.summary(unit)] {
                    let section = PanelUsageSection(summary: summary, status: status, open: {})
                    let outer = NSHostingView(rootView: section.frame(width: 380)).fittingSize
                    #expect(outer.height == PanelUsageSection.height, "\(status) \(unit)")
                    let inner = NSHostingView(rootView: section.content.frame(width: 380)).fittingSize
                    #expect(inner.height <= PanelUsageSection.height, "\(status) \(unit)")
                    #expect(inner.width == 380)
                    natural.insert(inner.height)
                }
            }
        }
        // 裡面也不隨狀態長高：固定高度只是外框，多出來的一行會被切掉。
        #expect(natural.count == 1, "\(natural)")
    }

    // ── 畫面真的接上了 ─────────────────────────────────────────

    @Test("哪個標題配哪個數字")
    func figures() {
        let c = Content(summary: Self.summary(), status: .ready)
        #expect(c.figures == [.init(title: "今天", value: "6,429 萬"),
                              .init(title: "這 7 天", value: "38.2 億")])
    }

    /// 離屏取圖（左上角起算的像素座標，2x 或 1x 由系統決定）。
    func picture(_ summary: UsagePanelSummary?, _ status: UsagePageStatus) throws -> NSBitmapImageRep {
        let h = SettingsPageTests.Host(
            PanelUsageSection(summary: summary, status: status, open: {}).frame(width: 380))
        defer { h.close() }
        return try #require(NSBitmapImageRep(data: h.picture()))
    }

    /// 長條藍的像素數。
    func blue(_ image: NSBitmapImageRep) -> Int {
        var count = 0
        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.alphaComponent > 0.9 else { continue }
                if c.blueComponent > 0.7, c.redComponent < 0.45 { count += 1 }
            }
        }
        return count
    }

    /// 標題那一列（上面三分之一）每個像素的不透明度。
    func header(_ image: NSBitmapImageRep) -> [CGFloat] {
        (0..<image.pixelsHigh / 3).flatMap { y in
            (0..<image.pixelsWide).map { x in image.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        }
    }

    @Test("畫出來的圖：有長條才有藍；原因寫在標題那一列")
    func drawn() throws {
        let ready = try picture(Self.summary(), .ready)
        #expect(blue(ready) > 500)
        #expect(blue(try picture(Self.summary(), .preparing)) == 0)
        #expect(header(ready) != header(try picture(Self.summary(), .stale(reason: "讀寫失敗"))))
    }

    // ── 按下去 ─────────────────────────────────────────────────

    final class Calls { var opened = 0 }

    @Test("整段是一顆按鈕：念得出數字，按了叫一次閉包")
    func oneButton() {
        for status in Self.statuses {
            let calls = Calls()
            let h = SettingsPageTests.Host(
                PanelUsageSection(summary: Self.summary(), status: status) { calls.opened += 1 }
                    .frame(width: 380))
            defer { h.close() }
            #expect(h.controls.map(\.id) == ["panel.usage"], "\(status)")
            #expect(h.controls.first?.label == Content(summary: Self.summary(), status: status).spoken)
            #expect(h.press("panel.usage"))
            #expect(calls.opened == 1)
        }
    }

    /// 在螢幕外的視窗裡真的按一下滑鼠。座標從左下角起算。
    func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                window.sendEvent(event)
            }
        }
        SettingsPageTests.Host.settle()
    }

    @Test("滑鼠點哪裡都開得了：標題、右上的字、數字、中間空白、長條、邊緣留白")
    func clickAnywhere() {
        let calls = Calls()
        let h = SettingsPageTests.Host(
            PanelUsageSection(summary: Self.summary(), status: .ready) { calls.opened += 1 }
                .frame(width: 380))
        defer { h.close() }
        let top = PanelUsageSection.height
        let points = [NSPoint(x: 40, y: top - 17), NSPoint(x: 340, y: top - 17),
                      NSPoint(x: 40, y: 22), NSPoint(x: 200, y: 30), NSPoint(x: 320, y: 20),
                      NSPoint(x: 3, y: 3), NSPoint(x: 377, y: top - 3)]
        for (index, point) in points.enumerated() {
            click(h.window, at: point)
            #expect(calls.opened == index + 1, "\(point)")
        }
    }
}
