import Testing
import Foundation
@testable import QuotaMonsterCore

/// payload 的額度只會因為 API 回應而改變，所以「親眼看到它變了」是有新回應的正面證據。
/// 這組測試的另一半同樣重要：哪些**看起來像變化**的東西不是證據。
@Suite("ReadingWitness")
struct ReadingWitnessTests {

    let now = Fixture.now

    func payload(five: Int? = 45, seven: Int? = 20,
                 fiveResetsIn: TimeInterval = 7200, sevenResetsIn: TimeInterval = 172800,
                 ago: TimeInterval, anchorAgo: TimeInterval? = nil,
                 sessionId: String? = "a") -> StatusLinePayload {
        StatusLinePayload(
            sessionId: sessionId, capturedAt: now.addingTimeInterval(-ago),
            numbersAnchoredAt: anchorAgo.map { now.addingTimeInterval(-$0) }, fiveHourDropped: false,
            fiveHour: five.map { UsageWindow(percent: $0, resetsAt: now.addingTimeInterval(fiveResetsIn)) },
            sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: now.addingTimeInterval(sevenResetsIn)) })
    }

    @Test("三拍裡第二拍百分比變了 → 記上一拍那份的檔案時間，之後重寫不會往前推")
    func theChangeIsStampedWithThePreviousPayloadsFileTime() throws {
        var witness = ReadingWitness()
        #expect(witness.observe([payload(five: 45, ago: 60)]).isEmpty)
        #expect(witness.observe([payload(five: 46, ago: 30)]) == ["a": now.addingTimeInterval(-60)])
        let third = payload(five: 46, ago: 1)
        let seen = witness.observe([third])
        #expect(seen == ["a": now.addingTimeInterval(-60)])
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: [third], witnessed: seen, now: now))
        #expect(picked.snapshot.fetchedAt == now.addingTimeInterval(-60))
    }

    // 審查的重現：a 在 0 分寫 40%，很久以後才重寫成 45%（50 分鐘；app 停 2 小時後的第一拍）。
    // 那次回應只知道發生在兩份檔之間，記晚的那端會讓它贏過 60 秒前量到的 b。
    @Test("兩份檔隔很久才看到變化 → 年紀照早的那份算，贏不過剛量到的錨點",
          arguments: [TimeInterval(3000), 7200])
    func aLateSightingDoesNotOutrankAFreshAnchor(gap: TimeInterval) throws {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 40, ago: gap)])
        let payloads = [payload(five: 45, ago: 0),
                        payload(five: 70, ago: 1, anchorAgo: 60, sessionId: "b")]
        let seen = witness.observe(payloads)
        #expect(seen == ["a": now.addingTimeInterval(-gap)])
        let picked = try #require(UsageSourceSelector.pick(
            claudeJSON: nil, statusLine: payloads, witnessed: seen, now: now))
        #expect(picked.snapshot.fiveHour?.percent == 70)
    }

    // 審查的重現：同一段對話開了兩份，X（閒置、舊數字）與 Y（忙碌）輪流寫同一個 id。
    // 每一拍相隔 3 秒，跟 app 的輪詢一樣。X 沒有錨點的那組涵蓋「從有變沒有」。
    @Test("兩個行程輪流寫同一個 session id → 每一拍都不讓它蓋過更新的 b",
          arguments: [Optional<TimeInterval>.some(3 * 3600), nil])
    func twoWritersOfOneSessionNeverOutrankTheFresherReading(xAnchorAgo: TimeInterval?) throws {
        var witness = ReadingWitness()
        var picks: [Int?] = []
        for beat in 0..<6 {
            let at = TimeInterval(-3 * beat)   // ago 是「現在之前幾秒」，負的是之後
            let a = beat.isMultiple(of: 2)
                ? payload(five: 40, ago: at, anchorAgo: xAnchorAgo)
                : payload(five: 85, ago: at, anchorAgo: 40)
            let payloads = [a, payload(five: 86, ago: at, anchorAgo: 30, sessionId: "b")]
            let picked = try #require(UsageSourceSelector.pick(
                claudeJSON: nil, statusLine: payloads, witnessed: witness.observe(payloads),
                now: now.addingTimeInterval(-at)))
            picks.append(picked.snapshot.fiveHour?.percent)
        }
        #expect(picks == [86, 86, 86, 86, 86, 86])
    }

    @Test("錨點倒退或不見了 → 不算變化，而且清掉這個 session 原有的見證",
          arguments: [Optional<TimeInterval>.some(3 * 3600), nil])
    func anAnchorGoingBackwardsDropsTheWitness(anchorAgo: TimeInterval?) {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 84, ago: 9, anchorAgo: 40)])
        #expect(witness.observe([payload(five: 85, ago: 6, anchorAgo: 40)])
                    == ["a": now.addingTimeInterval(-9)])
        // 百分比同時也變了：那是另一個行程的數字，不可以繼承剛才的見證。
        #expect(witness.observe([payload(five: 40, ago: 3, anchorAgo: anchorAgo)]).isEmpty)
    }

    @Test("錨點換了的那一拍不記見證 —— 上一份檔不是那次回應的下界；錨點本身就是年紀",
          arguments: [Optional<TimeInterval>.some(3 * 3600), nil])
    func aBeatWhereTheAnchorMovedIsNotStamped(before: TimeInterval?) {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 40, ago: 6, anchorAgo: before)])
        #expect(witness.observe([payload(five: 85, ago: 3, anchorAgo: 40)]).isEmpty)
        // 之後錨點不動、數字再變（subagent 的回應）照樣見證得到。
        #expect(witness.observe([payload(five: 86, ago: 1, anchorAgo: 40)])
                    == ["a": now.addingTimeInterval(-3)])
    }

    @Test("任一個窗口的百分比變了都算，變小也算",
          arguments: [(46, 20), (44, 20), (45, 21), (45, 19)])
    func anyWindowChangingCounts(five: Int, seven: Int) {
        var witness = ReadingWitness()
        _ = witness.observe([payload(ago: 60)])
        #expect(witness.observe([payload(five: five, seven: seven, ago: 30)])
                    == ["a": now.addingTimeInterval(-60)])
    }

    @Test("第一次看到這個 session 不算變化")
    func theFirstSightIsNotAChange() {
        var witness = ReadingWitness()
        #expect(witness.observe([payload(ago: 30)]).isEmpty)
    }

    @Test("窗口從沒有變有、從有變沒有，都不算 —— 那可能只是過期被濾掉",
          arguments: [(Int?.none, Int?.some(45)), (45, nil)])
    func aWindowAppearingOrVanishingIsNotAChange(before: Int?, after: Int?) {
        var five = ReadingWitness()
        _ = five.observe([payload(five: before, ago: 60)])
        #expect(five.observe([payload(five: after, ago: 30)]).isEmpty)

        var seven = ReadingWitness()
        _ = seven.observe([payload(seven: before, ago: 60)])
        #expect(seven.observe([payload(seven: after, ago: 30)]).isEmpty)
    }

    @Test("只有 resets_at 變了不算")
    func onlyTheResetTimeMovingIsNotAChange() {
        var witness = ReadingWitness()
        _ = witness.observe([payload(ago: 60)])
        #expect(witness.observe([payload(fiveResetsIn: 7260, sevenResetsIn: 172860, ago: 30)])
                    .isEmpty)
    }

    @Test("session 消失後紀錄放掉；重新出現時當第一次看到")
    func aVanishedSessionIsForgotten() {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 45, ago: 90)])
        #expect(!witness.observe([payload(five: 46, ago: 60)]).isEmpty)
        #expect(witness.observe([]).isEmpty)
        #expect(witness.observe([payload(five: 47, ago: 30)]).isEmpty)
    }

    @Test("各個 session 分開記，一個變了不會算到別人頭上")
    func sessionsAreTrackedSeparately() {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 45, ago: 60, sessionId: "a"),
                             payload(five: 22, ago: 60, sessionId: "b")])
        #expect(witness.observe([payload(five: 46, ago: 30, sessionId: "a"),
                                 payload(five: 22, ago: 1, sessionId: "b")])
                    == ["a": now.addingTimeInterval(-60)])
    }

    @Test("沒有 session_id 的 payload 認不出是不是同一份，不見證")
    func aPayloadWithoutSessionIdIsNotWitnessed() {
        var witness = ReadingWitness()
        _ = witness.observe([payload(five: 45, ago: 60, sessionId: nil)])
        #expect(witness.observe([payload(five: 46, ago: 30, sessionId: nil)]).isEmpty)
    }
}

