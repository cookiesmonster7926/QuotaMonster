import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("SessionOrigin.resolve —— 一個 session 是哪一種環境")
struct SessionOriginResolveTests {

    private func evidence(_ entrypoint: String? = "cli", _ hosting: RexHosting = .other,
                          app: Bool = false) -> HostEvidence {
        HostEvidence(entrypoint: entrypoint, hosting: hosting, hasOwningApp: app)
    }

    @Test("對得上 Rex 的 pane → Rex，蓋過其他證據")
    func paneWins() {
        #expect(SessionOrigin.resolve(hasRexPane: true, evidence: evidence()) == .rex)
        #expect(SessionOrigin.resolve(hasRexPane: true,
                                      evidence: evidence("claude-desktop", .herdr, app: true)) == .rex)
    }

    @Test("entrypoint 是 claude-desktop → 桌面 App，不管父行程鏈看到什麼")
    func desktopEntrypoint() {
        #expect(SessionOrigin.resolve(hasRexPane: false,
                                      evidence: evidence("claude-desktop", .other, app: true)) == .desktopApp)
        #expect(SessionOrigin.resolve(hasRexPane: false,
                                      evidence: evidence("claude-desktop", .other)) == .desktopApp)
    }

    @Test("其他 entrypoint 值與沒有 entrypoint 都不是桌面 App")
    func otherEntrypoints() {
        for value in ["cli", "sdk-cli", "claude-vscode", nil] as [String?] {
            #expect(SessionOrigin.resolve(hasRexPane: false, evidence: evidence(value, app: true))
                    == .terminal)
        }
    }

    @Test("父行程鏈有 herdr → herdr（即使走得到某個 app）")
    func herdr() {
        #expect(SessionOrigin.resolve(hasRexPane: false, evidence: evidence("cli", .herdr, app: true))
                == .herdr)
    }

    @Test("父行程鏈有 Rex server 但沒對到 pane → 仍然是 Rex")
    func rexByChain() {
        #expect(SessionOrigin.resolve(hasRexPane: false, evidence: evidence("cli", .rex)) == .rex)
    }

    @Test("父行程鏈在 Claude.app 裡面 → 桌面 App，不可以落到終端機")
    func desktopByChain() {
        #expect(SessionOrigin.resolve(hasRexPane: false,
                                      evidence: evidence("sdk-cli", .desktopApp, app: true)) == .desktopApp)
    }

    @Test("走得到一個 GUI app → 終端機；走不到 → 不知道")
    func terminalOrUnknown() {
        #expect(SessionOrigin.resolve(hasRexPane: false, evidence: evidence(app: true)) == .terminal)
        #expect(SessionOrigin.resolve(hasRexPane: false, evidence: evidence(app: false)) == .unknown)
    }

    @Test("只有 Rex 有要直接啟用的 app")
    func activationBundleId() {
        #expect(SessionOrigin.rex.activationBundleId == "com.superlogical.rex")
        for origin in [SessionOrigin.herdr, .desktopApp, .terminal, .unknown] {
            #expect(origin.activationBundleId == nil)
        }
    }

    @Test("「跳過去」：Rex 直接啟用它的 bundle id，不管父行程鏈走不走得到 app")
    func rexActivatesItsBundle() {
        for app in [false, true] {
            #expect(ActivationPlan.decide(origin: .rex, evidence: evidence("cli", .rex, app: app))
                    == .bundle("com.superlogical.rex"))
        }
    }

    @Test("「跳過去」：其他來源走得到 app 才沿父行程鏈找，走不到就什麼都不做")
    func othersWalkTheChain() {
        for origin in [SessionOrigin.herdr, .desktopApp, .terminal, .unknown] {
            #expect(ActivationPlan.decide(origin: origin, evidence: evidence(app: true)) == .ancestorApp)
            #expect(ActivationPlan.decide(origin: origin, evidence: evidence(app: false)) == .nothing)
        }
    }

    @Test("從行程樹收證據：鏈由近到遠、不含自己，遇到成環與 launchd 就停")
    func gather() {
        let parents: [Int32: Int32] = [90001: 90002, 90002: 90003, 90003: 1]
        let paths: [Int32: String] = [90001: "/x/herdr", 90002: "/bin/zsh",
                                      90003: "/y/Rex Server.app/Contents/MacOS/rex"]
        let resolver = OwningApplicationResolver(parentOf: { parents[$0] }, isApplication: { _ in false })
        #expect(resolver.ancestors(of: 90001) == [90002, 90003])
        #expect(HostEvidence.gather(pid: 90001, entrypoint: "cli", resolver: resolver,
                                    pathOf: { paths[$0] })
                == HostEvidence(entrypoint: "cli", hosting: .rex, hasOwningApp: false))

        let looped = OwningApplicationResolver(parentOf: { $0 == 90001 ? 90002 : 90001 },
                                               isApplication: { $0 == 90002 })
        #expect(looped.ancestors(of: 90001) == [90002])
        #expect(HostEvidence.gather(pid: 90001, entrypoint: nil, resolver: looped, pathOf: { _ in nil })
                == HostEvidence(entrypoint: nil, hosting: .other, hasOwningApp: true))
    }
}

