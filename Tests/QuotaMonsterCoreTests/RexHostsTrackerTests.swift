import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("RexHostsTracker —— 什麼時候讀、讀哪幾台")
struct RexHostsTrackerTests {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private static func https(_ id: String, _ label: String) -> RexHost {
        RexHost(id: id, label: label, httpsAddress: "https://\(id).example.invalid")
    }

    private let hosts = RexHosts(homeLabel: "MAC-HOME", hosts: [
        https("h-win", "WIN-DESKTOP"), https("h-lab", "LAB-BOX"), https("h-me", "mac-home"),
        https("h-odd", "電腦"),
        RexHost(id: "h-ssh", label: "SSH-BOX", httpsAddress: nil, sshOnly: true),
        RexHost(id: "h-bad", label: "BAD-ADDRESS", httpsAddress: "ssh://bad.example.invalid")])
    private let row = RemoteSession(title: nil, project: nil, status: .working)

    private func ok(_ rows: [RemoteSession] = [], hostId: String? = nil) -> Result<RexRemoteScan, RexMiss> {
        .success(RexRemoteScan(hostId: hostId, sessions: rows))
    }

    private func due(_ t: RexHostsTracker, _ now: Date) -> [String] { t.due(now: now).map(\.label) }

    private static let win = "rex:h-win"
    private static let lab = "rex:h-lab"
    private var win: String { Self.win }
    private var lab: String { Self.lab }

    private func tracker(_ keys: Set<String>) -> RexHostsTracker {
        var t = RexHostsTracker()
        t.select(keys)
        t.listRead(.success(hosts), now: t0)
        return t
    }

    @Test("清單 60 秒讀一次、不重入")
    func listSchedule() {
        var t = RexHostsTracker()
        #expect(t.listDue(now: t0))
        t.listStarted(now: t0)
        #expect(!t.listDue(now: at(100)))
        t.listRead(.success(hosts), now: at(1))
        #expect(!t.listDue(now: at(59)))
        #expect(t.listDue(now: at(60)))
    }

