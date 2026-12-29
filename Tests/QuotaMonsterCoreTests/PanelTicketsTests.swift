import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("面板列的工單進度")
struct PanelTicketsTests {

    private let now = Date(timeIntervalSince1970: 1_000_000_000)

    private func ticket(_ id: String, _ status: BoardTicketStatus) -> BoardTicket {
        let start = now.timeIntervalSince1970 * 1000 - 600_000
        return BoardTicket(id: id, description: "範例工單", isUnnamed: false, type: "general-purpose",
                           model: "claude-sonnet-x", status: status, calls: 10, tokens: 1000,
                           wroteFiles: false, startMs: start,
                           endMs: status == .running ? nil : start + 120_000)
    }

    private func session(_ id: String, ago: TimeInterval = 5,
                         _ statuses: [BoardTicketStatus]) -> BoardSession {
        BoardSession(sessionId: id, atMs: (now.timeIntervalSince1970 - ago) * 1000,
                     project: "demo", branch: "feat/sample", callLimit: 60, tokenLimit: 200_000,
                     tickets: statuses.enumerated().map { ticket("\(id)-\($0.offset)", $0.element) })
    }

    private func progress(_ live: [BoardSession]?,
                          ids: Set<String> = ["a", "b"]) -> [String: RowTicketProgress] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return PanelTickets.progress(live: live, sessionIds: ids, now: now, calendar: calendar)
    }

    @Test("完成、總數、在跑照看板")
    func counts() {
        let got = progress([session("a", [.completed, .running, .running, .failed, .running])])
        #expect(got == ["a": RowTicketProgress(done: 1, total: 5, running: 3)])
    }

    @Test("新鮮而沒有在跑的是 0；不新鮮的是不知道（nil）")
    func runningKnownOrNot() {
        #expect(progress([session("a", [.completed, .completed])])["a"]?.running == 0)
        let stale = progress([session("a", ago: 600, [.completed, .running])])["a"]
        #expect(stale == RowTicketProgress(done: 1, total: 2, running: nil))
    }

    @Test("沒有工單、看板上沒有、超過一天沒更新：不在裡面")
    func absent() {
        #expect(progress([session("a", [])]) == [:])
        #expect(progress([]) == [:])
        #expect(progress(nil) == [:])
        #expect(progress([session("a", ago: 200_000, [.completed])]) == [:])
    }

    @Test("只回問到的 session")
    func onlyAsked() {
        let live = [session("a", [.completed]), session("b", [.running]),
                    session("c", [.completed])]
        #expect(Set(progress(live, ids: ["b", "c", "z"]).keys) == ["b", "c"])
    }

    /// 面板只看 `sync` 回傳的那一份，所以併紀錄要發生在那裡。
    @Test("看板清掉的舊工單留在紀錄裡：sync 回傳的那一份併起來算")
    func syncedSessionsCarryHistory() throws {
        let home = try BoardFixture.temporaryHome()
        let history = BoardHistory(home: home)
        _ = history.save(session("a", ago: 900, [.completed, .completed]))
        var live = session("a", [.running])
        live.tickets[0] = ticket("a-9", .running)
        let board = home.appendingPathComponent(BoardShareReader.relativeDirectory)
        try BoardFixture.write(try #require(live.encoded()), "a.json", in: board)

        #expect(progress(history.sync(now: now).sessions)["a"]
                == RowTicketProgress(done: 2, total: 3, running: 1))
    }

    @Test("認不到 session 的釘選列沒有地方可跳")
    func canJump() {
        let yes: [PinnedRow.State] = [.running, .waiting(.permission), .done(note: nil), .idle]
        for state in yes { #expect(state.canJump) }
        #expect(!PinnedRow.State.closed.canJump && !PinnedRow.State.unknown.canJump)
    }
}
