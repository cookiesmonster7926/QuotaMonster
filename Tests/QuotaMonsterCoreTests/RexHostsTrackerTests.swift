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
        #expect(tracker(["win-desktop"]).due(now: t0)
                == [RexHostTarget(key: "win-desktop", label: "WIN-DESKTOP",
                                  address: "https://h-win.example.invalid")])
    }

    @Test("標籤過不了舊白名單、但有合格 https 位址的，可以讀")
    func oddLabelIsFine() {
        #expect(due(tracker(["電腦"]), t0) == ["電腦"])
    }

    @Test("清單還沒讀到、清單裡沒有的、跟這台同名的、只有 ssh、位址不合格的：都不讀")
    func neverDue() {
        var t = RexHostsTracker()
        t.select(["win-desktop"])
        #expect(t.due(now: t0) == [])
        let refused = tracker(["ghost", "mac-home", "", "ssh-box", "bad-address"])
        #expect(refused.due(now: t0) == [])
        #expect(refused.readings == [])
    }

    @Test("正常 10 秒；連續失敗退避 20、40、60、60")
    func backoff() {
        var t = tracker(["win-desktop"])
        var now = t0
        var token = t.scanStarted("WIN-DESKTOP", now: now)
        #expect(due(t, at(100)) == [])                     // 在途不重入
        t.scanned("WIN-DESKTOP", token: token, ok(), now: now)
        #expect(due(t, at(9.9)) == [])
        #expect(due(t, at(10)) == ["WIN-DESKTOP"])
        for wait in [20.0, 40, 60, 60] {
            now = now.addingTimeInterval(1000)
            token = t.scanStarted("WIN-DESKTOP", now: now)
            t.scanned("WIN-DESKTOP", token: token, .failure(.timedOut), now: now)
            #expect(due(t, now.addingTimeInterval(wait - 0.1)) == [])
            #expect(due(t, now.addingTimeInterval(wait)) == ["WIN-DESKTOP"])
        }
    }

    @Test("讀失敗保留上一次的列與時刻；從沒讀到是 nil 不是空")
    func failureKeepsRows() {
        var t = tracker(["win-desktop", "lab-box"])
        let a = t.scanStarted("WIN-DESKTOP", now: t0)
        t.scanned("WIN-DESKTOP", token: a, ok([row]), now: at(1))
        let b = t.scanStarted("WIN-DESKTOP", now: at(10))
        t.scanned("WIN-DESKTOP", token: b, .failure(.timedOut), now: at(25))
        #expect(t.readings == [
            RexHostReading(key: "lab-box", label: "LAB-BOX", sessions: nil, lastOkAt: nil, failure: nil),
            RexHostReading(key: "win-desktop", label: "WIN-DESKTOP", sessions: [row], lastOkAt: at(1),
                           failure: .timedOut)])
    }

    @Test("取消勾選就忘掉；那之前派出去的結果不收，重新勾也不收")
    func untickForgets() {
        var t = tracker(["win-desktop"])
        let old = t.scanStarted("WIN-DESKTOP", now: t0)
        t.select([])
        #expect(t.readings == [])
        t.scanned("WIN-DESKTOP", token: old, ok([row]), now: at(1))
        #expect(t.readings == [])
        t.select(["win-desktop"])
        t.scanned("WIN-DESKTOP", token: old, ok([row]), now: at(2))
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(due(t, at(2)) == ["WIN-DESKTOP"])
        // 重新派了一次之後，更早那一次才回來：它不是在途的這一次
        _ = t.scanStarted("WIN-DESKTOP", now: at(3))
        t.scanned("WIN-DESKTOP", token: old, ok([row]), now: at(4))
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(due(t, at(100)) == [])
    }

    @Test("清單讀失敗：沿用上一次的清單；清單讀成功而那台不在了：忘掉")
    func listChanges() {
        var t = tracker(["win-desktop"])
        t.listRead(.failure(.timedOut), now: at(60))
        #expect(due(t, at(60)) == ["WIN-DESKTOP"])
        #expect(t.listFailure == .timedOut)
        t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: [])), now: at(120))
        #expect(due(t, at(120)) == [])
        #expect(t.readings == [])
        #expect(t.listFailure == nil)
    }

    // MARK: - 同一台重複

    private func scanned(_ t: inout RexHostsTracker, _ label: String, hostId: String?) {
        let token = t.scanStarted(label, now: t0)
        t.scanned(label, token: token, ok([row], hostId: hostId), now: at(1))
    }

    private let both: Set<String> = ["win-desktop", "lab-box"]

    @Test("兩台回報同一個 host_id：只算清單順序在前的那台（兩台都照掃）")
    func sameHostIdCountsOnce() {
        var t = tracker(both)
        scanned(&t, "WIN-DESKTOP", hostId: "host:same")
        scanned(&t, "LAB-BOX", hostId: "host:same")
        #expect(t.readings.map(\.key) == ["lab-box"])
        #expect(due(t, at(30)) == ["LAB-BOX", "WIN-DESKTOP"])
        // 後來發現不是同一台了：兩台都回來
        scanned(&t, "LAB-BOX", hostId: "host:other")
        #expect(t.readings.map(\.key) == ["lab-box", "win-desktop"])
    }

    @Test("host_id 不知道時不併")
    func unknownHostIdIsNotMerged() {
        var t = tracker(both)
        scanned(&t, "WIN-DESKTOP", hostId: nil)
        scanned(&t, "LAB-BOX", hostId: nil)
        #expect(t.readings.map(\.key) == ["lab-box", "win-desktop"])
    }

    @Test("等於本機 host_id 的不算；本機的還不知道時照算")
    func localHostIdExcluded() {
        var t = tracker(both)
        scanned(&t, "WIN-DESKTOP", hostId: "host:mac")
        scanned(&t, "LAB-BOX", hostId: "host:lab")
        #expect(t.readings.map(\.key) == ["lab-box", "win-desktop"])
        t.localHostId = "host:mac"
        #expect(t.readings.map(\.key) == ["lab-box"])
    }

    @Test("讀失敗時沿用上一次的 host_id：重複的那台不會因此冒出來")
    func failureKeepsHostId() {
        var t = tracker(both)
        scanned(&t, "WIN-DESKTOP", hostId: "host:same")
        scanned(&t, "LAB-BOX", hostId: "host:same")
        let token = t.scanStarted("LAB-BOX", now: at(10))
        t.scanned("LAB-BOX", token: token, .failure(.timedOut), now: at(25))
        #expect(t.readings.map(\.key) == ["lab-box"])
        #expect(t.readings.map(\.failure) == [.timedOut])
    }
}
