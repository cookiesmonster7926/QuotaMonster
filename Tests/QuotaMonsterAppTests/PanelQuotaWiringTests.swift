import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 額度區與表頭接到哪一份值上。Core 算得對不代表畫面問了它。
///
/// session、數字、時間全部是編的；家目錄是暫存目錄。
@Suite("面板 — 額度與表頭的接線")
@MainActor
struct PanelQuotaWiringTests {

    func tempHome() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-quota-\(UUID().uuidString)")
    }

    // ── 畫出來的像素 ───────────────────────────────────────────

    /// 不讀任何真資料的面板狀態：空的家目錄 + 一筆合成的額度讀數。
    func store(_ usage: UsageSnapshot, style: PanelStyle) -> DataStore {
        let store = DataStore(home: tempHome())
        var p = store.preferences
        p.panelStyle = style
        store.setPreferences(p, persist: false)
        store.refresh()
        store.seedSyntheticUsage(usage)
        return store
    }

    /// 兩個窗口的讀數。`hasNoFiveHourWindow` 為 false 而 `fiveHour` 是 nil ＝「不知道」，畫「—」。
    func usage(noFiveHour: Bool, five: Int? = nil, seven: Int = 61) -> UsageSnapshot {
        let now = Date(timeIntervalSince1970: 2_000_000)
        return UsageSnapshot(
            fiveHour: five.map { UsageWindow(percent: $0, resetsAt: now) },
            sevenDay: UsageWindow(percent: seven, resetsAt: now),
            perModel: [:], freshness: .live, fetchedAt: now,
            hasNoFiveHourWindow: noFiveHour)
    }

    /// 把 view 畫成 RGBA 像素，只留 `crop`（pt，左上角為原點）那一塊。
    func pixels(_ view: some View, crop: CGRect) throws -> Data {
        let renderer = ImageRenderer(
            content: view.background(Color.black).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let area = CGRect(x: crop.minX * 2, y: crop.minY * 2,
                          width: crop.width * 2, height: crop.height * 2)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let part = try #require(image.cropping(to: area))
        let context = try #require(CGContext(
            data: nil, width: part.width, height: part.height, bitsPerComponent: 8,
            bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        let bytes = try #require(context.data)
        return Data(bytes: bytes, count: part.width * part.height * 4)
    }

    /// 同一張畫面。不比到位元組：〔實測〕同樣的輸入畫兩次，進度條端點的反鋸齒會有
    /// 幾個像素差 1（滿格 255）。容許到 8；一欄、一個數字的差別遠大於它。
    func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 8 }
    }

    /// 完整版面的額度區。不畫整張面板的理由見 `PanelView.quota`。
    func full(_ usage: UsageSnapshot) throws -> Data {
        try pixels(PanelView(store: store(usage, style: .full)).quota
                    .frame(width: 380, height: 500, alignment: .top),
                   crop: CGRect(x: 0, y: 0, width: 380, height: 500))
    }

    /// 簡易版面**只取標記右邊的讀數欄**：左邊那顆標記本來就會照窗口清單畫弧，
    /// 整張比的話，讀數寫死兩格也看得出「不一樣」。標記佔 16 + 132 pt，欄距 16pt。
    func readouts(_ usage: UsageSnapshot) throws -> Data {
        let body = SimplePanelBody(store: store(usage, style: .simple), onDark: true,
                                   counts: PanelSections([]), listState: PanelListState(),
                                   select: { _ in })
            .frame(width: 380, height: 260, alignment: .top)
        return try pixels(body, crop: CGRect(x: 164, y: 0, width: 216, height: 180))
    }

    @Test("沒有 5 小時窗口時，完整版面少畫那一欄（不是畫「—」）")
    func theFullPanelFollowsTheBoard() throws {
        let noWindow = try full(usage(noFiveHour: true))
        let unknown = try full(usage(noFiveHour: false))
        #expect(!same(noWindow, unknown))
        // 那一欄整個不畫：就算手上有一個 5 小時的數字，畫面也一樣。
        // （只比上面那一句不夠 —— 寫死兩欄的版本，兩張圖仍然可能不同。）
        #expect(same(try full(usage(noFiveHour: true, five: 37)), noWindow))
        // 對照：剩下那一欄畫的是 7 天；有窗口時 5 小時的數字看得到。
        #expect(!same(try full(usage(noFiveHour: true, seven: 12)), noWindow))
        #expect(!same(try full(usage(noFiveHour: false, five: 37)), unknown))
    }

    @Test("沒有 5 小時窗口時，簡易版面少畫那一格（不是畫「—」）")
    func theSimplePanelFollowsTheBoard() throws {
        let noWindow = try readouts(usage(noFiveHour: true))
        let unknown = try readouts(usage(noFiveHour: false))
        #expect(!same(noWindow, unknown))
        #expect(same(try readouts(usage(noFiveHour: true, five: 37)), noWindow))
        #expect(!same(try readouts(usage(noFiveHour: true, seven: 12)), noWindow))
        #expect(!same(try readouts(usage(noFiveHour: false, five: 37)), unknown))
    }

    // ── 表頭的 NEEDS YOU 用即時的數字 ──────────────────────────

    /// 完整版面最上面那一列。
    func header(items: [SessionListItem], openedWith: [SessionListItem]?) throws -> Data {
        let state = PanelListState()
        if let openedWith { state.open(with: openedWith) }
        state.synthetic = items
        // 固定外框、靠上對齊，裁切的座標才不會跟著清單高度跑。表頭不吃額度讀數。
        return try pixels(
            PanelView(store: store(usage(noFiveHour: false, five: 37), style: .full),
                      listState: state, offscreen: true)
                .frame(width: 380, height: 900, alignment: .top),
            crop: CGRect(x: 0, y: 0, width: 380, height: 56))
    }

    @Test("面板開著時有人開始等你：表頭的 NEEDS YOU 立刻跟著變，不用凍住的那一份")
    func theHeaderCountsNowNotTheFrozenSections() throws {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let before = try #require(DemoSections.items("calm", now: now))
        let after = try #require(DemoSections.items("mixed", now: now))
        // 前提：凍住的那一份比現在少。
        let state = PanelListState()
        state.open(with: before)
        state.synthetic = after
        let model = SessionListModel(store: DataStore(home: tempHome()), state: state)
        #expect(model.sections.needsYou.count < model.current.needsYou.count)

        let opened = try header(items: after, openedWith: before)
        let fresh = try header(items: after, openedWith: nil)
        #expect(same(opened, fresh))
        // 對照：裁下來的那一塊看得到這個數字 —— 拿掉一個要你決定的標記就不一樣。
        var one = after
        let asking = try #require(one.firstIndex { $0.headline?.kind == .decide })
        one[asking].headline = nil
        #expect(!same(try header(items: one, openedWith: nil), fresh))
    }

    // ── 燒量的「現在」 ─────────────────────────────────────────

    /// 讀數的年紀停在 25 分鐘前，快取檔剛剛才重寫；歷史的最後一點也在 25 分鐘前。
    @Test("閒置 25 分鐘：面板拿到的展望沒有最近燒量，投射照讀數的時間算")
    func theShippedOutlookAsksAboutNow() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let start = Date()
        let t = Int(start.timeIntervalSince1970)
        let anchor = t - 25 * 60

        let dir = StatusLineCacheReader.defaultDirectory(home: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = """
        {"session_id":"fake-idle",
         "prompt_cache":{"expires_at":\(anchor + 3600),"ttl":"1h"},
         "rate_limits":{"five_hour":{"used_percentage":46,"resets_at":\(t + 2 * 3600)},
                        "seven_day":{"used_percentage":11,"resets_at":\(t + 3 * 86400)}}}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("fake-idle.json"))

        let history = UsageHistory.defaultURL(home: home)
        for i in 0..<14 {
            let sample = UsageSample(
                at: Date(timeIntervalSince1970: TimeInterval(anchor - (13 - i) * 180)),
                fiveHour: 20 + i * 2, sevenDay: 11)
            #expect(UsageHistory().append(sample, to: history))
        }

        let store = DataStore(home: home)
        store.refresh()

        let outlook = try #require(store.fiveHourOutlook)
        // 投射的分母停在量到那個百分比的時刻：窗口 t-3h 開始、讀數在 t-25 分。
        // 接成 `lastRefresh` 的話這裡是整整 3 小時。
        let expected: TimeInterval = 9300  // 3 小時減 25 分
        #expect(abs(outlook.projection.elapsed - expected) < 5)
        guard case .refused(.staleTail(let staleness)) = outlook.burn else {
            Issue.record("應該是 staleTail，實際是 \(outlook.burn)")
            return
        }
        #expect(abs(staleness - 25 * 60) < 5)
    }
}
