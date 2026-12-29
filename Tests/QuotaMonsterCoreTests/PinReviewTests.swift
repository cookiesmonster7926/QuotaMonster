import Testing
import Foundation
@testable import QuotaMonsterCore

private typealias F = PinFixtures

@Suite("整體審查：取消的釘選不被別的認回來")
struct PinRetiredProcessTests {

    /// 甲（pid 1）、丙（pid 2）都釘了；甲關掉，在丙的終端機 `/resume` 甲。
    private func resumedElsewhere() -> PinBoard {
        var b = PinBoard()
        #expect(b.pin(F.session("a", pid: 1)) == nil)
        #expect(b.pin(F.session("c", pid: 2)) == nil)
        _ = b.reconcile(sessions: [F.session("c", pid: 2)], rows: [])
        #expect(b.reconcile(sessions: [F.session("a", pid: 2)], rows: []) == true)
        return b
    }

    private func state(_ board: PinBoard, _ id: String, rows: [PanelRowSummary]) -> PinnedRow.State? {
        board.pinnedRows(live: rows.map { PinLiveDetail(row: $0) }).first { $0.id == id }?.state
    }

    @Test("取消甲之後，丙那一格維持已關閉")
    func stays() {
        var b = resumedElsewhere()
        b.unpin("a")
        _ = b.reconcile(sessions: [F.session("a", pid: 2)], rows: [])
        #expect(b.pins.map(\.sessionId) == ["c"])
        #expect(state(b, "c", rows: [F.row("a", .busy)]) == .closed)
    }

    @Test("那個行程可以重新拿來釘")
    func canPinAgain() {
        var b = resumedElsewhere()
        b.unpin("a")
        #expect(b.pin(F.session("d", pid: 2)) == nil)
    }

    @Test("丙用編號回來之後，又跟得上 /clear")
    func comesBack() {
        var b = resumedElsewhere()
        #expect(b.reconcile(sessions: [F.session("a", pid: 2), F.session("c", pid: 3)],
                            rows: []) == true)
        _ = b.reconcile(sessions: [F.session("a", pid: 2), F.session("c2", pid: 3)], rows: [])
        #expect(b.pins.map(\.sessionId) == ["a", "c2"])
    }

    @Test("作廢的行程存了讀得回來")
    func roundTrip() throws {
        let b = resumedElsewhere()
        var again = try JSONDecoder().decode(PinBoard.self, from: JSONEncoder().encode(b))
        #expect(again == b)
        again.unpin("a")
        _ = again.reconcile(sessions: [F.session("a", pid: 2)], rows: [])
        #expect(again.pins.map(\.sessionId) == ["c"])
    }
}

@Suite("整體審查：先放著的識別")
struct PinReplyIdentityTests {

    private func headline(_ message: String?, turn: TurnHeadline.Turn = .ended) -> TurnHeadline {
        TurnHeadline(kind: .decide, text: "示範", turn: turn, messageId: message)
    }

    private func aside(_ recorded: TurnHeadline, then now: TurnHeadline) -> Bool {
        var b = PinBoard()
        #expect(b.setAside(F.row("a", headline: recorded)) == true)
        return b.apply(to: [F.row("a", headline: now)])[0].isSetAside
    }

    @Test("任一邊沒有訊息 id 就只比句子；兩邊都有就要同一則")
    func identity() {
        #expect(aside(headline("m1"), then: headline("m1")))
        #expect(!aside(headline("m1"), then: headline("m2")))
        #expect(aside(headline(nil), then: headline("m2")))
        #expect(aside(headline("m1"), then: headline(nil)))
    }

    @Test("同一句已經往下做了（含換了一則）：不算放著")
    func movedOn() {
        #expect(!aside(headline("m1"), then: headline("m1", turn: .movedOn)))
        #expect(!aside(headline("m1"), then: headline("m2", turn: .movedOn)))
    }
}

@Suite("整體審查：ctx 0% 是缺資料")
struct ContextZeroTests {

    private func gauge(_ percent: Int, _ tokens: Int?) -> ContextGauge? {
        ContextGauge(StatusLinePayload(sessionId: "s1", capturedAt: Date(timeIntervalSince1970: 0),
                                       numbersAnchoredAt: nil, fiveHourDropped: false,
                                       contextUsedPercent: percent, contextWindowSize: 200_000,
                                       totalInputTokens: tokens),
                     thresholds: .standard)
    }

    @Test("0% 而且 token 是 0 或缺 → 整條不畫", arguments: [0, -5, nil] as [Int?])
    func missing(tokens: Int?) {
        #expect(gauge(0, tokens) == nil)
    }

    @Test("0% 但有 token、或百分比大於 0 → 照畫")
    func present() {
        #expect(gauge(0, 3_000)?.percent == 0)
        #expect(gauge(1, 0)?.percent == 1)
        #expect(gauge(1, nil)?.percent == 1)
    }
}