/// 主線派工、自己停著等 subagent 時：回應一直來、額度一直漲，`prompt_cache` 不動。
@Suite("主線等 subagent 時，正在變的數字不可以被標成過期")
struct WitnessedChangeDownstreamTests {

    @Test("100 分鐘內 5 小時從 45% 升到 95%：80% 那一拍就發危急通知")
    func theCriticalAlertFiresWhenItHappens() throws {
        let start = Fixture.now
        var witness = ReadingWitness()
        var engine = NotificationEngine()
        var criticalAt: [Int] = []

        for minute in stride(from: 0, through: 100, by: 2) {
            let now = start.addingTimeInterval(TimeInterval(minute) * 60)
            // 主線最後一次回應在第 0 分鐘；第 100 分鐘 subagent 收工、主線才又回應。
            let p = StatusLinePayload(
                sessionId: "main", capturedAt: now,
                numbersAnchoredAt: minute < 100 ? start : now, fiveHourDropped: false,
                fiveHour: UsageWindow(percent: 45 + minute / 2,
                                      resetsAt: start.addingTimeInterval(4 * 3600)),
                sevenDay: UsageWindow(percent: 20, resetsAt: start.addingTimeInterval(172800)))
            let usage = UsageSourceSelector.pick(claudeJSON: nil, statusLine: [p],
                                                 witnessed: witness.observe([p]), now: now)?.snapshot
            _ = engine.update(NotificationInput(sessions: [], trees: [:], usage: usage,
                                                presence: .atKeyboard), now: now)
            for event in engine.flush(now: now.addingTimeInterval(4)) {
                if case .quotaTier(let q) = event, q.to == .critical { criticalAt.append(minute) }
            }
        }

        #expect(criticalAt == [70])   // 45 + 70/2 = 80
    }
}
