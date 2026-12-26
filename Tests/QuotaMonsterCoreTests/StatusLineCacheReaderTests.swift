import Testing
import Foundation
@testable import QuotaMonsterCore

/// tee 寫出來的快取是 Claude Code 餵給 statusLine 的 payload 原文。
/// 這組測試釘住的規則有兩個獨立來源互相對過帳：官方文件
/// （code.claude.com/docs/en/statusline）與 v2.1.276 二進位檔的 `U$o` payload builder，
/// 而 `Fixtures/statusline/live.json` 本身就是實機跑出來、去識別化過的真實 payload。
///
/// 最容易寫錯、而且錯了不會報錯的三件事：
///   - `resets_at` 在這裡是 **Unix epoch 秒**（`~/.claude.json` 那邊是 ISO-8601 字串）
///   - `rate_limits.*.used_percentage` 是**浮點**（二進位 `wQe` = `Math.round(t*1000)/10`），
///     `context_window.used_percentage` 卻是**整數**（`yVt` 的 `Math.round`）
///   - 窗口的 `resets_at` 一過，Claude Code 直接把整個窗口從 payload 拿掉
///     （二進位 `MSn` 過濾），所以**缺席 ≠ 0%**
@Suite("StatusLineCacheReader")
struct StatusLineCacheReaderTests {

    let reader = StatusLineCacheReader()

    func read(_ fixtures: [String], age: TimeInterval = 30) throws -> [StatusLinePayload] {
        let dir = try Fixture.statuslineDirectory(fixtures, age: age)
        return reader.read(directory: dir, now: Fixture.now)
    }

    func one(_ fixture: String, age: TimeInterval = 30) throws -> StatusLinePayload {
        try #require(try read([fixture], age: age).first)
    }

    // ── 額度窗口 ──────────────────────────────────────────────────

    @Test("真實 payload 的兩個窗口都讀得出來")
    func realPayloadYieldsBothWindows() throws {
        let p = try one("live")
        #expect(p.fiveHour?.percent == 9)
        #expect(p.sevenDay?.percent == 42)
        #expect(p.sessionId == "11111111-1111-4111-8111-111111111111")
    }

    @Test("resets_at 是 epoch 秒，不是毫秒也不是 ISO-8601")
    func resetsAtIsEpochSeconds() throws {
        let p = try one("live")
        let reset = try #require(p.fiveHour?.resetsAt)
        #expect(abs(reset.timeIntervalSince1970 - 1_789_667_200) < 0.001)
    }

    @Test("used_percentage 是浮點，30.6 要四捨五入成 31 而不是截成 30")
    func fractionalPercentIsRoundedNotTruncated() throws {
        let p = try one("fractional")
        #expect(p.fiveHour?.percent == 31)
        #expect(p.sevenDay?.percent == 41)
    }

    @Test("整個 rate_limits 缺席時兩個窗口都是 nil，絕不可以是 0")
    func absentRateLimitsAreNilNotZero() throws {
        let p = try one("no_rate_limits")
        #expect(p.fiveHour == nil)
        #expect(p.sevenDay == nil)
    }

    @Test("Claude Code 已經丟掉的窗口，我們不可以無中生有")
    func droppedWindowStaysDropped() throws {
        let p = try one("window_dropped")
        #expect(p.fiveHour == nil)
        #expect(p.sevenDay?.percent == 42)
    }

    @Test("resets_at 已經過去的窗口回 nil —— 那是一個不存在的窗口的數字")
    func windowWhoseResetPassedIsDropped() throws {
        let p = try one("reset_passed")
        #expect(p.fiveHour == nil)
        #expect(p.sevenDay?.percent == 42)
    }

    @Test("gateway 才有的 spend_limit 也要讀得出來")
    func spendLimitWindowIsParsed() throws {
        let p = try one("spend_limit")
        #expect(p.spendLimit?.percent == 63)
    }

    // ── context 壓力 ──────────────────────────────────────────────

    @Test("context 的 used_percentage 是整數，連同視窗大小一起讀出")
    func contextPressureIsParsed() throws {
        let p = try one("live")
        #expect(p.contextUsedPercent == 27)
        #expect(p.contextWindowSize == 1_000_000)
        #expect(p.totalInputTokens == 274_547)
    }

    @Test("/compact 之後 context 是 null，那與 0% 是兩回事")
    func nullContextIsNilNotZero() throws {
        let p = try one("null_context")
        #expect(p.contextUsedPercent == nil)
        #expect(p.contextWindowSize == 1_000_000)
    }