    @Test("沒勾就沒有任何一台要讀；勾了才有，帶著清單裡的原樣標籤與 https 位址")
    func onlyTicked() {
        #expect(tracker([]).due(now: t0) == [])
        #expect(tracker([win]).due(now: t0)
                == [RexHostTarget(key: "rex:h-win", label: "WIN-DESKTOP",
                                  address: "https://h-win.example.invalid")])
    }

    @Test("標籤過不了舊白名單、但有合格 https 位址的，可以讀")
    func oddLabelIsFine() {
        #expect(due(tracker(["rex:h-odd"]), t0) == ["電腦"])
    }

    @Test("清單還沒讀到、清單裡沒有的、跟這台同名的、只有 ssh、位址不合格的、用名字指的：都不讀")
    func neverDue() {
        var t = RexHostsTracker()
        t.select([win])
        #expect(t.due(now: t0) == [])
        let refused = tracker(["rex:ghost", "rex:h-me", "", "rex:h-ssh", "rex:h-bad",
                               "win-desktop", "h-win", "herdr:h-win"])
        #expect(refused.due(now: t0) == [])
        #expect(refused.readings == [])
    }

    @Test("正常 10 秒；連續失敗退避 20、40、60、60")
    func backoff() {
        var t = tracker([win])
        var now = t0
        var token = t.scanStarted(win, now: now)
        #expect(due(t, at(100)) == [])                     // 在途不重入
        t.scanned(win, token: token, ok(), now: now)
        #expect(due(t, at(9.9)) == [])
        #expect(due(t, at(10)) == ["WIN-DESKTOP"])
        for wait in [20.0, 40, 60, 60] {
            now = now.addingTimeInterval(1000)
            token = t.scanStarted(win, now: now)
            t.scanned(win, token: token, .failure(.timedOut), now: now)
            #expect(due(t, now.addingTimeInterval(wait - 0.1)) == [])
            #expect(due(t, now.addingTimeInterval(wait)) == ["WIN-DESKTOP"])
        }
    }

    @Test("讀失敗保留上一次的列與時刻；從沒讀到是 nil 不是空")
    func failureKeepsRows() {
        var t = tracker([win, lab])
        let a = t.scanStarted(win, now: t0)
        t.scanned(win, token: a, ok([row]), now: at(1))
        let b = t.scanStarted(win, now: at(10))
        t.scanned(win, token: b, .failure(.timedOut), now: at(25))
        #expect(t.readings == [
            RexHostReading(key: lab, label: "LAB-BOX", sessions: nil, lastOkAt: nil, failure: nil),
            RexHostReading(key: win, label: "WIN-DESKTOP", sessions: [row], lastOkAt: at(1),
                           failure: .timedOut)])
    }

    @Test("取消勾選就忘掉；那之前派出去的結果不收，重新勾也不收")
    func untickForgets() {
        var t = tracker([win])
        let old = t.scanStarted(win, now: t0)
        t.select([])
        #expect(t.readings == [])
        t.scanned(win, token: old, ok([row]), now: at(1))
        #expect(t.readings == [])
        t.select([win])
        t.scanned(win, token: old, ok([row]), now: at(2))
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(due(t, at(2)) == ["WIN-DESKTOP"])
        // 重新派了一次之後，更早那一次才回來：它不是在途的這一次
        _ = t.scanStarted(win, now: at(3))
        t.scanned(win, token: old, ok([row]), now: at(4))
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(due(t, at(100)) == [])
    }

    @Test("清單讀失敗：沿用上一次的清單；清單讀成功而那台不在了：忘掉")
    func listChanges() {
        var t = tracker([win])
        t.listRead(.failure(.timedOut), now: at(60))
        #expect(due(t, at(60)) == ["WIN-DESKTOP"])
        #expect(t.listFailure == .timedOut)
        t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: [])), now: at(120))
        #expect(due(t, at(120)) == [])
        #expect(t.readings == [])
        #expect(t.listFailure == nil)
    }

    // MARK: - 同一台重複

    private func scanned(_ t: inout RexHostsTracker, _ key: String, hostId: String?) {
        let token = t.scanStarted(key, now: t0)
        t.scanned(key, token: token, ok([row], hostId: hostId), now: at(1))
    }

    private let both: Set<String> = [win, lab]

    @Test("兩台回報同一個 host_id：只算清單順序在前的那台（兩台都照掃）")
    func sameHostIdCountsOnce() {
        var t = tracker(both)
        scanned(&t, win, hostId: "host:same")
        scanned(&t, lab, hostId: "host:same")
        #expect(t.readings.map(\.key) == [lab])
        #expect(due(t, at(30)) == ["LAB-BOX", "WIN-DESKTOP"])
        // 後來發現不是同一台了：兩台都回來
        scanned(&t, lab, hostId: "host:other")
        #expect(t.readings.map(\.key) == [lab, win])
    }

    @Test("host_id 不知道時不併")
    func unknownHostIdIsNotMerged() {
        var t = tracker(both)
        scanned(&t, win, hostId: nil)
        scanned(&t, lab, hostId: nil)
        #expect(t.readings.map(\.key) == [lab, win])
    }

    @Test("等於本機 host_id 的不算；本機的還不知道時照算")
    func localHostIdExcluded() {
        var t = tracker(both)
        scanned(&t, win, hostId: "host:mac")
        scanned(&t, lab, hostId: "host:lab")
        #expect(t.readings.map(\.key) == [lab, win])
        t.localHostId = "host:mac"
        #expect(t.readings.map(\.key) == [lab])
    }

    @Test("讀失敗時沿用上一次的 host_id：重複的那台不會因此冒出來")
    func failureKeepsHostId() {
        var t = tracker(both)
        scanned(&t, win, hostId: "host:same")
        scanned(&t, lab, hostId: "host:same")
        let token = t.scanStarted(lab, now: at(10))
        t.scanned(lab, token: token, .failure(.timedOut), now: at(25))
        #expect(t.readings.map(\.key) == [lab])
        #expect(t.readings.map(\.failure) == [.timedOut])
    }

    // MARK: - Rex 不見了

    private func readOnce() -> RexHostsTracker {
        var t = tracker([win])
        t.listStarted(now: t0)
        t.listRead(.success(hosts), now: t0)
        let token = t.scanStarted(win, now: t0)
        t.scanned(win, token: token, ok([row], hostId: "h1"), now: t0)
        #expect(t.readings.first?.sessions == [row])
        return t
    }

    @Test("沒裝 Rex：清單與各台讀到的一起丟掉；裝回來馬上重讀")
    func notInstalledForgetsEverything() {
        var t = readOnce()
        t.listRead(.failure(.notInstalled), now: at(5))
        #expect(t.hosts == nil)
        #expect(t.listFailure == .notInstalled)
        #expect(t.readings == [])
        #expect(t.due(now: at(100)) == [])
        #expect(t.listDue(now: at(6)))
        // 畫面：勾著的那台寫得出「沒裝 Rex」，它的 session 與計數不在
        var p = Preferences.empty
        p.setMachine(win, shown: true, name: "WIN-DESKTOP")
        let board = MachineBoard(preferences: p, rex: t, herdr: nil, local: MachineCounts(), now: at(5))
        #expect(board.offline.map(\.caption) == ["沒裝 Rex"])
        #expect(board.sessions == [])
        #expect(board.remoteCounts == MachineCounts())
        // 清單回來，那一台從「沒讀過」開始，不是舊資料
        t.listRead(.success(hosts), now: at(7))
        #expect(t.readings.map(\.sessions) == [nil])
    }

    @Test("清單的其他失敗照舊保留", arguments: [RexMiss.timedOut, .launchFailed, .unreadable, .failed(4)])
    func otherListFailuresKeep(miss: RexMiss) {
        var t = readOnce()
        t.listRead(.failure(miss), now: at(5))
        #expect(t.hosts == hosts)
        #expect(t.readings.first?.sessions == [row])
        #expect(!t.listDue(now: at(6)))
    }
}