@Suite("SessionOriginTracker —— Rex 沒掃到時沿用上一次，超過寬限才降級")
struct SessionOriginTrackerTests {

    private func live(_ pid: Int32, entrypoint: String = "cli",
                      startedAt: Date = Date(timeIntervalSince1970: 1_000_000)) -> LiveSession {
        LiveSession(session: ClaudeSession(pid: pid, sessionId: "s\(pid)", cwd: "/tmp/p",
                                           startedAt: startedAt, status: .idle,
                                           entrypoint: entrypoint))
    }

    private func scan(_ pids: [Int32], state: RexState = .working, failed: Int = 0) -> RexScanOutcome {
        .scanned(RexScan(hostId: "local", sessions: 1, blocks: pids.map { pid in
            RexBlock(sessionId: "session:\(pid)", windowId: "window:\(pid)", blockId: "block:\(pid)",
                     hostId: "local",
                     records: [RexRecord(state: state, id: nil, updatedAt: nil,
                                         ownerPid: pid, app: "claude-code")])
        }, failedCalls: failed, skippedBlocks: 0))
    }

    /// 行程鏈什麼都看不出來、但走得到一個 app：掉出 Rex 就會變成「終端機」。
    private let blind: (ClaudeSession) -> HostEvidence = {
        HostEvidence(entrypoint: $0.entrypoint, hosting: .other, hasOwningApp: true)
    }

    private func placement(_ tracker: inout SessionOriginTracker) -> SessionPlacement? {
        tracker.placements(for: [live(90001)], gather: blind)["s90001"]
    }

    @Test("跳不過去的：鏈上沒有 app 也不是 Rex；離開清單就忘掉")
    func unreachable() {
        var t = SessionOriginTracker()
        #expect(t.unreachable == [])
        let chains: [Int32: (RexHosting, Bool)] = [
            1: (.herdr, false), 2: (.herdr, true), 3: (.rex, false), 4: (.other, false), 5: (.other, true)]
        let gather: (ClaudeSession) -> HostEvidence = {
            HostEvidence(entrypoint: "cli", hosting: chains[$0.pid]!.0, hasOwningApp: chains[$0.pid]!.1)
        }
        _ = t.placements(for: (1...5).map { live($0) }, gather: gather)
        #expect(t.unreachable == [1, 4])
        _ = t.placements(for: [live(4)], gather: gather)
        #expect(t.unreachable == [4])
    }

