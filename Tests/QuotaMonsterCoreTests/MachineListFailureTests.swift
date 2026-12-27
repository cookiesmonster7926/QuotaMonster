import Foundation
import Testing
@testable import QuotaMonsterCore

/// 勾了、但沒有任何清單講得出它在哪的電腦：不可以整台消失。
@Suite("MachineBoard —— 電腦清單讀不到")
struct MachineListFailureTests {

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// `ticks` 寫名字；`host(_:)` 的 id 就是名字，key 是 `rex:<名字>`，記下的名字是它。
    private static func prefs(_ ticks: [String: Bool], herdr: Bool = false,
                              rexOn: Bool = true) -> Preferences {
        var p = Preferences.empty
        for (k, v) in ticks {
            p.setMachine(k.isEmpty ? k : MachineCatalog.rexKey(k), shown: v, name: k)
        }
        if herdr { p.showsRemoteSessions = true }
        if !rexOn { p.readsRexStatus = false }
        return p
    }

    private static func host(_ label: String) -> RexHost {
        RexHost(id: label.lowercased(), label: label,
                httpsAddress: "https://\(label.lowercased()).example.invalid")
    }

    /// - Parameter results: 依序收到的清單讀取結果；空的＝第一次還在讀。
    private static func rex(_ p: Preferences,
                            _ results: [Result<RexHosts, RexMiss>]) -> RexHostsTracker {
        var t = RexHostsTracker()
        t.select(p.tickedMachineKeys)
        t.listStarted(now: t0)
        for r in results { t.listRead(r, now: t0) }
        return t
    }

    private static func list(_ labels: String..., home: String = "MAC-HOME")
        -> Result<RexHosts, RexMiss> {
        .success(RexHosts(homeLabel: home, hosts: labels.map(host)))
    }

    private static func board(_ p: Preferences, rex: RexHostsTracker?,
                              herdr: RemoteTracker? = nil) -> MachineBoard {
        MachineBoard(preferences: p, rex: rex, herdr: herdr,
                     local: MachineCounts(sessions: 1, idle: 1), now: t0)
    }

    @Test("清單一次都沒讀成功：勾的那台留一筆、出一行原因")
    func listNeverRead() throws {
        let p = Self.prefs(["win-desktop": true])
        let b = Self.board(p, rex: Self.rex(p, [.failure(.timedOut)]))
        let c = try #require(b.missing.first)
        #expect(b.missing.count == 1)
        #expect(c.keys == ["rex:win-desktop"])
        #expect(c.name == "win-desktop")
        #expect(c.isShown && !c.isThisMac)
        #expect(c.counts == nil)
        #expect(c.state == .noList("讀不到 Rex 的電腦清單 · 逾時"))
        #expect(b.offline.map(\.name) == ["win-desktop"])
        #expect(b.offline.map(\.caption) == ["讀不到 Rex 的電腦清單 · 逾時"])
        #expect(b.remoteCounts == MachineCounts())
    }

    @Test("原因分得開：沒裝 Rex、讀取關著、讀不懂、執行不了、回了非 0")
    func reasons() {
        let p = Self.prefs(["win-desktop": true])
        func captions(_ miss: RexMiss) -> [String] {
            Self.board(p, rex: Self.rex(p, [.failure(miss)])).offline.map(\.caption)
        }
        #expect(captions(.notInstalled) == ["沒裝 Rex"])
        #expect(captions(.unreadable) == ["讀不到 Rex 的電腦清單 · 回應讀不懂"])
        #expect(captions(.launchFailed) == ["讀不到 Rex 的電腦清單 · 執行不了 rex"])
        #expect(captions(.failed(4)) == ["讀不到 Rex 的電腦清單"])
        let off = Self.prefs(["win-desktop": true], rexOn: false)
        let b = Self.board(off, rex: nil)
        #expect(b.offline.map(\.caption) == ["Rex 狀態讀取關著"])
        #expect(b.missing.map(\.state) == [.noList("Rex 狀態讀取關著")])
    }

    @Test("好幾台一起看不到：清單上各留一筆，面板只出一行")
    func severalShareOneLine() {
        let p = Self.prefs(["win-desktop": true, "lab-box": true])
        let b = Self.board(p, rex: Self.rex(p, [.failure(.timedOut)]))
        #expect(b.missing.map(\.id) == ["rex:lab-box", "rex:win-desktop"])
        #expect(b.offline.map(\.name) == ["2 台電腦"])
    }

    @Test("一台別台電腦都沒勾：不出那一行")
    func nothingTicked() {
        for p in [Self.prefs([:]), Self.prefs(["win-desktop": false, "": false]),
                  Self.prefs(["": true], rexOn: false)] {
            let b = Self.board(p, rex: p.rexStatusOn ? Self.rex(p, [.failure(.timedOut)]) : nil)
            #expect(b.offline.isEmpty)
            #expect(b.missing.isEmpty)
        }
    }

    @Test("第一次還沒讀完、或還沒開始讀：不算失敗")
    func stillLoading() {
        let p = Self.prefs(["win-desktop": true])
        for rex in [Self.rex(p, []), nil] {
            let b = Self.board(p, rex: rex)
            #expect(b.offline.isEmpty)
            #expect(b.missing.map(\.state) == [.loading])
        }
    }

    @Test("清單讀得到、裡面沒有勾過的那台：留一筆並說「清單裡沒有」")
    func notInList() {
        let p = Self.prefs(["gone-box": true, "win-desktop": true])
        // 之後又讀失敗一次：照上一次成功的清單。
        for results in [[Self.list("WIN-DESKTOP")],
                        [Self.list("WIN-DESKTOP"), .failure(.timedOut)]] {
            let b = Self.board(p, rex: Self.rex(p, results))
            #expect(b.missing.map(\.id) == ["rex:gone-box"])
            #expect(b.missing.map(\.state) == [.notListed])
            #expect(b.offline.map(\.name) == ["gone-box"])
            #expect(b.offline.map(\.caption) == ["清單裡沒有"])
            #expect(b.choices.map(\.id) == ["", "rex:win-desktop"])
        }
    }

