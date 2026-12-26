import Testing
import Foundation
@testable import QuotaMonsterCore

/// 額度現在有兩個來源，而且它們會吵架：
///   - `~/.claude.json` 的 `cachedUsageUtilization` —— 實測可以 16 小時不更新，
///     而且已經重置的窗口還留在裡面
///   - statusline tee 的快取 —— 跟著 API 回應走，秒級，過期的窗口會被拿掉
///
/// 這組測試釘住的核心決定是：**整筆快照只能有一個來源，不可以東拼西湊。**
/// 兩邊的 five_hour 可能屬於不同的窗口（一邊已重置、一邊還沒），
/// 拼在同一列會產生一組互相矛盾、但看起來完全正常的數字。
@Suite("UsageSourceSelector")
struct UsageSourceSelectorTests {

    let now = Fixture.now

    func claudeJSON(ageSeconds: TimeInterval, five: Int? = 30, seven: Int? = 19) -> UsageSnapshot {
        let fetchedAt = now.addingTimeInterval(-ageSeconds)
        return UsageSnapshot(
            fiveHour: five.map { UsageWindow(percent: $0, resetsAt: now.addingTimeInterval(3600)) },
            sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: now.addingTimeInterval(86400)) },
            perModel: [:],
            freshness: ClaudeJSONUsageReader.freshness(fetchedAt: fetchedAt, now: now),
            fetchedAt: fetchedAt,
            hasNoFiveHourWindow: false)
    }

    /// - Parameters:
    ///   - ageSeconds: 檔案 mtime 是幾秒前。
    ///   - anchorAgo: 年紀錨點是幾秒前；nil ＝ 這份沒有錨點。
    ///   - fiveDropped: 原始 JSON 有 `five_hour`、但讀不成活著的窗口。
    ///   - fiveResetsIn: 5 小時窗口幾秒後重置（窗口起點 = 它減 5 小時）；nil ＝ 沒給重置時間。
    func statusLine(ageSeconds: TimeInterval, anchorAgo: TimeInterval? = nil,
                    five: Int? = 9, seven: Int? = 42,
                    fiveDropped: Bool = false, fiveResetsIn: TimeInterval? = 7200,
                    sessionId: String = "s1") -> StatusLinePayload {
        StatusLinePayload(
            sessionId: sessionId,
            capturedAt: now.addingTimeInterval(-ageSeconds),
            numbersAnchoredAt: anchorAgo.map { now.addingTimeInterval(-$0) },
            fiveHourDropped: fiveDropped,
            contextUsedPercent: 27,
            contextWindowSize: 1_000_000,
            fiveHour: five.map {
                UsageWindow(percent: $0, resetsAt: fiveResetsIn.map { now.addingTimeInterval($0) })
            },
            sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: now.addingTimeInterval(172800)) })
    }

    /// 兩種排列順序各挑一次 —— 挑法不可以倚賴陣列順序。
    func bothOrders(_ a: StatusLinePayload, _ b: StatusLinePayload,
                    witnessed: [String: Date] = [:]) throws -> [UsageSnapshot] {
        try [[a, b], [b, a]].map {
            try #require(UsageSourceSelector.pick(claudeJSON: nil, statusLine: $0,
                                                  witnessed: witnessed, now: now)).snapshot
        }
    }

    @Test("statusline 較新時勝出")
    func fresherStatusLineWins() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 16 * 3600),
            statusLine: [statusLine(ageSeconds: 30)], witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
        #expect(picked.snapshot.fiveHour?.percent == 9)
        #expect(picked.snapshot.sevenDay?.percent == 42)
    }

    @Test("statusline 較舊時退回 ~/.claude.json —— 整天沒開 session 就會這樣")
    func stalerStatusLineLoses() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 60),
            statusLine: [statusLine(ageSeconds: 6 * 3600)], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
        #expect(picked.snapshot.fiveHour?.percent == 30)
    }

    @Test("沒有 statusline 快取時退回 ~/.claude.json")
    func noStatusLineFallsBack() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 120), statusLine: [], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
    }

    @Test("沒有 ~/.claude.json 快取時照樣用 statusline")
    func noClaudeJSONStillWorks() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 30)], witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
    }

    @Test("兩個來源都沒有時回 nil —— 絕不可以回一個全 0 的快照")
    func nothingYieldsNil() {
        #expect(UsageSourceSelector.pick(claudeJSON: nil, statusLine: [], witnessed: [:], now: now) == nil)
    }

    @Test("一個窗口都沒有的 payload 不算額度來源")
    func payloadWithoutAnyWindowIsNotASource() throws {
        let contextOnly = StatusLinePayload(sessionId: "s1", capturedAt: now,
                                            numbersAnchoredAt: nil, fiveHourDropped: false,
                                            contextUsedPercent: 27, contextWindowSize: 1_000_000)
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 16 * 3600),
            statusLine: [contextOnly], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
    }

    @Test("帶 five_hour、都沒有錨點時，有效時間就是檔案時間 —— 取最新的那一份")
    func newestPayloadWins() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil,
            statusLine: [statusLine(ageSeconds: 600, five: 5, sessionId: "old"),
                         statusLine(ageSeconds: 10, five: 9, sessionId: "new"),
                         statusLine(ageSeconds: 300, five: 7, sessionId: "mid")],
            witnessed: [:], now: now))
        #expect(picked.snapshot.fiveHour?.percent == 9)
    }

    @Test("statusline 少了 five_hour 時不從另一個來源硬湊")
    func missingWindowIsNotBackfilled() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 16 * 3600, five: 30),
            statusLine: [statusLine(ageSeconds: 30, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
        #expect(picked.snapshot.fiveHour == nil)      // 不是 30
        #expect(picked.snapshot.sevenDay?.percent == 42)
    }

    @Test("新鮮度算的是被選中那個來源自己的年齡")
    func freshnessFollowsTheChosenSource() throws {
        let live = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 30)], witnessed: [:], now: now))
        #expect(live.snapshot.freshness == .live)

        let aging = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 23 * 60)], witnessed: [:], now: now))
        #expect(aging.snapshot.freshness == .aging(minutes: 23))

        let expired = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 61 * 60)], witnessed: [:], now: now))
        #expect(expired.snapshot.freshness == .expired)
    }

    @Test("被選中的快照帶得出它的擷取時間")
    func snapshotCarriesItsFetchTime() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 45)], witnessed: [:], now: now))
        #expect(abs(picked.snapshot.fetchedAt.timeIntervalSince(now) + 45) < 0.001)
    }

    @Test("只有 spend_limit 的 payload 不算額度來源 —— 快照根本不帶這個窗口")
    func spendLimitOnlyPayloadIsNotASource() throws {
        // five_hour 與 seven_day 都因為已重置而被丟掉，只剩 gateway 的 spend_limit。
        // 讓它勝出的話，使用者會拿到一筆「更新、但三個數字全是 —」的快照，
        // 比顯示一個 16 小時前的舊數字還糟。
        let spendOnly = StatusLinePayload(
            sessionId: "s1", capturedAt: now,
            numbersAnchoredAt: nil, fiveHourDropped: false,
            spendLimit: UsageWindow(percent: 63, resetsAt: now.addingTimeInterval(2_592_000)))
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 16 * 3600),
            statusLine: [spendOnly], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
        #expect(picked.snapshot.fiveHour?.percent == 30)
    }

    @Test("statusline 這個來源沒有 per-model 窗口，不可以憑空生出來")
    func statusLineHasNoPerModelWindows() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 30)], witnessed: [:], now: now))
        #expect(picked.snapshot.perModel.isEmpty)
    }

    // ── 有效時間與挑選 ────────────────────────────────────────────
    //
    // 閒置的 session 也一直重寫快取，數字卻是舊的。mtime 只說「檔案什麼時候寫的」。
    // 有效時間：有錨點用錨點；沒有錨點但帶著活的 five_hour 用檔案時間；其餘不知道。

    // 審查的重現：忙碌的 session（錨點 301 秒、85%）與沒有錨點的閒置分頁（檔案 30 秒前、22%）。
    @Test("301 秒的忙碌讀數贏過沒有錨點、一直重寫的閒置分頁，而且標出年紀")
    func busyAt301SecondsBeatsIdleUnanchored() throws {
        let busy = statusLine(ageSeconds: 100, anchorAgo: 301, five: 85, sessionId: "busy")
        let idle = statusLine(ageSeconds: 30, five: 22, sessionId: "idle")
        for s in try bothOrders(busy, idle) {
            #expect(s.fiveHour?.percent == 85)
            #expect(s.freshness == .aging(minutes: 5))
            #expect(s.fetchedAt == now.addingTimeInterval(-301))
        }
    }

    @Test("錨點已經過期（超過 60 分鐘）時，剛開、沒有錨點但帶 five_hour 的贏",
          arguments: [TimeInterval(3601), 7200])
    func newUnanchoredSessionBeatsAnExpiredAnchor(oldAnchorAgo: TimeInterval) throws {
        let old = statusLine(ageSeconds: 100, anchorAgo: oldAnchorAgo, five: 5, sessionId: "old")
        let new = statusLine(ageSeconds: 1, five: 9, sessionId: "new")
        for s in try bothOrders(old, new) {
            #expect(s.fiveHour?.percent == 9)
            #expect(s.freshness == .live)
            #expect(s.fetchedAt == now.addingTimeInterval(-1))
        }
    }

    @Test("閒置、沒錨點、帶 five_hour、一直重寫的，贏不過沒過期的錨點",
          arguments: [TimeInterval(200), 300])
    func liveAnchorBeatsNewerUnanchoredFile(anchorAgo: TimeInterval) throws {
        let anchored = statusLine(ageSeconds: 100, anchorAgo: anchorAgo, five: 5, sessionId: "a")
        let unanchored = statusLine(ageSeconds: 1, five: 9, sessionId: "b")
        for s in try bothOrders(anchored, unanchored) {
            #expect(s.fiveHour?.percent == 5)
            #expect(s.freshness == .live)
            #expect(s.fetchedAt == now.addingTimeInterval(-anchorAgo))
            #expect(s.hasNoFiveHourWindow == false)
        }
    }

    @Test("兩份沒過期的錨點：挑錨點新的，不是檔案新的")
    func newestLiveAnchorWins() throws {
        let older = statusLine(ageSeconds: 1, anchorAgo: 200, five: 5, sessionId: "a")
        let newer = statusLine(ageSeconds: 50, anchorAgo: 60, five: 9, sessionId: "b")
        for s in try bothOrders(older, newer) {
            #expect(s.fiveHour?.percent == 9)
        }
    }

    @Test("沒有沒過期的錨點時比有效時間，誰新誰勝出",
          arguments: [(TimeInterval(1), 9), (TimeInterval(5000), 5)])
    func effectiveTimesAreCompared(unanchoredFileAge: TimeInterval, expected: Int) throws {
        let anchored = statusLine(ageSeconds: 100, anchorAgo: 4000, five: 5, sessionId: "a")
        let unanchored = statusLine(ageSeconds: unanchoredFileAge, five: 9, sessionId: "b")
        for s in try bothOrders(anchored, unanchored) {
            #expect(s.fiveHour?.percent == expected)
            #expect(s.hasNoFiveHourWindow == false)
        }
    }

    @Test("有錨點就照錨點算年紀 —— 4 小時前的數字不因為檔案剛寫就是 live")
    func oldAnchorIsNotLiveJustBecauseTheFileIsNew() throws {
        let idle = statusLine(ageSeconds: 1, anchorAgo: 4 * 3600, five: 9, sessionId: "a")
        let older = statusLine(ageSeconds: 30, anchorAgo: 4 * 3600 + 100, five: 5, sessionId: "b")
        for s in try bothOrders(idle, older) {
            #expect(s.fiveHour?.percent == 9)
            #expect(s.freshness == .expired)
            #expect(s.fetchedAt == now.addingTimeInterval(-4 * 3600))
        }
    }

    @Test("忙碌與閒置兩個有錨點的 session：一直是忙碌那一份，不隨誰剛重寫檔案而跳",
          arguments: [(TimeInterval(1), TimeInterval(30)), (30, 1)])
    func busyAndIdleDoNotAlternate(busyFileAge: TimeInterval, idleFileAge: TimeInterval) throws {
        let busy = statusLine(ageSeconds: busyFileAge, anchorAgo: 600, five: 40, sessionId: "a")
        let idle = statusLine(ageSeconds: idleFileAge, anchorAgo: 7200, five: 5, sessionId: "b")
        for s in try bothOrders(busy, idle) {
            #expect(s.fiveHour?.percent == 40)
            #expect(s.freshness == .aging(minutes: 10))
        }
    }

    @Test("沒有 5 小時：錨點最新的那一份勝出，就算別份的檔案寫得更晚")
    func newestAnchorBeatsNewestFile() throws {
        let idle = statusLine(ageSeconds: 1, anchorAgo: 5000, five: nil, seven: 89, sessionId: "a")
        let busy = statusLine(ageSeconds: 50, anchorAgo: 1000, five: nil, seven: 25, sessionId: "b")
        for s in try bothOrders(idle, busy) {
            #expect(s.sevenDay?.percent == 25)
        }
    }

    @Test("沒有 5 小時：有錨點的贏過檔案較新、但沒有錨點的")
    func anchoredBeatsNewerUnanchored() throws {
        let anchored = statusLine(ageSeconds: 500, anchorAgo: 1000, five: nil, seven: 25,
                                  sessionId: "a")
        let unanchored = statusLine(ageSeconds: 1, five: nil, seven: 89, sessionId: "b")
        for s in try bothOrders(anchored, unanchored) {
            #expect(s.sevenDay?.percent == 25)
        }
    }

    @Test("有效時間相同時，檔案時間新的勝出",
          arguments: [TimeInterval(100), 1000])
    func equalEffectiveTimesFallBackToFileTime(anchorAgo: TimeInterval) throws {
        let older = statusLine(ageSeconds: 50, anchorAgo: anchorAgo, five: 5, sessionId: "a")
        let newer = statusLine(ageSeconds: 10, anchorAgo: anchorAgo, five: 9, sessionId: "b")
        for s in try bothOrders(older, newer) {
            #expect(s.fiveHour?.percent == 9)
        }
    }

    @Test("全部都沒有有效時間時，檔案時間最新的勝出，而且是過期")
    func allUnknownAgesPickTheNewestFile() throws {
        let older = statusLine(ageSeconds: 500, five: nil, seven: 25, sessionId: "a")
        let newer = statusLine(ageSeconds: 10, five: nil, seven: 89, sessionId: "b")
        for s in try bothOrders(older, newer) {
            #expect(s.sevenDay?.percent == 89)
            #expect(s.freshness == .expired)
            #expect(s.fetchedAt == now.addingTimeInterval(-10))
            #expect(s.hasNoFiveHourWindow == false)
        }
    }

    // ── 剔除被推翻的 ──────────────────────────────────────────────
    //
    // B 在 A 的 5 小時窗口進行中、由更晚的回應量到，卻沒有 5 小時窗口：
    // 帳號或方案換了，A 是舊帳號的數字。

    @Test("換到沒有 5 小時的帳號：舊帳號的 payload 被剔除，挑新的")
    func switchedAccountPicksTheNewReading() throws {
        let oldAccount = statusLine(ageSeconds: 20, anchorAgo: 15000, five: 80, seven: 60,
                                    sessionId: "a")
        let newAccount = statusLine(ageSeconds: 1, anchorAgo: 5, five: nil, seven: 27,
                                    sessionId: "b")
        for s in try bothOrders(oldAccount, newAccount) {
            #expect(s.fiveHour == nil)
            #expect(s.sevenDay?.percent == 27)
            #expect(s.freshness == .live)
            #expect(s.fetchedAt == now.addingTimeInterval(-5))
            #expect(s.hasNoFiveHourWindow)
        }
    }

    @Test("沒有錨點的舊 payload 用檔案時間當有效時間，一樣剔得掉")
    func unanchoredPayloadCanBeOverturned() throws {
        let old = statusLine(ageSeconds: 600, five: 80, sessionId: "a")
        let new = statusLine(ageSeconds: 1, anchorAgo: 30, five: nil, seven: 27, sessionId: "b")
        for s in try bothOrders(old, new) {
            #expect(s.sevenDay?.percent == 27)
            #expect(s.hasNoFiveHourWindow)
        }
    }

    // 窗口起點 = now − 600（17400 秒後重置）。A 的錨點比起點還舊是可能的：
    // subagent 的回應會更新額度、不動錨點。
    @Test("B 要晚於 A 的窗口起點才推翻得了 A",
          arguments: [(TimeInterval(1800), false), (600, false), (599, true)])
    func onlyAReadingFromInsideTheWindowOverturns(bAnchorAgo: TimeInterval,
                                                  overturned: Bool) throws {
        let a = statusLine(ageSeconds: 1, anchorAgo: 3000, five: 5,
                           fiveResetsIn: 5 * 3600 - 600, sessionId: "a")
        let b = statusLine(ageSeconds: 1, anchorAgo: bAnchorAgo, five: nil, seven: 27,
                           sessionId: "b")
        for s in try bothOrders(a, b) {
            #expect(s.sevenDay?.percent == 27)
            #expect(s.hasNoFiveHourWindow == overturned)
        }
    }

    @Test("比 A 還舊的 B 推翻不了 A")
    func anOlderReadingOverturnsNothing() throws {
        let a = statusLine(ageSeconds: 1, anchorAgo: 30, five: 9, sessionId: "a")
        let b = statusLine(ageSeconds: 1, anchorAgo: 60, five: nil, seven: 27, sessionId: "b")
        for s in try bothOrders(a, b) {
            #expect(s.fiveHour?.percent == 9)
        }
    }

    @Test("一個窗口都沒有的 payload 沒量到任何額度，推翻不了別人")
    func aPayloadWithNoWindowsOverturnsNothing() throws {
        let a = statusLine(ageSeconds: 1, anchorAgo: 600, five: 9, sessionId: "a")
        let empty = statusLine(ageSeconds: 1, anchorAgo: 5, five: nil, seven: nil, sessionId: "b")
        for s in try bothOrders(a, empty) {
            #expect(s.fiveHour?.percent == 9)
        }
    }

    @Test("A 沒有重置時間時算不出窗口起點，不剔除")
    func aWindowWithoutResetTimeIsNotOverturned() throws {
        let a = statusLine(ageSeconds: 1, anchorAgo: 600, five: 9, fiveResetsIn: nil,
                           sessionId: "a")
        let b = statusLine(ageSeconds: 1, anchorAgo: 5, five: nil, seven: 27, sessionId: "b")
        for s in try bothOrders(a, b) {
            #expect(s.sevenDay?.percent == 27)
            #expect(s.hasNoFiveHourWindow == false)
        }
    }

    // ── 新鮮度與「沒有 5 小時窗口」─────────────────────────────────

    @Test("沒有 5 小時，有錨點 —— 用錨點算新鮮度；過期時不宣稱沒有窗口",
          arguments: [(TimeInterval(30), Freshness.live, true),
                      (TimeInterval(23 * 60), Freshness.aging(minutes: 23), true),
                      (TimeInterval(61 * 60), Freshness.expired, false)])
    func noFiveHourAnywhereUsesTheAnchor(anchorAgo: TimeInterval, expected: Freshness,
                                         noWindow: Bool) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil,
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: anchorAgo, five: nil)], witnessed: [:], now: now))
        #expect(picked.snapshot.freshness == expected)
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-anchorAgo))
        #expect(picked.snapshot.hasNoFiveHourWindow == noWindow)
        #expect(picked.snapshot.fiveHour == nil)
        #expect(picked.snapshot.sevenDay?.percent == 42)
    }

    @Test("沒有 5 小時，也沒有錨點 —— 年紀不知道，過期")
    func noFiveHourAndNoAnchorIsExpired() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 7, five: nil)], witnessed: [:], now: now))
        #expect(picked.snapshot.freshness == .expired)
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-7))
        #expect(picked.snapshot.hasNoFiveHourWindow == false)
    }

    @Test("挑中的那份提過 five_hour（只是過期了）→ 不能斷定沒有 5 小時窗口")
    func aDroppedFiveHourOnThePickedPayloadBlocksTheClaim() throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil,
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: 30, five: nil, fiveDropped: true)],
            witnessed: [:], now: now))
        #expect(picked.snapshot.freshness == .live)
        #expect(picked.snapshot.hasNoFiveHourWindow == false)
    }

    @Test("別份提過 five_hour 也算 —— 包括一個活的窗口都不剩的那種",
          arguments: [Int?.some(50), nil])
    func aDroppedFiveHourElsewhereBlocksTheClaim(otherSeven: Int?) throws {
        let picked = statusLine(ageSeconds: 1, anchorAgo: 30, five: nil, seven: 27,
                                sessionId: "a")
        let other = statusLine(ageSeconds: 1, anchorAgo: 7200, five: nil, seven: otherSeven,
                               fiveDropped: true, sessionId: "b")
        for s in try bothOrders(picked, other) {
            #expect(s.sevenDay?.percent == 27)
            #expect(s.hasNoFiveHourWindow == false)
        }
    }

    @Test("~/.claude.json 有 5 小時窗口時，不宣稱沒有",
          arguments: [(Int?.some(30), false), (nil, true)])
    func theOtherSourceCanBlockTheClaim(jsonFive: Int?, noWindow: Bool) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 600, five: jsonFive),
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: 5, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
        #expect(picked.snapshot.hasNoFiveHourWindow == noWindow)
    }

    // ── 見證：親眼看到數字變了 ────────────────────────────────────

    @Test("錨點 70 分鐘前、但 30 秒前見證過數字變化 → live")
    func aWitnessedChangeRefreshesAnOldAnchor() throws {
        let p = statusLine(ageSeconds: 1, anchorAgo: 70 * 60, five: 80, sessionId: "a")
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [p],
            witnessed: ["a": now.addingTimeInterval(-30)], now: now))
        #expect(picked.snapshot.freshness == .live)
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-30))
    }

    @Test("見證比錨點舊時，年紀照錨點算 —— 取兩者中比較新的")
    func theNewerOfAnchorAndWitnessWins() throws {
        let p = statusLine(ageSeconds: 1, anchorAgo: 60, five: 80, sessionId: "a")
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [p],
            witnessed: ["a": now.addingTimeInterval(-1800)], now: now))
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-60))
    }

    @Test("見證過的那份比別人的錨點新時勝出 —— 挑選也看見證，不是只看錨點")
    func theWitnessDecidesWhichPayloadWins() throws {
        let waiting = statusLine(ageSeconds: 1, anchorAgo: 40 * 60, five: 80, sessionId: "a")
        let other = statusLine(ageSeconds: 1, anchorAgo: 10 * 60, five: 30, sessionId: "b")
        for s in try bothOrders(waiting, other, witnessed: ["a": now.addingTimeInterval(-30)]) {
            #expect(s.fiveHour?.percent == 80)
            #expect(s.freshness == .live)
        }
    }

    // 時鐘往回撥：之前記下的見證時間落在這一拍的檔案時間之後。
    @Test("見證不可以晚於這一拍的檔案時間")
    func theWitnessIsClampedToTheFileTime() throws {
        let p = statusLine(ageSeconds: 600, anchorAgo: 40 * 60, five: 80, sessionId: "a")
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [p],
            witnessed: ["a": now.addingTimeInterval(-5)], now: now))
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-600))
    }

    @Test("有見證、沒錨點的 payload 在挑選裡與有錨點的同等")
    func aWitnessedPayloadCompetesLikeAnAnchoredOne() throws {
        let witnessedOne = statusLine(ageSeconds: 1, five: 80, sessionId: "w")
        let anchored = statusLine(ageSeconds: 1, anchorAgo: 200, five: 5, sessionId: "a")
        for s in try bothOrders(witnessedOne, anchored,
                                witnessed: ["w": now.addingTimeInterval(-30)]) {
            #expect(s.fiveHour?.percent == 80)
            #expect(s.freshness == .live)
        }
    }

    @Test("見證過、沒錨點的那份同樣贏得過沒有見證、一直重寫的閒置分頁")
    func aWitnessedPayloadBeatsAnIdleRewriter() throws {
        let busy = statusLine(ageSeconds: 100, five: 85, sessionId: "w")
        let idle = statusLine(ageSeconds: 1, five: 22, sessionId: "i")
        for s in try bothOrders(busy, idle, witnessed: ["w": now.addingTimeInterval(-600)]) {
            #expect(s.fiveHour?.percent == 85)
            #expect(s.freshness == .aging(minutes: 10))
        }
    }

    @Test("沒有 5 小時：只有見證、沒有錨點，也說得出沒有這個窗口；見證過期就不說",
          arguments: [(TimeInterval(30), true), (TimeInterval(3601), false)])
    func aWitnessAloneCanSupportTheNoWindowClaim(witnessedAgo: TimeInterval,
                                                 noWindow: Bool) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [statusLine(ageSeconds: 1, five: nil, sessionId: "w")],
            witnessed: ["w": now.addingTimeInterval(-witnessedAgo)], now: now))
        #expect(picked.snapshot.hasNoFiveHourWindow == noWindow)
    }

    // ── 跨來源 ────────────────────────────────────────────────────

    // 審查的重現：JSON 600 秒前、內容是空的，statusline 有 7 天 60% → 畫面是「— / —」。
    @Test("兩個窗口都沒有數字的 ~/.claude.json 不蓋掉 statusline",
          arguments: [Optional<TimeInterval>.none, 900])
    func anEmptySnapshotDoesNotHideTheStatusLine(anchorAgo: TimeInterval?) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 600, five: nil, seven: nil),
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: anchorAgo, five: nil, seven: 60)],
            witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
        #expect(picked.snapshot.sevenDay?.percent == 60)
    }

    @Test("只有空的 ~/.claude.json 時回 nil —— 那不是一筆讀數")
    func anEmptySnapshotAloneIsNoReading() {
        #expect(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 30, five: nil, seven: nil),
            statusLine: [], witnessed: [:], now: now) == nil)
    }

    @Test("只有一個窗口有數字的 ~/.claude.json 仍然算數",
          arguments: [(Int?.some(30), Int?.none), (nil, 19)])
    func aHalfEmptySnapshotStillCounts(five: Int?, seven: Int?) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 30, five: five, seven: seven),
            statusLine: [], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
    }

    @Test("跟 ~/.claude.json 比新舊時拿有效時間去比，不拿檔案時間",
          arguments: [(TimeInterval(900), UsageSource.claudeJSON),
                      (TimeInterval(300), UsageSource.statusLine)])
    func sourceComparisonUsesTheAnchor(anchorAgo: TimeInterval, expected: UsageSource) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 600),
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: anchorAgo, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == expected)
    }

    @Test("過期的 statusline 不可以贏過沒過期的 ~/.claude.json，就算它的時間比較新")
    func expiredStatusLineLosesToAUsableSnapshot() throws {
        // 沒有有效時間：fetchedAt 是檔案時間（1 秒前），但它是過期的。
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 600),
            statusLine: [statusLine(ageSeconds: 1, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == .claudeJSON)
    }

    @Test("過期的 ~/.claude.json 不可以贏過沒過期的 statusline，就算它的時間比較新")
    func expiredSnapshotLosesToAUsableStatusLine() throws {
        let expired = UsageSnapshot(
            fiveHour: nil, sevenDay: UsageWindow(percent: 19, resetsAt: nil),
            perModel: [:], freshness: .expired, fetchedAt: now.addingTimeInterval(-10),
            hasNoFiveHourWindow: false)
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: expired,
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: 600, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == .statusLine)
    }

    @Test("兩邊都過期時比 fetchedAt",
          arguments: [(TimeInterval(7200), UsageSource.claudeJSON),
                      (TimeInterval(4000), UsageSource.statusLine)])
    func bothExpiredCompareTheirTimes(anchorAgo: TimeInterval, expected: UsageSource) throws {
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: claudeJSON(ageSeconds: 5000),
            statusLine: [statusLine(ageSeconds: 1, anchorAgo: anchorAgo, five: nil)], witnessed: [:], now: now))
        #expect(picked.source == expected)
    }
}