    @Test("掃到了 → Rex，帶 pane 的狀態與三個 id，不是舊資料")
    func matched() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001], state: .done), pids: [90001])
        #expect(placement(&t) == SessionPlacement(
            origin: .rex,
            rexPane: RexPane(blockId: "block:90001", sessionId: "session:90001",
                             windowId: "window:90001", state: .done),
            rexStale: false))
    }

    @Test("完全沒掃到：寬限內沿用原本的判定（標成舊的），超過才降成不知道")
    func missedKeepsThenDegrades() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        for _ in 0..<SessionOriginTracker.graceScans {
            t.scanned(.missed(.timedOut), pids: [90001])
            #expect(placement(&t)?.origin == .rex)
            #expect(placement(&t)?.rexPane?.blockId == "block:90001")
            #expect(placement(&t)?.rexStale == true)
        }
        t.scanned(.missed(.timedOut), pids: [90001])
        #expect(placement(&t) == SessionPlacement(origin: .unknown, rexPane: nil, rexStale: false))
    }

    @Test("掃描不完整（有失敗的呼叫）且沒看到它 → 跟沒掃到一樣")
    func partialScanIsNotEvidenceOfAbsence() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        t.scanned(scan([], failed: 1), pids: [90001])
        #expect(placement(&t)?.origin == .rex)
        #expect(placement(&t)?.rexStale == true)
    }

    @Test("掃描不完整但看到它了 → 那是正面證據，拿新的")
    func partialScanMatchIsFresh() {
        var t = SessionOriginTracker()
        t.scanned(.missed(.timedOut), pids: [90001])
        t.scanned(scan([90001], state: .idle, failed: 2), pids: [90001])
        #expect(placement(&t)?.rexPane?.state == .idle)
        #expect(placement(&t)?.rexStale == false)
    }

    @Test("掃描到就把沒掃到的次數歸零")
    func matchResetsMisses() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        for _ in 0..<SessionOriginTracker.graceScans { t.scanned(.missed(.timedOut), pids: [90001]) }
        t.scanned(scan([90001]), pids: [90001])
        t.scanned(.missed(.timedOut), pids: [90001])
        #expect(placement(&t)?.origin == .rex)
    }

    @Test("完整的掃描裡沒有它 → 立刻改照行程鏈判")
    func completeScanRemoves() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        t.scanned(scan([]), pids: [90001])
        #expect(placement(&t) == SessionPlacement(origin: .terminal, rexPane: nil, rexStale: false))
    }

    @Test("沒被掃到過在 Rex 的 session，沒掃到不影響它的判定")
    func neverRexUnaffected() {
        var t = SessionOriginTracker()
        for _ in 0...SessionOriginTracker.graceScans { t.scanned(.missed(.notInstalled), pids: [90001]) }
        #expect(placement(&t)?.origin == .terminal)
    }

    @Test("行程鏈自己就說是 Rex 的，寬限過了還是 Rex（只是沒有 pane 狀態）")
    func chainRexSurvivesGrace() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        for _ in 0...SessionOriginTracker.graceScans { t.scanned(.missed(.timedOut), pids: [90001]) }
        let p = t.placements(for: [live(90001)]) { _ in
            HostEvidence(entrypoint: "cli", hosting: .rex, hasOwningApp: false)
        }["s90001"]
        #expect(p == SessionPlacement(origin: .rex, rexPane: nil, rexStale: false))
    }

    @Test("證據每個行程只收一次；同一個 pid 換了啟動時間就重收、舊的 pane 丟掉")
    func evidenceCachedPerProcess() {
        var t = SessionOriginTracker()
        var calls = 0
        let count: (ClaudeSession) -> HostEvidence = { _ in
            calls += 1
            return HostEvidence(entrypoint: "cli", hosting: .other, hasOwningApp: true)
        }
        _ = t.placements(for: [live(90001)], gather: count)
        t.scanned(scan([90001]), pids: [90001])
        #expect(t.placements(for: [live(90001)], gather: count)["s90001"]?.rexPane != nil)
        #expect(calls == 1)
        let reused = t.placements(for: [live(90001, startedAt: Date(timeIntervalSince1970: 2_000_000))],
                                  gather: count)
        #expect(calls == 2)
        #expect(reused["s90001"]?.rexPane == nil)
    }

    @Test("掃描被關掉：pane 的證據當場作廢，跟寬限用完一樣")
    func stoppedScanningExpiresPanes() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        t.scanningStopped()
        #expect(placement(&t) == SessionPlacement(origin: .unknown, rexPane: nil, rexStale: false))
        // 行程鏈自己說是 Rex 的還是 Rex。
        let p = t.placements(for: [live(90001)]) { _ in
            HostEvidence(entrypoint: "cli", hosting: .rex, hasOwningApp: false)
        }["s90001"]
        #expect(p?.rexPane == nil)
    }

    @Test("掃描被關掉：沒對過 pane 的照行程鏈判；再打開掃到了就回來")
    func stoppedScanningLeavesOthersAlone() {
        var t = SessionOriginTracker()
        t.scanningStopped()
        #expect(placement(&t)?.origin == .terminal)
        t.scanned(scan([90001]), pids: [90001])
        t.scanningStopped()
        t.scanned(scan([90001], state: .done), pids: [90001])
        #expect(placement(&t)?.rexPane?.state == .done)
    }

    @Test("session 不在了就忘掉它")
    func forgetsDeadSessions() {
        var t = SessionOriginTracker()
        t.scanned(scan([90001]), pids: [90001])
        _ = t.placements(for: [live(90001)], gather: blind)
        #expect(t.placements(for: [], gather: blind).isEmpty)
        #expect(placement(&t)?.rexPane == nil)
    }
}

@Suite("RexScanOutcome —— 一次 rex 執行的結果")
struct RexScanOutcomeTests {

    private func run(exit: Int32? = 0, stdout: String = "", timedOut: Bool = false,
                     launchFailed: Bool = false) -> HerdrRun {
        HerdrRun(exitCode: exit, stdout: Data(stdout.utf8), stderr: Data(),
                 timedOut: timedOut, launchFailed: launchFailed)
    }

    @Test("失敗的四種各自是「沒掃到」，讀得懂才是掃到了")
    func cases() {
        #expect(RexScanOutcome(run(exit: nil, launchFailed: true)) == .missed(.launchFailed))
        #expect(RexScanOutcome(run(exit: nil, timedOut: true)) == .missed(.timedOut))
        #expect(RexScanOutcome(run(exit: 4, stdout: #"{"blocks":[]}"#)) == .missed(.failed(4)))
        #expect(RexScanOutcome(run(stdout: "nonsense")) == .missed(.unreadable))
        #expect(RexScanOutcome(run(stdout: #"{"host_id":"h","blocks":{},"failed":0,"sessions":0}"#))
                == .scanned(RexScan(hostId: "h", sessions: 0, blocks: [], failedCalls: 0,
                                    skippedBlocks: 0)))
    }

    @Test("完整的掃描：知道本機 host、沒有失敗的呼叫、沒有丟掉的 block")
    func completeness() {
        func scan(host: String? = "h", failed: Int? = 0, skipped: Int = 0) -> RexScan {
            RexScan(hostId: host, sessions: 1, blocks: [], failedCalls: failed, skippedBlocks: skipped)
        }
        #expect(scan().isComplete)
        #expect(!scan(host: nil).isComplete)
        #expect(!scan(failed: 1).isComplete)
        #expect(!scan(failed: nil).isComplete)
        #expect(!scan(skipped: 1).isComplete)
    }
}