    @Test("連 context_window 都沒有時仍然是一筆合法的 payload")
    func minimalPayloadStillParses() throws {
        let p = try one("minimal")
        #expect(p.sessionId == "11111111-1111-4111-8111-111111111111")
        #expect(p.contextUsedPercent == nil)
        #expect(p.fiveHour == nil)
    }

    // ── 目錄掃描的規矩 ────────────────────────────────────────────

    @Test("未來版本新增的鍵不可造成解析失敗")
    func unknownKeysAreHarmless() throws {
        let p = try one("unknown_keys")
        #expect(p.fiveHour?.percent == 9)
        #expect(p.sevenDay?.percent == 42)
    }

    @Test("讀到 0 bytes 要跳過，不可丟錯 —— 那是寫入中的正常現象")
    func zeroByteFileIsSkipped() throws {
        let payloads = try read(["live", "zero_bytes"])
        #expect(payloads.count == 1)
    }

    @Test("截斷的 JSON 要跳過，不可丟錯 —— SIGKILL 會留下這種東西")
    func truncatedFileIsSkipped() throws {
        let payloads = try read(["live", "truncated"])
        #expect(payloads.count == 1)
    }

    @Test("以點開頭的檔案要略過 —— .tmp.* 是寫到一半的暫存檔")
    func dotFilesAreSkipped() throws {
        let dir = try Fixture.statuslineDirectory([
            (fixture: "live", filename: "live.json", age: 30),
            (fixture: "other_session", filename: ".tmp.4242", age: 5),
        ])
        let payloads = reader.read(directory: dir, now: Fixture.now)
        #expect(payloads.count == 1)
        #expect(payloads.first?.sessionId == "11111111-1111-4111-8111-111111111111")
    }

    @Test("不是 .json 的檔案要略過")
    func nonJSONFilesAreSkipped() throws {
        let dir = try Fixture.statuslineDirectory([
            (fixture: "live", filename: "live.json", age: 30),
            (fixture: "other_session", filename: "notes.txt", age: 5),
        ])
        #expect(reader.read(directory: dir, now: Fixture.now).count == 1)
    }