/// 沒有 5 小時窗口、又是 live 的快照，下游要照常靠 7 天那條運作。
@Suite("沒有 5 小時窗口的帳號一路到底")
struct NoFiveHourWindowDownstreamTests {

    let now = Fixture.now

    func snapshot(sevenUsed: Int) throws -> UsageSnapshot {
        let p = StatusLinePayload(
            sessionId: "s1", capturedAt: now,
            numbersAnchoredAt: now.addingTimeInterval(-30), fiveHourDropped: false,
            sevenDay: UsageWindow(percent: sevenUsed, resetsAt: now.addingTimeInterval(172800)))
        let s = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [p], witnessed: [:], now: now)).snapshot
        try #require(s.hasNoFiveHourWindow && s.freshness == .live && s.fiveHour == nil)
        return s
    }

    @Test("7 天的分級變差時照樣發通知")
    func sevenDayThresholdNotificationFires() throws {
        var engine = NotificationEngine()
        func input(_ u: UsageSnapshot) -> NotificationInput {
            NotificationInput(sessions: [], trees: [:], usage: u, presence: .atKeyboard)
        }
        _ = engine.update(input(try snapshot(sevenUsed: 20)), now: now)
        #expect(engine.flush(now: now.addingTimeInterval(4)).isEmpty)

        _ = engine.update(input(try snapshot(sevenUsed: 60)), now: now.addingTimeInterval(30))
        let events = engine.flush(now: now.addingTimeInterval(34))
        #expect(events.count == 1)
        guard case .quotaTier(let q) = try #require(events.first) else {
            Issue.record("不是 quotaTier 事件"); return
        }
        #expect(q.from == .comfortable)
        #expect(q.to == .tight)
    }

    @Test("圖示的 7 天弧照常上色，5 小時那條是沒有讀數")
    func sevenDayArcKeepsItsColour() throws {
        let g = GlyphState.from(usage: try snapshot(sevenUsed: 90), sessions: [],
                                runningAgents: 0, thresholds: .standard)
        #expect(g.fiveHourRemaining == nil)
        #expect(g.fiveHourTier == nil)
        #expect(g.sevenDayTier == .critical)
        #expect(g.quotaTier == .critical)
        #expect(g.usesTemplateRendering == false)
    }
}
