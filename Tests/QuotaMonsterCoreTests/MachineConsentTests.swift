import Foundation
import Testing
@testable import QuotaMonsterCore

/// 「沒勾的一次都不能連」。斷言的是 `due` 回的位址與 `dueMachines` 回的 id —— 實際會去連哪裡，
/// 不是畫面上長怎樣。機器名、id、位址全部是編的。
@Suite("勾選認 id，不認名字")
struct MachineConsentTests {

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func address(_ id: String, _ version: Int = 1) -> String {
        "https://\(id)-v\(version).example.invalid"
    }

    private static func host(_ id: String, _ label: String, version: Int = 1) -> RexHost {
        RexHost(id: id, label: label, httpsAddress: address(id, version))
    }

    private static func sshOnly(_ id: String, _ label: String) -> RexHost {
        RexHost(id: id, label: label, httpsAddress: nil, sshOnly: true)
    }

    private static func deliver(_ t: inout RexHostsTracker, _ hosts: [RexHost]) {
        t.listStarted(now: t0)
        t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: hosts)), now: t0)
    }

    private static func rex(_ hosts: [RexHost]) -> RexHostsTracker {
        var t = RexHostsTracker()
        deliver(&t, hosts)
        return t
    }

    private static func herdr(_ machines: [(String, String)]) -> RemoteTracker {
        var t = RemoteTracker()
        t.machinesRead(.success(machines.map { RemoteMachineInfo(id: $0.0, label: $0.1) }), now: t0)
        return t
    }

    private static func board(_ p: Preferences, _ t: RexHostsTracker?,
                              _ h: RemoteTracker? = nil) -> MachineBoard {
        MachineBoard(preferences: p, rex: t, herdr: h, local: MachineCounts(), now: t0)
    }

    private static func remotes(_ p: Preferences, _ t: RexHostsTracker?,
                                _ h: RemoteTracker? = nil) -> [MachineChoice] {
        board(p, t, h).choices.filter { !$0.isThisMac }
    }

    /// 使用者在清單上按那唯一一列（跟 `DataStore.setMachine` 一樣：該列每個 key 寫同一個值）。
    private static func press(_ p: inout Preferences, shown: Bool,
                              _ t: inout RexHostsTracker) throws {
        let rows = remotes(p, t)
        try #require(rows.count == 1)
        for key in rows[0].keys { p.setMachine(key, shown: shown) }
        t.select(p.tickedMachineKeys)
    }

    /// 清單上只有我那一台時勾它。
    private static func tickedMine() throws -> (Preferences, RexHostsTracker) {
        var p = Preferences.empty
        var t = rex([host("h-mine", "PC")])
        try press(&p, shown: true, &t)
        try #require(t.due(now: t0).map(\.address) == [address("h-mine")])
        return (p, t)
    }

    private static func scanOK(_ title: String, hostId: String? = nil) -> Result<RexRemoteScan, RexMiss> {
        .success(RexRemoteScan(hostId: hostId, sessions: [
            RemoteSession(title: title, project: nil, status: .blocked)]))
    }

    // MARK: - 審查重現的四條

    @Test("herdr 取消勾選的機器改名（id 不變）：仍然不讀")
    func herdrRenameStaysUnticked() throws {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        var h = Self.herdr([("m1", "LAB")])
        let rows = Self.remotes(p, nil, h)
        try #require(rows.count == 1)
        for key in rows[0].keys { p.setMachine(key, shown: false) }
        h.hide(p.hiddenMachineKeys)
        #expect(h.dueMachines(now: Self.t0) == [])
        h.machinesRead(.success([RemoteMachineInfo(id: "m1", label: "LAB-RENAMED")]), now: Self.t0)
        #expect(h.dueMachines(now: Self.t0) == [])
    }

    @Test("勾的那台變成只剩 ssh、冒出只差大小寫的另一台：不連另一台")
    func caseOnlyTwinIsNotConnected() throws {
        var (_, t) = try Self.tickedMine()
        Self.deliver(&t, [Self.sshOnly("h-mine", "PC"), Self.host("h-other", "pc")])
        #expect(t.due(now: Self.t0).map(\.address) == [])
    }

    @Test("兩台同名：只連勾的那台，跟清單順序無關", arguments: [false, true])
    func sameNameFollowsTheTickedId(otherFirst: Bool) throws {
        var (_, t) = try Self.tickedMine()
        let hosts = [Self.host("h-mine", "PC"), Self.host("h-other", "PC")]
        Self.deliver(&t, otherFirst ? hosts.reversed() : hosts)
        #expect(t.due(now: Self.t0).map(\.address) == [Self.address("h-mine")])
    }

    @Test("勾過的改名、另一台改叫那個名字：仍連原本那台")
    func reassignedNameIsNotConnected() throws {
        var (_, t) = try Self.tickedMine()
        Self.deliver(&t, [Self.host("h-mine", "PC-OLD"), Self.host("h-other", "PC")])
        #expect(t.due(now: Self.t0).map(\.address) == [Self.address("h-mine")])
    }

    // MARK: - 其他

    @Test("只有舊名字 key 的偏好檔：一台都不連，也不冒出「清單裡沒有」")
    func legacyNameKeysConnectNothing() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-consent-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"shownMachines":{"win-desktop":true,"gone-box":true}}"#.utf8).write(to: url)
        let p = try #require(Preferences.load(url))
        var t = Self.rex([Self.host("h-win", "WIN-DESKTOP")])
        t.select(p.tickedMachineKeys)
        #expect(t.due(now: Self.t0).map(\.address) == [])
        let b = Self.board(p, t)
        #expect(b.choices.filter { !$0.isThisMac }.map(\.isShown) == [false])
        #expect(b.missing.isEmpty)
        #expect(b.offline.isEmpty)
    }

    @Test("改名（id 不變）：仍勾著、仍連、畫面換新名字、列的 id 不變")
    func renameKeepsTheTick() throws {
        var (p, t) = try Self.tickedMine()
        let key = try #require(t.due(now: Self.t0).first?.key)
        let token = t.scanStarted(key, now: Self.t0)
        t.scanned(key, token: token, Self.scanOK("甲"), now: Self.t0)
        let before = Self.board(p, t).sessions.map(\.id)
        try #require(before.count == 1)

        Self.deliver(&t, [Self.host("h-mine", "STUDIO")])
        let b = Self.board(p, t)
        let row = try #require(b.choices.last)
        #expect(row.isShown)
        #expect(row.name == "STUDIO")
        #expect(b.sessions.map(\.machineName) == ["STUDIO"])
        #expect(b.sessions.map(\.id) == before)
        #expect(b.missing.isEmpty)
        #expect(t.due(now: Self.t0.addingTimeInterval(60)).map(\.address) == [Self.address("h-mine")])
    }

    @Test("同一個 id 的位址變了：清掉那台讀到的，在途那次不收，改連新位址")
    func addressChangeDropsState() throws {
        var (p, t) = try Self.tickedMine()
        let key = try #require(t.due(now: Self.t0).first?.key)
        var token = t.scanStarted(key, now: Self.t0)
        t.scanned(key, token: token, Self.scanOK("舊位址"), now: Self.t0)
        token = t.scanStarted(key, now: Self.t0.addingTimeInterval(10))
        Self.deliver(&t, [Self.host("h-mine", "PC", version: 2)])
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(t.due(now: Self.t0.addingTimeInterval(11)).map(\.address) == [Self.address("h-mine", 2)])
        t.scanned(key, token: token, Self.scanOK("在途"), now: Self.t0.addingTimeInterval(12))
        #expect(t.readings.map(\.sessions) == [nil])
        #expect(Self.board(p, t).sessions.isEmpty)
    }

    @Test("位址沒變、清單重讀：讀到的留著，在途那次照收")
    func sameAddressKeepsState() throws {
        var (_, t) = try Self.tickedMine()
        let key = try #require(t.due(now: Self.t0).first?.key)
        let token = t.scanStarted(key, now: Self.t0)
        Self.deliver(&t, [Self.host("h-mine", "PC")])
        t.scanned(key, token: token, Self.scanOK("甲"), now: Self.t0)
        #expect(t.readings.map { $0.sessions?.map(\.title) } == [["甲"]])
    }

    @Test("位址變了，舊位址掃到的 host_id 不算數")
    func addressChangeForgetsTheScannedHostId() throws {
        var (p, t) = try Self.tickedMine()
        let key = try #require(t.due(now: Self.t0).first?.key)
        let token = t.scanStarted(key, now: Self.t0)
        t.scanned(key, token: token, Self.scanOK("甲", hostId: "local"), now: Self.t0)
        t.localHostId = "local"
        #expect(Self.remotes(p, t).isEmpty)                 // 掃到的就是這台
        t.select([])
        p.setMachine(key, shown: false)
        Self.deliver(&t, [Self.host("h-mine", "PC", version: 2)])
        #expect(Self.remotes(p, t).count == 1)
    }

    @Test("勾著、位址只剩 ssh 或沒有 https：面板出原因；取消得掉", arguments: [true, false])
    func tickedButUnsupported(ssh: Bool) throws {
        var (p, t) = try Self.tickedMine()
        Self.deliver(&t, [ssh ? Self.sshOnly("h-mine", "PC")
                              : RexHost(id: "h-mine", label: "PC", httpsAddress: nil)])
        #expect(t.due(now: Self.t0).isEmpty)
        let reason = ssh ? MachineCatalog.sshOnlyReason : MachineCatalog.noHttpsReason
        let b = Self.board(p, t)
        let row = try #require(b.choices.last)
        #expect(row.isShown)
        #expect(row.state == .unsupported(reason))
        #expect(b.offline.map(\.name) == ["PC"])
        #expect(b.offline.map(\.caption) == [reason])

        try Self.press(&p, shown: false, &t)
        let off = Self.board(p, t)
        #expect(off.offline.isEmpty)
        #expect(off.choices.last?.isShown == false)
    }

    @Test("Rex 兩台同名：兩列，名字後面的 id 末 4 碼分得開")
    func twinsGetTwoRows() {
        let t = Self.rex([Self.host("id-aaaa1111", "PC"), Self.host("id-bbbb2222", "pc")])
        let names = Self.remotes(.empty, t).map { $0.name ?? "" }
        #expect(names == ["PC（1111）", "pc（2222）"])
    }

    @Test("末 4 碼撞在一起的同名機器：名字仍分得開")
    func twinsWithTheSameTail() {
        let t = Self.rex([Self.host("a-0000", "PC"), Self.host("b-0000", "PC")])
        #expect(Set(Self.remotes(.empty, t).map { $0.name ?? "" }).count == 2)
    }

    @Test("Rex 與 herdr 同名各一台：一列、算一份；勾了兩邊都連")
    func oneOnEachSideIsOneRow() throws {
        var p = Preferences.empty
        var t = Self.rex([Self.host("h-mine", "PC")])
        var h = Self.herdr([("m1", "pc")])
        let rows = Self.remotes(p, t, h)
        try #require(rows.count == 1)
        #expect(rows[0].name == "PC")
        for key in rows[0].keys { p.setMachine(key, shown: true) }
        t.select(p.tickedMachineKeys)
        h.hide(p.hiddenMachineKeys)
        #expect(t.due(now: Self.t0).map(\.address) == [Self.address("h-mine")])
        #expect(h.dueMachines(now: Self.t0) == ["m1"])
        let key = try #require(t.due(now: Self.t0).first?.key)
        let token = t.scanStarted(key, now: Self.t0)
        t.scanned(key, token: token, Self.scanOK("甲"), now: Self.t0)
        h.agentsRead(machineId: "m1", .success([
            RemoteSession(title: "甲", project: nil, status: .blocked)]), now: Self.t0)
        #expect(Self.board(p, t, h).remoteCounts.sessions == 1)
    }

    @Test("Rex 兩台同名加 herdr 一台同名：不猜哪兩個是同一台，三列")
    func ambiguousNameIsNotMerged() {
        let t = Self.rex([Self.host("h-1", "PC"), Self.host("h-2", "PC")])
        let rows = Self.remotes(.empty, t, Self.herdr([("m1", "PC")]))
        #expect(rows.count == 3)
        #expect(Set(rows.map { $0.name ?? "" }).count == 3)
    }

    @Test("herdr 兩台同名加 Rex 一台同名：一樣不猜，三列")
    func ambiguousHerdrNameIsNotMerged() {
        let t = Self.rex([Self.host("h-1", "PC")])
        let rows = Self.remotes(.empty, t, Self.herdr([("m1", "PC"), ("m2", "pc")]))
        #expect(rows.map(\.keys.count) == [1, 1, 1])
    }

    @Test("一列裡取消了的那條來源：追蹤器裡就算還有它的舊列，也不拿來畫")
    func refusedSourceIsNotDrawn() {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        p.setMachine("rex:h-mine", shown: true)
        p.setMachine("herdr:m1", shown: false)
        let t = Self.rex([Self.host("h-mine", "PC")])
        var h = Self.herdr([("m1", "PC")])
        h.agentsRead(machineId: "m1", .success([
            RemoteSession(title: "舊列", project: nil, status: .blocked)]), now: Self.t0)
        let b = Self.board(p, t, h)
        #expect(b.sessions.isEmpty)
        #expect(b.choices.last?.isShown == true)
    }

    @Test("一列裡只有 herdr 那條有同意：只讀 herdr，那一列算勾著，Rex 一次都不連")
    func onlyHerdrConsented() {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        var t = Self.rex([Self.host("h-mine", "PC")])
        t.select(p.tickedMachineKeys)
        let h = Self.herdr([("m1", "PC")])
        #expect(t.due(now: Self.t0).isEmpty)
        #expect(h.dueMachines(now: Self.t0) == ["m1"])
        #expect(Self.remotes(p, t, h).map(\.isShown) == [true])
    }

    // MARK: - 不變式

    /// 固定種子的亂數（SplitMix64）。
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Fake {
        var id: String
        var name: String
        var version: Int
        /// 0 ＝ https、1 ＝ 只有 ssh、2 ＝ 沒有位址。
        var kind: Int
        var host: RexHost {
            RexHost(id: id, label: name,
                    httpsAddress: kind == 0 ? MachineConsentTests.address(id, version) : nil,
                    sshOnly: kind == 1)
        }
    }

    @Test("隨機的增刪、改名、換位址、勾選：要連的每一台都是使用者同意過的 id",
          arguments: [UInt64(1), 2, 3, 4, 5, 6])
    func onlyConsentedIdsAreEverDue(seed: UInt64) {
        var random = Seeded(state: seed)
        let names = ["PC", "pc", "Pc", "LAB", "lab", "BOX", "MAC-HOME"]
        let rexIds = (0..<6).map { "h\($0)" }, herdrIds = (0..<4).map { "m\($0)" }
        var world: [Fake] = [], machines: [(String, String)] = []
        var delivered: [Fake] = []                       // App 最後一次讀到的 Rex 清單
        var p = Preferences.empty
        p.showsRemoteSessions = true                     // 開關關著時 herdr 那邊整個不跑
        var t = RexHostsTracker()
        var h = RemoteTracker()
        var consented: Set<String> = []                  // 使用者勾過、沒再取消的 Rex host id
        var refused: Set<String> = []                    // 使用者取消過的 herdr id
        var pending: [(key: String, token: Int, address: String)] = []
        var now = Self.t0
        var rexDue = 0, herdrDue = 0, rowTicks = 0

        func entries() -> [MachineEntry] {
            MachineCatalog.merge(rex: t.hosts, herdr: h.machines.map(\.info))
        }
        func apply() {
            t.select(p.tickedMachineKeys)
            h.hide(p.hiddenMachineKeys)
        }
        func record(_ picked: [MachineEntry], _ shown: Bool) {
            for e in picked {
                if let id = e.rexHostId { if shown { consented.insert(id) } else { consented.remove(id) } }
                if let id = e.herdrId { if shown { refused.remove(id) } else { refused.insert(id) } }
            }
        }

        for step in 0..<500 {
            now.addTimeInterval(Double(Int.random(in: 0...15, using: &random)))
            switch Int.random(in: 0..<12, using: &random) {
            case 0:
                let id = rexIds.randomElement(using: &random)!
                if !world.contains(where: { $0.id == id }) {
                    world.append(Fake(id: id, name: names.randomElement(using: &random)!, version: 1,
                                      kind: [0, 0, 0, 1, 2].randomElement(using: &random)!))
                }
            case 1:
                if Bool.random(using: &random), !world.isEmpty {
                    world.remove(at: Int.random(in: 0..<world.count, using: &random))
                }
            case 2:
                if !world.isEmpty {
                    let i = Int.random(in: 0..<world.count, using: &random)
                    world[i].name = names.randomElement(using: &random)!
                }
            case 3:
                if !world.isEmpty {
                    let i = Int.random(in: 0..<world.count, using: &random)
                    world[i].version += 1
                    world[i].kind = [0, 0, 1, 2].randomElement(using: &random)!
                }
            case 4, 5:
                world.shuffle(using: &random)
                delivered = world
                t.listStarted(now: now)
                t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: world.map(\.host))),
                           now: now)
            case 6:
                let id = herdrIds.randomElement(using: &random)!
                if let i = machines.firstIndex(where: { $0.0 == id }) {
                    if Bool.random(using: &random) { machines.remove(at: i) }
                    else { machines[i].1 = names.randomElement(using: &random)! }
                } else {
                    machines.append((id, names.randomElement(using: &random)!))
                }
                h.machinesRead(.success(machines.map { RemoteMachineInfo(id: $0.0, label: $0.1) }),
                               now: now)
            case 7:                                      // 按清單上的一列
                let rows = MachineBoard(preferences: p, rex: t, herdr: h, local: MachineCounts(),
                                        now: now).choices.filter { !$0.isThisMac }
                if let row = rows.randomElement(using: &random) {
                    let shown = Bool.random(using: &random)
                    let picked = entries().filter { !$0.isThisMac && row.keys.contains($0.key) }
                    // host_id 全部不同：一列最多 Rex、herdr 各一台，而且同名。
                    #expect(picked.filter { $0.rexHostId != nil }.count <= 1, "步 \(step)")
                    #expect(picked.filter { $0.herdrId != nil }.count <= 1, "步 \(step)")
                    #expect(Set(picked.compactMap { $0.name?.lowercased() }).count <= 1, "步 \(step)")
                    for key in row.keys { p.setMachine(key, shown: shown) }
                    record(picked, shown)
                    rowTicks += 1
                    apply()
                }
            case 8:                                      // 只改某一個來源的那一台
                if let e = entries().filter({ !$0.isThisMac }).randomElement(using: &random) {
                    let shown = Bool.random(using: &random)
                    p.setMachine(e.key, shown: shown)
                    record([e], shown)
                    apply()
                }
            case 9, 10:
                for target in t.due(now: now) where Bool.random(using: &random) {
                    pending.append((target.key, t.scanStarted(target.key, now: now), target.address))
                }
                for id in h.dueMachines(now: now) {
                    h.agentsStarted(machineId: id, now: now)
                    h.agentsRead(machineId: id, .success([]), now: now)
                }
            default:
                if !pending.isEmpty {
                    let job = pending.remove(at: Int.random(in: 0..<pending.count, using: &random))
                    let hostId = "host-" + String(job.address.dropFirst("https://".count).prefix(2))
                    t.scanned(job.key, token: job.token,
                              Bool.random(using: &random) ? Self.scanOK(job.address, hostId: hostId)
                                                          : .failure(.timedOut), now: now)
                }
            }

            // ── 每一步都要成立 ──
            let current = Set(delivered.compactMap(\.host.httpsAddress))
            for target in t.due(now: now) {
                let id = String(target.address.dropFirst("https://".count).prefix(2))
                #expect(consented.contains(id), "種子 \(seed) 步 \(step)：沒同意的 \(id)")
                #expect(current.contains(target.address), "種子 \(seed) 步 \(step)：過期的位址")
                rexDue += 1
            }
            for id in h.dueMachines(now: now) {
                #expect(!refused.contains(id), "種子 \(seed) 步 \(step)：取消過的 \(id)")
                herdrDue += 1
            }
            // 讀到的內容一定出自現在的位址。
            for reading in t.readings {
                for title in (reading.sessions ?? []).compactMap(\.title) {
                    #expect(current.contains(title), "種子 \(seed) 步 \(step)：舊位址讀到的")
                }
            }
        }
        // 走到的次數太少的話，上面全部是空話。
        #expect(rexDue > 50)
        #expect(herdrDue > 50)
        #expect(rowTicks > 10)
    }
}
