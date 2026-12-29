import Testing
import Foundation
@testable import QuotaMonsterCore

/// ctx 百分比的真分母、token 數、20 萬線。
///
/// 數值全部是編的。形狀來自一個〔實測〕事實：`used_percentage` 的分母是
/// auto-compact 窗口，不是 `context_window_size`。
@Suite("ContextGauge —— 有效窗口、token 數與 20 萬線")
struct ContextWindowTests {

    func gauge(_ percent: Int?, tokens: Int?, size: Int? = 1_000_000) -> ContextGauge? {
        ContextGauge(StatusLinePayload(sessionId: "s1",
                                       capturedAt: Date(timeIntervalSince1970: 0),
                                       numbersAnchoredAt: nil, fiveHourDropped: false,
                                       contextUsedPercent: percent,
                                       contextWindowSize: size,
                                       totalInputTokens: tokens),
                     thresholds: .standard)
    }

    // ── 有效窗口 ────────────────────────────────────────────

    @Test("分母由 token 與百分比反推，不是 context_window_size")
    func derivedNotDeclared() {
        let g = gauge(50, tokens: 200_000)
        #expect(g?.effectiveWindow == 400_000)
        #expect(g?.windowLabel == "40 萬")
    }

    @Test("取整到整數萬：362,000 ÷ 0.89 是 41 萬，不是精確到個位")
    func roundedToTenThousands() {
        // 40 萬不在這個讀數容許的範圍內（362,000 ÷ 40 萬 是 90.5%，會被寫成 91）。
        let g = gauge(89, tokens: 362_000)
        #expect(g?.effectiveWindow == 410_000)
        #expect(g?.windowLabel == "41 萬")
    }

    /// 百分比是整數，所以反推值是一個範圍。範圍裡有整十萬就用它 ——
    /// 否則同一個 40 萬窗口會在 39／40／41 萬之間跳。
    @Test("讀數容許整十萬時用整十萬")
    func snapsToHundredThousandsWhenConsistent() {
        // 顯示 26% 代表真值在 25.5%–26.5%。行末是「若分母是 40 萬，那是百分之幾」。
        #expect(gauge(26, tokens: 102_100)?.effectiveWindow == 400_000)   // 25.5%
        #expect(gauge(26, tokens: 101_000)?.effectiveWindow == 390_000)   // 25.25%：40 萬解釋不通
        #expect(gauge(26, tokens: 105_900)?.effectiveWindow == 400_000)   // 26.475%
        #expect(gauge(26, tokens: 106_500)?.effectiveWindow == 410_000)   // 26.6%：40 萬解釋不通
        #expect(gauge(12, tokens: 124_000)?.effectiveWindow == 1_000_000) // 12.4%
    }

    @Test("百分比 0 → 不知道分母，不退回 context_window_size")
    func zeroPercent() {
        let g = gauge(0, tokens: 3_000)
        #expect(g != nil)
        #expect(g?.effectiveWindow == nil)
        #expect(g?.windowLabel == nil)
        #expect(g?.costLineFraction == nil)
    }

    @Test("百分比 nil → 整行不畫")
    func nilPercent() {
        #expect(gauge(nil, tokens: 100_000) == nil)
    }

    @Test("百分比低於 10 時反推誤差太大 → 不知道；10 起才算")
    func tooCoarseBelowTen() {
        #expect(gauge(9, tokens: 36_000)?.effectiveWindow == nil)
        #expect(gauge(10, tokens: 40_000)?.effectiveWindow == 400_000)
    }

    @Test("token nil → 分母、token 文字、過線與否全部不知道")
    func nilTokens() {
        let g = gauge(89, tokens: nil)
        #expect(g?.percent == 89)
        #expect(g?.usedTokens == nil)
        #expect(g?.effectiveWindow == nil)
        #expect(g?.windowLabel == nil)
        #expect(g?.tokenLabel == nil)
        #expect(g?.costLineFraction == nil)
        #expect(g?.isPastCostLine == nil)
    }

    /// 〔實測，1 例〕剛壓縮完：百分比 0、`total_input_tokens` 0。一次回覆不可能是 0 個
    /// 輸入 token，所以那是「還沒有讀數」。
    @Test("token 0 或負數是「沒有讀數」，不是零")
    func zeroTokens() {
        for t in [0, -5] {
            let g = gauge(1, tokens: t)
            #expect(g != nil)
            #expect(g?.usedTokens == nil)
            #expect(g?.tokenLabel == nil)
            #expect(g?.isPastCostLine == nil)
        }
    }

    @Test("荒謬的 token 數不 trap、不溢位")
    func absurdTokens() {
        let g = gauge(10, tokens: Int.max)
        #expect(g?.effectiveWindow == nil)
        #expect(g?.tokenLabel != nil)
    }

    // ── token 文字 ──────────────────────────────────────────

    @Test("token 寫整數萬、無條件捨去；未滿 1 萬寫「不到 1 萬」")
    func tokenLabel() {
        #expect(gauge(89, tokens: 362_000)?.tokenLabel == "36 萬")
        #expect(gauge(40, tokens: 10_000)?.tokenLabel == "1 萬")
        #expect(gauge(1, tokens: 9_999)?.tokenLabel == "不到 1 萬")
        // 捨去而不是四捨五入：還沒過線的不可以寫成「20 萬」
        #expect(gauge(50, tokens: 199_999)?.tokenLabel == "19 萬")
    }

    // ── 20 萬線 ─────────────────────────────────────────────

    @Test("線的位置＝20 萬 ÷ 有效窗口")
    func costLinePosition() {
        #expect(gauge(50, tokens: 200_000)?.costLineFraction == 0.5)
        #expect(gauge(30, tokens: 300_000)?.costLineFraction == 0.2)
    }

    @Test("有效窗口剛好 20 萬或更小 → 不畫線")
    func noLineWhenWindowTooSmall() {
        let exact = gauge(50, tokens: 100_000)
        #expect(exact?.effectiveWindow == 200_000)
        #expect(exact?.costLineFraction == nil)
        let small = gauge(50, tokens: 80_000)
        #expect(small?.effectiveWindow == 160_000)
        #expect(small?.costLineFraction == nil)
    }

    @Test("過線與否只看 token 數，含等號")
    func pastLine() {
        #expect(ContextGauge.costLineTokens == 200_000)
        #expect(gauge(50, tokens: 199_999)?.isPastCostLine == false)
        #expect(gauge(50, tokens: 200_000)?.isPastCostLine == true)
    }

    /// 〔實測〕壓縮後 `exceeds_200k_tokens` 還是 true。從 JSON 走到畫面值，
    /// 守的是「沒有人拿那個旗標來判斷」。
    @Test("壓縮後旗標仍是 true、token 數低 → 沒有過線")
    func staleExceedsFlagIsIgnored() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-ctx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s1.json")
        let json = """
        {"session_id":"s1","exceeds_200k_tokens":true,
         "context_window":{"context_window_size":1000000,"used_percentage":12,
                           "total_input_tokens":48000}}
        """
        try Data(json.utf8).write(to: url)
        let payload = StatusLineCacheReader.parse(url, now: Date())
        let g = ContextGauge(payload, thresholds: .standard)
        #expect(g?.isPastCostLine == false)
        #expect(g?.effectiveWindow == 400_000)
    }
}