    @Test("看不到的那台跟清單上的另一台同名：名字帶 id 碼，看得出不是同一台")
    func missingNamesakeIsMarked() {
        var p = Preferences.empty
        p.setMachine("rex:old-0001", shown: true, name: "WIN-DESKTOP")
        let b = Self.board(p, rex: Self.rex(p, [Self.list("WIN-DESKTOP")]))
        #expect(b.choices.last?.name == "WIN-DESKTOP")
        #expect(b.choices.last?.isShown == false)
        #expect(b.missing.map(\.name) == ["WIN-DESKTOP（0001）"])
        #expect(b.offline.map(\.name) == ["WIN-DESKTOP（0001）"])
    }

    @Test("併進這台 Mac、或就是這台 Mac 的那幾個 id：不說它不見了")
    func thisMacIsNotMissing() {
        var t = RexHostsTracker()
        t.localHostId = "mac-again"
        let p = Self.prefs(["mac-home": true, "mac-again": true])
        t.select(p.tickedMachineKeys)
        t.listStarted(now: Self.t0)
        t.listRead(Self.list("MAC-AGAIN", "MAC-HOME"), now: Self.t0)
        let b = Self.board(p, rex: t)
        #expect(b.missing.isEmpty)
        #expect(b.offline.isEmpty)
    }

    @Test("取消勾選看不到的那台：那一筆跟那一行都消失")
    func untickRemovesIt() throws {
        var p = Self.prefs(["gone-box": true])
        var t = Self.rex(p, [Self.list("WIN-DESKTOP")])
        let choice = try #require(Self.board(p, rex: t).missing.first)
        for key in choice.keys { p.setMachine(key, shown: false) }
        t.select(p.tickedMachineKeys)
        let b = Self.board(p, rex: t)
        #expect(b.missing.isEmpty)
        #expect(b.offline.isEmpty)
    }

    private static func herdrList(_ labels: String...) -> RemoteTracker {
        var t = RemoteTracker()
        t.machinesRead(.success(labels.enumerated().map {
            RemoteMachineInfo(id: "m\($0.offset)", label: $0.element)
        }), now: t0)
        return t
    }

    @Test("herdr 勾的看 herdr 的清單：認得就不算不見；沒讀完、沒開、讀不到時不下結論")
    func herdrKeysUseTheHerdrList() {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        p.setMachine("herdr:m0", shown: true, name: "LAB-BOX")
        let failed = Self.rex(p, [.failure(.notInstalled)])
        #expect(Self.board(p, rex: failed, herdr: Self.herdrList("LAB-BOX")).missing.isEmpty)
        let pending = Self.board(p, rex: failed, herdr: RemoteTracker())
        #expect(pending.missing.map(\.state) == [.loading])
        #expect(pending.offline.isEmpty)
        let gone = Self.board(p, rex: failed, herdr: Self.herdrList())
        #expect(gone.missing.map(\.state) == [.notListed])
        #expect(gone.offline.map(\.name) == ["LAB-BOX"])
        #expect(gone.offline.map(\.caption) == ["清單裡沒有"])
        // 沒開 herdr、沒裝、server 沒在跑而且清單從沒讀到過：不列。
        #expect(Self.board(p, rex: failed).missing.isEmpty)
        for miss in [HerdrFailure.notInstalled, .serverNotRunning] {
            var down = RemoteTracker()
            down.machinesRead(.failure(miss), now: Self.t0)
            #expect(Self.board(p, rex: failed, herdr: down).missing.isEmpty)
        }
    }

    @Test("Rex 勾的看 Rex 的清單：herdr 有同名的也不算看到了它")
    func rexKeysUseTheRexList() {
        let p = Self.prefs(["lab-box": true], herdr: true)
        let b = Self.board(p, rex: Self.rex(p, [.failure(.notInstalled)]),
                           herdr: Self.herdrList("LAB-BOX"))
        #expect(b.missing.map(\.state) == [.noList("沒裝 Rex")])
    }

    @Test("一次都沒讀到的那台，herdr 說得出原因就用它的")
    func neverReadUsesHerdrReason() {
        let p = Self.prefs([:], herdr: true)
        var h = Self.herdrList("LAB-BOX")
        h.agentsRead(machineId: "m0", .failure(.timedOut), now: Self.t0)
        #expect(Self.board(p, rex: nil, herdr: h).offline.map(\.caption) == ["還沒讀到 · 逾時"])
        // herdr 整個沒在跑：那一句另外有一行，這裡只說連不上。
        h.machinesRead(.failure(.serverNotRunning), now: Self.t0)
        #expect(Self.board(p, rex: nil, herdr: h).offline.map(\.caption) == ["還沒讀到 · 連不上"])
    }

    @Test("轉圈圈符號剝掉，剝完是空的就當沒有標題；其他開頭符號留著")
    func spinnerIsStripped() {
        #expect(RemoteSessionRow.displayTitle("⠐ 示範甲") == "示範甲")
        #expect(RemoteSessionRow.displayTitle("✳ 示範乙") == "示範乙")
        #expect(RemoteSessionRow.displayTitle("✳ ") == nil)
        #expect(RemoteSessionRow.displayTitle(nil) == nil)
        #expect(RemoteSessionRow.displayTitle("[WIP] 示範丙") == "[WIP] 示範丙")
        #expect(RemoteSessionRow.displayTitle("「示範」丁") == "「示範」丁")
    }
}
