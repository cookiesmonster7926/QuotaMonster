import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("SessionAccountResolver")
struct SessionAccountResolverTests {

    /// 行程表的替身：每個 pid 的啟動時間與設定目錄，加上被讀了幾次。
    private final class Processes: @unchecked Sendable {
        var start: [Int32: Date] = [:]
        var dir: [Int32: ProcessConfigDir] = [:]
        var reads: [Int32] = []
        /// 讀環境的當下要做的事（模擬行程在讀的途中被換掉）。
        var duringRead: (() -> Void)?

        func resolver() -> SessionAccountResolver {
            SessionAccountResolver(
                startTimeOf: { self.start[$0] },
                configDirOf: { pid in
                    self.reads.append(pid)
                    self.duringRead?()
                    return self.dir[pid] ?? .unknown
                })
        }
    }

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func live(_ pid: Int32, entrypoint: String? = "cli", startedAt: Date? = nil) -> LiveSession {
        LiveSession(session: ClaudeSession(pid: pid, sessionId: "s\(pid)", cwd: "/tmp/p",
                                           startedAt: startedAt ?? t0, status: .idle,
                                           entrypoint: entrypoint))
    }

    private func terminal(_: ClaudeSession) -> SessionOrigin { .terminal }

    private func processes(_ pairs: [Int32: ProcessConfigDir]) -> Processes {
        let p = Processes()
        for (pid, dir) in pairs {
            p.start[pid] = t0
            p.dir[pid] = dir
        }
        return p
    }

    @Test("CLI session 用行程環境的結果，依 sessionId 回")
    func cliSessions() {
        let p = processes([90001: .default, 90002: .directory("/tmp/.claude-acct-b"), 90003: .unknown])
        var r = p.resolver()
        let out = r.resolve([live(90001), live(90002, entrypoint: "sdk-cli"), live(90003, entrypoint: nil)],
                            origin: terminal)
        #expect(out == ["s90001": .default,
                        "s90002": .directory("/tmp/.claude-acct-b"),
                        "s90003": .unknown])
    }

    @Test("註冊表說是桌面 App → unknown，不讀它的環境")
    func desktopEntrypointIsUnknown() {
        let p = processes([90001: .default])
        var r = p.resolver()
        #expect(r.resolve([live(90001, entrypoint: "claude-desktop")], origin: terminal)
                == ["s90001": .unknown])
        #expect(p.reads.isEmpty)
    }

    @Test("來源判定說是桌面 App → unknown，即使先前已經快取過")
    func desktopOriginIsUnknown() {
        let p = processes([90001: .default])
        var r = p.resolver()
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .default])
        #expect(r.resolve([live(90001)], origin: { _ in .desktopApp }) == ["s90001": .unknown])
    }

    @Test("遠端 session 沒有本機行程 → unknown")
    func remoteIsUnknown() {
        let remote = RemoteSession(title: nil, project: "paper", status: .idle)
        #expect(SessionAccountResolver.resolve(remote: remote) == .unknown)
    }

    @Test("確定的結果只讀一次")
    func definiteResultsAreCached() {
        let p = processes([90001: .default, 90002: .directory("/tmp/acct-b")])
        var r = p.resolver()
        let sessions = [live(90001), live(90002)]
        let first = r.resolve(sessions, origin: terminal)
        let second = r.resolve(sessions, origin: terminal)
        #expect(first == second)
        #expect(second == ["s90001": .default, "s90002": .directory("/tmp/acct-b")])
        #expect(p.reads == [90001, 90002])
    }

    @Test("unknown 不快取，下一拍再試")
    func unknownIsRetried() {
        let p = processes([90001: .unknown])
        var r = p.resolver()
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
        p.dir[90001] = .directory("/tmp/acct-b")
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .directory("/tmp/acct-b")])
        #expect(p.reads == [90001, 90001])
    }

    @Test("pid 被重用（啟動時間換了）就重讀，舊結果不沿用")
    func pidReuseRereads() {
        let p = processes([90001: .directory("/tmp/acct-b")])
        var r = p.resolver()
        _ = r.resolve([live(90001)], origin: terminal)
        // 註冊表的 startedAt 還在容差內：只有行程的啟動時間分得出這是另一個行程。
        p.start[90001] = t0.addingTimeInterval(1)
        p.dir[90001] = .default
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .default])
        p.start[90001] = t0.addingTimeInterval(2)
        p.dir[90001] = .unknown
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
    }

    @Test("行程不在了 → unknown，即使先前已經快取過")
    func goneProcessIsUnknown() {
        let p = processes([90001: .default])
        var r = p.resolver()
        _ = r.resolve([live(90001)], origin: terminal)
        p.start[90001] = nil
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
        #expect(p.reads == [90001])
    }

    @Test("行程的啟動時間對不上註冊表 → 那個 pid 已經是別人的，不讀")
    func mismatchedRegistryRecordIsUnknown() {
        let p = processes([90001: .default])
        var r = p.resolver()
        let edge = ProcessLiveness.reuseTolerance
        p.start[90001] = t0.addingTimeInterval(edge)
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
        p.start[90001] = t0.addingTimeInterval(-edge)
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
        #expect(p.reads.isEmpty)
        p.start[90001] = t0.addingTimeInterval(-edge + 1)
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .default])
    }

    @Test("讀的途中 pid 換了行程 → 這次的結果作廢、不快取")
    func swappedDuringReadIsDiscarded() {
        let p = processes([90001: .default])
        var r = p.resolver()
        p.duringRead = { p.start[90001] = self.t0.addingTimeInterval(1) }
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .unknown])
        p.duringRead = nil
        p.dir[90001] = .directory("/tmp/acct-b")
        #expect(r.resolve([live(90001)], origin: terminal) == ["s90001": .directory("/tmp/acct-b")])
    }

    @Test("不在清單裡的 session 就忘掉")
    func forgetsAbsentSessions() {
        let p = processes([90001: .default])
        var r = p.resolver()
        _ = r.resolve([live(90001)], origin: terminal)
        #expect(r.resolve([], origin: terminal).isEmpty)
        _ = r.resolve([live(90001)], origin: terminal)
        #expect(p.reads == [90001, 90001])
    }
}