    @Test("目錄不存在時回空陣列，不丟錯")
    func missingDirectoryYieldsEmpty() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-does-not-exist-\(UUID().uuidString)")
        #expect(reader.read(directory: dir, now: Fixture.now).isEmpty)
    }

    @Test("擷取時間來自檔案 mtime —— payload 裡沒有時間戳")
    func capturedAtComesFromFileModificationDate() throws {
        let p = try one("live", age: 120)
        #expect(abs(p.capturedAt.timeIntervalSince(Fixture.now) + 120) < 1)
    }

    // ── 年紀錨點 ──────────────────────────────────────────────────

    /// 拿 `live.json` 加上一段 `prompt_cache`，檔案時間設成 `age` 秒前。
    /// 形狀〔實測 2026-12-26〕：`expires_at` 是 epoch 秒的整數、`ttl` 是字串；數值是編的。
    func read(promptCache: Any?, age: TimeInterval = 30) throws -> StatusLinePayload {
        let dir = try Fixture.statuslineDirectory([])
        let src = try Fixture.url("statusline/live.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as! [String: Any]
        obj["prompt_cache"] = promptCache
        let dst = dir.appendingPathComponent("anchor.json")
        try JSONSerialization.data(withJSONObject: obj).write(to: dst)
        try FileManager.default.setAttributes(
            [.modificationDate: Fixture.now.addingTimeInterval(-age)], ofItemAtPath: dst.path)
        return try #require(reader.read(directory: dir, now: Fixture.now).first)
    }

    static let nowSeconds = 1_789_660_000

    @Test("年紀錨點 = expires_at − ttl，兩種 ttl 都要認得")
    func anchorIsExpiryMinusTTL() throws {
        let hour = try read(promptCache: ["expires_at": Self.nowSeconds + 3000, "ttl": "1h"])
        #expect(hour.numbersAnchoredAt == Fixture.now.addingTimeInterval(-600))

        let five = try read(promptCache: ["expires_at": Self.nowSeconds + 100, "ttl": "5m"])
        #expect(five.numbersAnchoredAt == Fixture.now.addingTimeInterval(-200))
    }

    // `expires_at` = now + 3600、ttl 1h → 錨點就是 now；檔案時間是 `age` 秒前。
    // 晚超過 1 秒一律不收：數字不可能比寫下它的檔案還晚量到。
    @Test("錨點晚於檔案時間超過 1 秒 → 這個時間戳是壞的，回 nil，不夾成「跟檔案一樣新」",
          arguments: [TimeInterval(2), 120, 3601, 7200])
    func anchorLaterThanTheFileIsUnknown(age: TimeInterval) throws {
        let p = try read(promptCache: ["expires_at": Self.nowSeconds + 3600, "ttl": "1h"], age: age)
        #expect(p.numbersAnchoredAt == nil)
    }

    // `expires_at` 進位到整秒，剛收到回應就寫檔的話，算出來的錨點可能比檔案晚不到 1 秒。
    @Test("錨點晚於檔案時間不超過 1 秒 → 夾到檔案時間（整秒進位的誤差）")
    func anchorWithinRoundingIsClampedToTheFileTime() throws {
        let p = try read(promptCache: ["expires_at": Self.nowSeconds + 3600, "ttl": "1h"], age: 1)
        #expect(p.numbersAnchoredAt == p.capturedAt)
    }

    @Test("錨點剛好等於檔案時間仍然算數")
    func anchorAtCaptureTimeIsKept() throws {
        let p = try read(promptCache: ["expires_at": Self.nowSeconds + 3600, "ttl": "1h"], age: 0)
        #expect(p.numbersAnchoredAt == p.capturedAt)
    }

    @Test("prompt_cache 不在或欄位不全時錨點是 nil —— 不知道，不是檔案時間")
    func incompletePromptCacheHasNoAnchor() throws {
        let expires = Self.nowSeconds + 3000
        let cases: [Any?] = [
            nil,
            NSNull(),
            ["ttl": "1h"],
            ["expires_at": expires],
            ["expires_at": "\(expires)", "ttl": "1h"],
            ["expires_at": expires, "ttl": "2w"],
            ["expires_at": expires, "ttl": 3600],
            // 毫秒被當成秒：夾到檔案時間的話它會變成「剛更新」。
            ["expires_at": expires * 1000, "ttl": "1h"],
        ]
        for promptCache in cases {
            let p = try read(promptCache: promptCache)
            #expect(p.numbersAnchoredAt == nil, "\(String(describing: promptCache))")
        }
    }

    // ── 「提過 five_hour」與「完全沒有」──────────────────────────

    /// 拿 `live.json` 換掉 `five_hour`（nil ＝ 整個鍵拿掉），`seven_day` 照舊，
    /// 另外補一段 10 分鐘前的 `prompt_cache`。
    func read(fiveHour: Any?) throws -> StatusLinePayload {
        let dir = try Fixture.statuslineDirectory([])
        let src = try Fixture.url("statusline/live.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as! [String: Any]
        var limits = obj["rate_limits"] as! [String: Any]
        limits["five_hour"] = fiveHour
        obj["rate_limits"] = limits
        obj["prompt_cache"] = ["expires_at": Self.nowSeconds + 3000, "ttl": "1h"]
        let dst = dir.appendingPathComponent("five.json")
        try JSONSerialization.data(withJSONObject: obj).write(to: dst)
        try FileManager.default.setAttributes(
            [.modificationDate: Fixture.now.addingTimeInterval(-30)], ofItemAtPath: dst.path)
        return try #require(reader.read(directory: dir, now: Fixture.now).first)
    }

    func hasNoFiveHourWindow(_ p: StatusLinePayload) throws -> Bool {
        try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [p], witnessed: [:],
            now: Fixture.now)).snapshot.hasNoFiveHourWindow
    }

    @Test("窗口剛重置：檔案裡的 five_hour 過期了，不可以變成「這個帳號沒有 5 小時窗口」")
    func lapsedFiveHourIsNotAMissingWindow() throws {
        let p = try read(fiveHour: ["used_percentage": 80, "resets_at": Self.nowSeconds - 60])
        #expect(p.fiveHour == nil)
        #expect(p.fiveHourDropped)
        #expect(try hasNoFiveHourWindow(p) == false)
    }

    @Test("five_hour 在但讀不懂（型別改了、null）也算提過")
    func unreadableFiveHourIsStillMentioned() throws {
        let cases: [Any] = [["used_percentage": "80"], NSNull()]
        for five in cases {
            let p = try read(fiveHour: five)
            #expect(p.fiveHourDropped, "\(five)")
            #expect(try hasNoFiveHourWindow(p) == false, "\(five)")
        }
    }

    @Test("完全沒有 five_hour 的鍵、或讀得出來的，都不算被丟掉")
    func absentOrLiveFiveHourIsNotDropped() throws {
        let absent = try read(fiveHour: nil)
        #expect(absent.fiveHourDropped == false)
        #expect(try hasNoFiveHourWindow(absent))

        let live = try read(fiveHour: ["used_percentage": 9, "resets_at": Self.nowSeconds + 7200])
        #expect(live.fiveHour?.percent == 9)
        #expect(live.fiveHourDropped == false)
    }

    @Test("多個 session 各自是一筆，context 壓力不會互相汙染")
    func eachSessionIsItsOwnPayload() throws {
        let payloads = try read(["live", "other_session"])
        #expect(payloads.count == 2)
        let byId = Dictionary(uniqueKeysWithValues: payloads.map { ($0.sessionId ?? "", $0) })
        #expect(byId["11111111-1111-4111-8111-111111111111"]?.contextUsedPercent == 27)
        #expect(byId["11111111-1111-4111-8111-111111111112"]?.contextUsedPercent == 71)
    }

    // ── code review 補的：荒謬輸入不可以讓 app 當掉或說謊 ──────────

    @Test("荒謬的百分比不可以讓整個 app 當掉 —— Int(Double) 超出範圍會 trap")
    func absurdPercentDoesNotTrap() throws {
        let p = try one("absurd_percent")
        // 1e20 不是一個百分比。要嘛夾住，要嘛當成沒讀數，就是不可以 trap。
        if let five = p.fiveHour { #expect(five.percent <= 1000) }
        // 負的百分比一樣不是讀數
        #expect(p.sevenDay == nil)
    }

    @Test("百分比是字串而不是數字時回 nil，不可以生出一個假的數字")
    func stringPercentIsNotANumber() throws {
        let p = try one("string_percent")
        #expect(p.fiveHour == nil)
    }

    @Test("resets_at 遠在一年以後的視為不合理 —— 二進位 MSn 的上界我們也要實作")
    func absurdlyFarResetIsRejected() throws {
        let p = try one("far_future_reset")
        #expect(p.fiveHour == nil)
        #expect(p.sevenDay?.percent == 42)
    }

    @Test("resets_at 剛好等於現在就算已經重置")
    func resetExactlyNowCountsAsPassed() throws {
        let dir = try Fixture.statuslineDirectory([])
        let src = try Fixture.url("statusline/live.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as! [String: Any]
        var limits = obj["rate_limits"] as! [String: Any]
        limits["five_hour"] = ["used_percentage": 9,
                               "resets_at": Fixture.now.timeIntervalSince1970]
        obj["rate_limits"] = limits
        let dst = dir.appendingPathComponent("boundary.json")
        try JSONSerialization.data(withJSONObject: obj).write(to: dst)

        let p = try #require(reader.read(directory: dir, now: Fixture.now).first)
        #expect(p.fiveHour == nil)
    }

    @Test("mtime 在未來的檔案，擷取時間要夾到現在 —— 否則它永遠是「剛更新」")
    func futureModificationDateIsClampedToNow() throws {
        let p = try one("live", age: -3600)          // 一小時後
        #expect(p.capturedAt <= Fixture.now)
    }

    @Test("以點開頭但副檔名是 .json 的檔案也要略過")
    func dotFileEndingInJSONIsAlsoSkipped() throws {
        // 原本的測試用 .tmp.4242 —— 它不是 .json，所以就算把開頭是點的判斷拿掉也會通過。
        // 這個案例讓那條判斷成為唯一能救它的東西。
        let dir = try Fixture.statuslineDirectory([
            (fixture: "live", filename: "live.json", age: 30),
            (fixture: "other_session", filename: ".hidden.json", age: 5),
        ])
        let payloads = reader.read(directory: dir, now: Fixture.now)
        #expect(payloads.count == 1)
        #expect(payloads.first?.sessionId == "11111111-1111-4111-8111-111111111111")
    }

    @Test("沒有 session_id 的 payload 仍然收下 —— 額度是帳號層級的，與 session 無關")
    func payloadWithoutSessionIdIsStillUsable() throws {
        let dir = try Fixture.statuslineDirectory([])
        let src = try Fixture.url("statusline/live.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as! [String: Any]
        obj.removeValue(forKey: "session_id")
        let dst = dir.appendingPathComponent("_unkeyed.json")
        try JSONSerialization.data(withJSONObject: obj).write(to: dst)
        try FileManager.default.setAttributes([.modificationDate: Fixture.now],
                                              ofItemAtPath: dst.path)

        let p = try #require(reader.read(directory: dir, now: Fixture.now).first)
        #expect(p.sessionId == nil)
        #expect(p.fiveHour?.percent == 9)
    }
}
