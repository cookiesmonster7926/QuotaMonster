import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("MachineBoard —— 多台電腦併成一份")
struct MachineBoardTests {

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func host(_ label: String, id: String, https: Bool = true) -> RexHost {
        RexHost(id: id, label: label,
                httpsAddress: https ? "https://\(label.lowercased()).example.invalid" : nil,
                sshOnly: !https)
    }

    /// `host(_:id:)` 的 key。
    private static func rexKey(_ id: String) -> String { MachineCatalog.rexKey(id) }
    /// 只有一台 Rex（id 1）時勾它或取消它。
    private static func one(_ shown: Bool, herdr: Bool = false) -> Preferences {
        prefs([rexKey("1"): shown], herdr: herdr)
    }

    private static func prefs(_ ticks: [String: Bool] = [:], herdr: Bool = false) -> Preferences {
        var p = Preferences.empty
        for (k, v) in ticks { p.setMachine(k, shown: v) }
        if herdr { p.showsRemoteSessions = true }
        return p
    }

    private static func rex(_ p: Preferences, _ hosts: [RexHost]) -> RexHostsTracker {
        var t = RexHostsTracker()
        t.localHostId = "local"
        t.select(p.tickedMachineKeys)
        t.listStarted(now: t0)
        t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: hosts)), now: t0)
        return t
    }

    private static func read(_ t: inout RexHostsTracker, _ id: String, hostId: String,
                             _ rows: [RemoteSession], at: Date = t0) {
        let token = t.scanStarted(rexKey(id), now: at)
        t.scanned(rexKey(id), token: token, .success(RexRemoteScan(hostId: hostId, sessions: rows)),
                  now: at)
    }

    private static func fail(_ t: inout RexHostsTracker, _ id: String, at: Date = t0) {
        let token = t.scanStarted(rexKey(id), now: at)
        t.scanned(rexKey(id), token: token, .failure(.timedOut), now: at)
    }

    private static func herdr(_ label: String, _ rows: [RemoteSession]) -> RemoteTracker {
        var t = RemoteTracker()
        t.machinesRead(.success([RemoteMachineInfo(id: "m1", label: label)]), now: t0)
        t.agentsRead(machineId: "m1", .success(rows), now: t0)
        return t
    }

    private static func row(_ title: String?, _ status: RemoteStatus = .idle,
                            project: String? = nil) -> RemoteSession {
        RemoteSession(title: title, project: project, status: status)
    }

    private static func board(_ p: Preferences, rex: RexHostsTracker? = nil, herdr: RemoteTracker? = nil,
                              after: TimeInterval = 0) -> MachineBoard {
        MachineBoard(preferences: p, rex: rex, herdr: herdr,
                     local: MachineCounts(sessions: 1, idle: 1), now: t0.addingTimeInterval(after))
    }

    @Test("列帶電腦名、來源、標題、狀態、讀到的時間；分區照狀態")
    func rowsAndSections() throws {
        let p = Self.one(true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        Self.read(&t, "1", hostId: "w", [
            Self.row("甲", .blocked), Self.row("乙", .working), Self.row("丙", .done),
            Self.row("丁", .idle), Self.row(nil, .unknown)])
        let b = Self.board(p, rex: t)
        try #require(b.sessions.count == 5)
        let first = b.sessions[0]
        #expect(first.machineName == "WIN-DESKTOP")
        #expect(first.source == .rex)
        #expect(first.title == "甲")
        #expect(first.project == nil)
        #expect(first.lastReadAt == Self.t0)
        let s = PanelSections(b.sessions.map(\.summary))
        #expect(s.needsYou.map(\.id) == [b.sessions[0].id])
        #expect(s.running.map(\.id) == [b.sessions[1].id])
        #expect(s.idle.map(\.id) == b.sessions[2...].map(\.id))
        #expect(b.sessions[4].status == .unknown)
        #expect(b.sessions[4].title == nil)
        #expect(b.remoteCounts == MachineCounts(sessions: 5, needsYou: 1, running: 1, idle: 3))
        #expect(b.choices.last?.counts == b.remoteCounts)
        #expect(Set(b.sessions.map(\.id)).count == 5)
    }

    @Test("同名的列 id 不撞；標題前面的符號換了 id 不變")
    func stableIds() {
        let p = Self.one(true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        Self.read(&t, "1", hostId: "w", [Self.row("✳ 甲"), Self.row("✳ 甲")])
        let before = Self.board(p, rex: t).sessions.map(\.id)
        #expect(Set(before).count == 2)
        Self.read(&t, "1", hostId: "w", [Self.row("⠂ 甲", .working), Self.row("⠂ 甲")])
        #expect(Self.board(p, rex: t).sessions.map(\.id) == before)
    }

    @Test("沒勾的：清單上有、列與計數都沒有")
    func untickedNotCounted() throws {
        let p = Self.prefs([Self.rexKey("1"): false, "herdr:m1": false], herdr: true)
        let b = Self.board(p, rex: Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")]),
                           herdr: Self.herdr("WIN-DESKTOP", [Self.row("甲", .blocked)]))
        #expect(b.sessions.isEmpty)
        #expect(b.offline.isEmpty)
        #expect(b.remoteCounts == MachineCounts())
        let c = try #require(b.choices.last)
        #expect(!c.isThisMac)
        #expect(!c.isShown)
        #expect(c.state == .off)
        #expect(c.counts == nil)
    }

    @Test("這台 Mac 永遠第一；取消勾選就沒有計數")
    func thisMac() throws {
        let on = try #require(Self.board(.empty).choices.first)
        #expect(on.isThisMac && on.isShown)
        #expect(on.state == .local)
        #expect(on.counts == MachineCounts(sessions: 1, idle: 1))
        let off = try #require(Self.board(Self.prefs(["": false])).choices.first)
        #expect(!off.isShown)
        #expect(off.counts == nil)
    }

    @Test("連不上：session 不列，出一筆「連不上 · 多久前」，不可以整台消失")
    func unreachable() throws {
        let p = Self.one(true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        Self.read(&t, "1", hostId: "w", [Self.row("甲", .blocked)])
        Self.fail(&t, "1", at: Self.t0.addingTimeInterval(10))
        let b = Self.board(p, rex: t, after: 240)
        #expect(b.sessions.isEmpty)
        let n = try #require(b.offline.first)
        #expect(n.name == "WIN-DESKTOP")
        #expect(n.state == .unreachable(lastSeenAt: Self.t0))
        #expect(n.caption == "連不上 · 4 分前最後看到")
        #expect(b.choices.last?.counts == nil)
    }

    @Test("從沒讀到過是另一種；還沒讀完第一次不算讀不到")
    func neverReadAndLoading() {
        let p = Self.one(true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        let loading = Self.board(p, rex: t)
        #expect(loading.choices.last?.state == .loading)
        #expect(loading.offline.isEmpty)
        Self.fail(&t, "1")
        let failed = Self.board(p, rex: t)
        #expect(failed.choices.last?.state == .neverRead)
        #expect(failed.offline.map(\.caption) == ["還沒讀到 · 連不上"])
    }

    @Test("Rex 讀得到就只算 Rex；Rex 讀不到改用 herdr；不重複")
    func rexWinsOverHerdr() {
        let p = Self.one(true, herdr: true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        let h = Self.herdr("win-desktop", [Self.row("經 herdr", project: "proj")])
        // Rex 還沒讀到：用 herdr
        #expect(Self.board(p, rex: t, herdr: h).sessions.map(\.source) == [.herdr])
        Self.read(&t, "1", hostId: "w", [Self.row("經 Rex")])
        let both = Self.board(p, rex: t, herdr: h)
        #expect(both.sessions.map(\.title) == ["經 Rex"])
        #expect(both.remoteCounts.sessions == 1)
        #expect(both.choices.count == 2)
        Self.fail(&t, "1")
        let fallback = Self.board(p, rex: t, herdr: h)
        #expect(fallback.sessions.map(\.title) == ["經 herdr"])
        #expect(fallback.sessions.map(\.project) == ["proj"])
        #expect(fallback.offline.isEmpty)
    }

    @Test("兩條路都讀不到：一筆通知，時間取比較新的")
    func bothFail() {
        let p = Self.one(true, herdr: true)
        var t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        Self.read(&t, "1", hostId: "w", [], at: Self.t0.addingTimeInterval(-600))
        Self.fail(&t, "1")
        var h = Self.herdr("WIN-DESKTOP", [])
        h.agentsRead(machineId: "m1", .failure(.timedOut), now: Self.t0.addingTimeInterval(5))
        let b = Self.board(p, rex: t, herdr: h)
        #expect(b.offline.map(\.state) == [.unreachable(lastSeenAt: Self.t0)])
    }

    @Test("herdr server 沒在跑：舊的列不當成現在的")
    func herdrServerDown() {
        var h = Self.herdr("WIN-DESKTOP", [Self.row("甲")])
        h.machinesRead(.failure(.serverNotRunning), now: Self.t0)
        let b = Self.board(Self.prefs(herdr: true), herdr: h)
        #expect(b.sessions.isEmpty)
        #expect(b.offline.count == 1)
    }

    @Test("舊的 herdr 開關：看得到的照樣看得到，走 herdr，不改用 Rex 連")
    func legacyHerdr() {
        let p = Self.prefs(herdr: true)
        let t = Self.rex(p, [Self.host("WIN-DESKTOP", id: "1")])
        let b = Self.board(p, rex: t, herdr: Self.herdr("WIN-DESKTOP", [Self.row("甲")]))
        #expect(b.sessions.map(\.source) == [.herdr])
        #expect(t.due(now: Self.t0).isEmpty)
    }

    @Test("清單裡同一個 id 的兩筆是同一台：一筆、一個 key")
    func duplicatesByListId() throws {
        let p = Self.prefs([Self.rexKey("7"): true])
        var t = Self.rex(p, [Self.host("WIN-A", id: "7"), Self.host("WIN-B", id: "7")])
        Self.read(&t, "7", hostId: "w", [Self.row("甲")])
        let b = Self.board(p, rex: t)
        try #require(b.choices.count == 2)
        #expect(b.choices[1].keys == ["rex:7"])
        #expect(b.choices[1].isShown)
        #expect(b.sessions.map(\.title) == ["甲"])
    }

    @Test("清單 id 不同、掃到的 host_id 相同：併成一筆；留讀得到的那個讀數；取消之後仍併著")
    func duplicatesByScannedId() {
        var p = Self.prefs([Self.rexKey("1"): true, Self.rexKey("2"): true])
        var t = Self.rex(p, [Self.host("WIN-A", id: "1"), Self.host("WIN-B", id: "2")])
        Self.read(&t, "1", hostId: "w", [Self.row("舊")])
        Self.fail(&t, "1")
        Self.read(&t, "2", hostId: "w", [Self.row("甲")])
        let b = Self.board(p, rex: t)
        #expect(b.choices.count == 2)
        #expect(b.choices.last?.keys == ["rex:1", "rex:2"])
        #expect(b.sessions.map(\.title) == ["甲"])
        #expect(b.offline.isEmpty)
        p.setMachine(Self.rexKey("1"), shown: false)
        p.setMachine(Self.rexKey("2"), shown: false)
        t.select(p.tickedMachineKeys)
        let off = Self.board(p, rex: t)
        #expect(off.choices.count == 2)
        #expect(off.sessions.isEmpty)
    }

    @Test("清單裡的某一筆就是這台 Mac（host_id 相同）：不列、不重複算")
    func aliasOfThisMac() {
        let p = Self.one(true)
        var t = Self.rex(p, [Self.host("MAC-AGAIN", id: "1")])
        Self.read(&t, "1", hostId: "local", [Self.row("甲")])
        let b = Self.board(p, rex: t)
        #expect(b.choices.map(\.isThisMac) == [true])
        #expect(b.sessions.isEmpty)
    }

    @Test("只有 ssh 的主機：列出、標原因")
    func unsupported() {
        let b = Self.board(.empty, rex: Self.rex(.empty, [Self.host("SSH-BOX", id: "1", https: false)]))
        #expect(b.choices.last?.state == .unsupported(MachineCatalog.sshOnlyReason))
        #expect(b.choices.last?.isShown == false)
    }

    @Test("RemoteTracker：取消勾選的不讀、不畫、舊列丟掉，在途的結果不收")
    func herdrHide() {
        var h = Self.herdr("WIN-DESKTOP", [Self.row("甲")])
        h.hide(["herdr:m1"])
        let later = Self.t0.addingTimeInterval(600)
        #expect(h.dueMachines(now: later).isEmpty)
        #expect(h.view(now: later) == .hidden)
        h.agentsRead(machineId: "m1", .success([Self.row("在途")]), now: later)
        h.hide([])
        #expect(h.dueMachines(now: later) == ["m1"])
        #expect(Self.board(Self.prefs(herdr: true), herdr: h).sessions.isEmpty)
    }

    @Test("GlyphState 加上別台在等你的數目")
    func glyphAdds() {
        let g = GlyphState(fiveHourRemaining: 0.5, sevenDayRemaining: 0.4, runningAgents: 2,
                           blockedSessions: 1, exhausted: false, freshness: .live,
                           gaugeWindows: [.sevenDay])
        let out = g.adding(blockedSessions: 2)
        #expect(out.blockedSessions == 3)
        #expect(out.gaugeWindows == [.sevenDay])
        #expect(out.runningAgents == 2)
        #expect(g.adding(blockedSessions: 0) == g)
    }
}
