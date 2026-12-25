import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("PanelSections —— 面板分三區")
struct PanelSectionsTests {

    static let finish = SessionFinish(sessionId: "s",
                                      finishedAt: Date(timeIntervalSince1970: 1_000_000),
                                      ranFor: 60)
    static let decide = TurnHeadline(kind: .decide, text: "甲")
    static let look = TurnHeadline(kind: .look, text: "乙")
    static let notMe = TurnHeadline(kind: .noNeed, text: "丙")
    static let day: TimeInterval = 86_400

    func row(_ id: String, _ status: SessionRowStatus = .idle, needsHuman: Bool = false,
             headline: TurnHeadline? = nil, idle: TimeInterval? = 0) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman,
                        headline: headline, idleSeconds: idle)
    }

    func ids(_ rows: [PanelRowSummary]) -> [String] { rows.map(\.id) }

    @Test("在等你的一律第一區，不管列狀態與 headline")
    func waitingGoesFirst() {
        let s = PanelSections([
            row("a", .idle, needsHuman: true),
            row("b", .busy, needsHuman: true),
            row("c", .idle, needsHuman: true, headline: Self.notMe),
        ])
        #expect(ids(s.needsYou) == ["a", "b", "c"])
        #expect(s.running.isEmpty && s.idle.isEmpty)
    }

    @Test("headline 要你決定或要你看、而且沒在跑 → 第一區",
          arguments: [SessionRowStatus.idle, .finished(finish)])
    func headlineGoesFirst(status: SessionRowStatus) {
        let s = PanelSections([row("d", status, headline: Self.decide),
                               row("l", status, headline: Self.look)])
        #expect(ids(s.needsYou) == ["d", "l"])
    }

    /// 在跑的那一輪還沒講完，headline 是上一輪的。
    @Test("在跑的就是執行中，headline 要你也一樣")
    func busyStaysRunning() {
        let s = PanelSections([row("d", .busy, headline: Self.decide),
                               row("l", .busy, headline: Self.look),
                               row("n", .busy)])
        #expect(s.needsYou.isEmpty)
        #expect(ids(s.running) == ["d", "l", "n"])
    }

    @Test("不需要你、或沒有 headline → 閒置（剛完成的也一樣）")
    func restIsIdle() {
        let s = PanelSections([row("a", .idle), row("b", .idle, headline: Self.notMe),
                               row("c", .finished(Self.finish)),
                               row("d", .finished(Self.finish), headline: Self.notMe)])
        #expect(ids(s.idle) == ["a", "b", "c", "d"])
        #expect(s.needsYou.isEmpty && s.running.isEmpty)
    }

    @Test("區內順序沿用輸入順序，不重排")
    func orderPreserved() {
        let s = PanelSections([
            row("z", .busy), row("y", .idle, idle: 9 * Self.day), row("x", needsHuman: true),
            row("w", .busy), row("v", .idle, idle: 0), row("u", headline: Self.look),
        ])
        #expect(ids(s.needsYou) == ["x", "u"])
        #expect(ids(s.running) == ["z", "w"])
        #expect(ids(s.idle) == ["y", "v"])
    }

    @Test("閒置摘要：總數、超過 3 天、不知道多久，三個分開數")
    func idleSummary() {
        let s = PanelSections([
            row("a", idle: 3 * Self.day),          // 剛好 3 天：不算「超過」
            row("b", idle: 3 * Self.day + 1),
            row("c", idle: 30 * Self.day),
            row("d", idle: nil),
            row("e", idle: .nan),
            row("f", idle: .infinity),
            row("g", idle: -0.4),                  // 時鐘的零頭，就是剛剛
            row("busy", .busy, idle: 9 * Self.day),
        ])
        #expect(s.idleSummary.total == 7)
        #expect(s.idleSummary.stale == 2)
        #expect(s.idleSummary.unknownAge == 3)
    }

    @Test("空輸入")
    func empty() {
        let s = PanelSections([])
        #expect(s.needsYou.isEmpty && s.running.isEmpty && s.idle.isEmpty)
        #expect(s.idleSummary.total == 0)
    }

    @Test("從 LiveSession 組摘要：沿用現有的列狀態與 needsHuman")
    func fromLiveSession() {
        func live(_ status: SessionStatus) -> LiveSession {
            LiveSession(session: ClaudeSession(
                pid: 100, sessionId: "s1", cwd: "/tmp/synthetic/proj",
                startedAt: Date(timeIntervalSince1970: 1_000_000), status: status))
        }
        let waiting = PanelRowSummary(live(.waiting(.permissionPrompt)), finish: nil,
                                      headline: nil, idleSeconds: nil)
        #expect(waiting.id == "s1")
        #expect(waiting.needsHuman)
        let busy = PanelRowSummary(live(.busy), finish: nil, headline: nil, idleSeconds: 5)
        #expect(busy.status == .busy && !busy.needsHuman && busy.idleSeconds == 5)
        // 完成標記壓過註冊表的 busy（`SessionRowStatus`）
        let done = PanelRowSummary(live(.busy), finish: Self.finish,
                                   headline: Self.look, idleSeconds: 1)
        #expect(ids(PanelSections([done]).needsYou) == ["s1"])
    }
}
