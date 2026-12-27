import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 多台電腦接到 `DataStore` 上的那幾行。`rex`、`herdr`、`claude` 全部是替身 —— **不執行任何外部程式**。
@Suite("DataStore —— 多台電腦接線")
@MainActor
struct DataStoreMachinesTests {

    private static let sid = "00000000-0000-0000-0000-00000000b001"

    private final class FakeRex: RexPolling {
        var onOutcome: ((RexScanOutcome) -> Void)?
        func start() {}
        func stop() {}
    }

    /// 假的 rex／herdr：記下 argv，回固定的 JSON。
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [[String]] = []
        /// `rex hosts` 的離開碼；非 0 ＝ 清單讀不到。
        var hostsExit: Int32 = 0
        var calls: [[String]] { lock.withLock { log } }
        var remoteScans: Int { calls.filter { $0.contains("-S") }.count }
        var herdrReads: Int { calls.filter { $0.contains("--machine") }.count }

        func run(_ args: [String]) -> HerdrRun {
            lock.withLock { log.append(args) }
            let json: String
            if args.contains("hosts") {
                json = #"{"home":{"label":"MAC-HOME"},"hosts":[{"host":{"id":"1","label":"WIN-DESKTOP","endpoints":["https://win.example.invalid"]}}]}"#
            } else if args.contains("-S") {
                json = #"{"host_id":"remote","failed":0,"blocks":[{"session_id":"s","block_id":"b","host_id":"remote","title":"遠端甲","records":[{"state":"blocked","app":"claude-code"}]}]}"#
            } else if args.contains("--machine") {
                json = #"{"result":{"agents":[{"agent":"claude","agent_status":"idle","terminal_title_stripped":"herdr 乙"}]}}"#
            } else {
                json = #"[{"id":"m1","label":"LAB-BOX","enabled":true}]"#
            }
            return HerdrRun(exitCode: args.contains("hosts") ? hostsExit : 0,
                            stdout: Data(json.utf8), stderr: Data(),
                            timedOut: false, launchFailed: false)
        }
    }

    @MainActor
    private final class World {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-machines-\(UUID().uuidString)")
        let fake = Fake()
        let rex = FakeRex()
        let presenter = DataStoreAccountsTests.FakePresenter()
        var now = Date()
        var hosts: [RexHostsMonitor] = []
        var remotes: [RemoteMonitor] = []

        init(_ edit: (inout Preferences) -> Void = { _ in }) throws {
            var p = Preferences.empty
            p.checksForUpdates = false          // `start()` 不可以在測試裡連網
            p.readsUsageReport = false
            edit(&p)
            #expect(Preferences.save(p, to: Preferences.defaultURL(home: home)))
        }

        func cleanUp() { try? FileManager.default.removeItem(at: home) }

        func store() -> DataStore {
            let s = DataStore(home: home)
            let fake = fake
            s.clock = { [unowned self] in now }
            s.makeRexMonitor = { [unowned self] _ in rex }
            s.makeUsageReportMonitor = { _ in DataStoreAccountsTests.FakeReports() }
            s.discoverAccounts = { _ in [ClaudeAccount(configDir: nil, accountUUID: "uuid-acct-a",
                                                       planName: "Max")] }
            s.accountResolver = SessionAccountResolver(configDirOf: { _ in .default })
            s.makeRexHostsMonitor = { [unowned self] home in
                let m = RexHostsMonitor(home: home, tick: 1000,
                                        find: { _ in URL(fileURLWithPath: "/nonexistent/rex") },
                                        run: { _, args, _, _, _ in fake.run(args) },
                                        now: { [unowned self] in now })
                hosts.append(m)
                return m
            }
            s.makeRemoteMonitor = { [unowned self] home in
                let m = RemoteMonitor(home: home,
                                      find: { _ in URL(fileURLWithPath: "/nonexistent/herdr") },
                                      run: { _, args, _, _ in fake.run(args) })
                remotes.append(m)
                return m
            }
            s.attach(presenter: presenter)
            return s
        }

        /// 這台上一個在等你的 session（pid 是測試行程自己，只看它活著）。
        func waitingSession() throws {
            let dir = home.appendingPathComponent(".claude/sessions")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let pid = getpid()
            let started = try #require(ProcessLiveness.processStartTime(pid))
            let json = """
            {"pid":\(pid),"sessionId":"\(DataStoreMachinesTests.sid)","cwd":"/tmp/fake",\
            "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),\
            "status":"waiting","waitingFor":"input needed","entrypoint":"cli",\
            "statusUpdatedAt":\(Int(now.timeIntervalSince1970 * 1000))}
            """
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(pid).json"))
        }
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done())
    }

    private func choice(_ s: DataStore, _ key: String) throws -> MachineChoice {
        try #require(s.machineBoard.choices.first { $0.keys.contains(key) })
    }

    @Test("沒 start() 的 DataStore：不建、不執行任何 rex")
    func notStarted() throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.refresh()
        s.setPanelStyle(.simple)
        #expect(w.hosts.isEmpty)
        #expect(w.remotes.isEmpty)
        #expect(w.fake.calls.isEmpty)
    }

    @Test("start()：勾的那台讀得到；取消勾選後不再 -S、列與計數消失；勾回來再讀")
    func tickAndUntick() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        #expect(s.machineBoard.sessions.first?.title == "遠端甲")
        #expect(s.sessionCounts == MachineCounts(sessions: 1, needsYou: 1))

        // 對照組：勾著的時候，過了間隔的那一拍真的會再連一次。
        let first = w.fake.remoteScans
        w.now += 120
        w.hosts.first?.poll()
        try await waitUntil { w.fake.remoteScans == first + 1 }

        s.setMachine(try choice(s, "rex:1"), shown: false)
        #expect(s.machineBoard.sessions.isEmpty)
        #expect(s.sessionCounts == MachineCounts())
        let after = w.fake.remoteScans
        w.now += 120                                     // 早就到期了，只有「沒勾」擋得住
        w.hosts.first?.poll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(w.fake.remoteScans == after)
        #expect(Preferences.load(Preferences.defaultURL(home: w.home))?.shownMachines == ["rex:1": false])
        // 畫面上按的時候順便記下名字。
        #expect(Preferences.load(Preferences.defaultURL(home: w.home))?.machineNames == ["rex:1": "WIN-DESKTOP"])

        s.setMachine(try choice(s, "rex:1"), shown: true)
        try await waitUntil { s.machineBoard.sessions.count == 1 }
    }

    @Test("start()：rex hosts 讀不到，勾的那台仍看得到原因，一次都不 -S")
    func listFailureReachesTheBoard() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        w.fake.hostsExit = 4
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { !s.machineBoard.offline.isEmpty }
        #expect(s.machineBoard.offline.map(\.caption) == ["讀不到 Rex 的電腦清單"])
        #expect(s.machineBoard.missing.map(\.id) == ["rex:1"])
        #expect(w.fake.remoteScans == 0)
    }

    @Test("本機掃描的 host_id 交給遠端那邊：同一台不重複算")
    func localHostIdIsForwarded() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        w.rex.onOutcome?(.scanned(RexScan(hostId: "remote", sessions: 0, blocks: [],
                                          failedCalls: 0, skippedBlocks: 0)))
        #expect(s.machineBoard.sessions.isEmpty)
        #expect(s.machineBoard.choices.count == 1)
    }

    @Test("Rex 偏好關掉：收掉、不再執行；stop() 之後遠端的東西清掉")
    func rexOffAndStop() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        s.setReadsRexStatus(false)
        #expect(s.rexHosts == nil)
        #expect(s.machineBoard.offline.map(\.caption) == ["Rex 狀態讀取關著"])
        #expect(w.hosts.first?.onChange == nil)
        s.setReadsRexStatus(true)
        #expect(w.hosts.count == 2)
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        s.stop()
        #expect(s.rexHosts == nil)
        #expect(w.hosts.last?.onChange == nil)
    }

    @Test("herdr：取消勾選的那台不再讀、不顯示")
    func herdrUntick() async throws {
        let w = try World { $0.showsRemoteSessions = true; $0.readsRexStatus = false }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        s.setMachine(try choice(s, "herdr:m1"), shown: false)
        #expect(s.machineBoard.sessions.isEmpty)
        #expect(s.remoteView == .hidden)
        #expect(w.remotes.first?.tracker.dueMachines(now: .distantFuture) == [])
    }

    @Test("啟動時就取消勾選的 herdr 機器：一次都不讀")
    func herdrHiddenFromStart() async throws {
        let w = try World {
            $0.showsRemoteSessions = true
            $0.readsRexStatus = false
            $0.setMachine("herdr:m1", shown: false)
        }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.choices.count == 2 }
        w.remotes.first?.poll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(w.fake.herdrReads == 0)
    }

    @Test("這台沒勾：session 不列、不計數、不通知；帳號歸屬照算")
    func thisMacUnticked() throws {
        let w = try World { $0.setMachine("", shown: false); $0.readsRexStatus = false }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try w.waitingSession()
        s.refresh()
        w.now += 10
        s.refresh()
        #expect(s.sessions.isEmpty)
        #expect(s.trees.isEmpty)
        #expect(s.headlines.isEmpty)
        #expect(s.finishes.isEmpty)
        #expect(s.glyph.blockedSessions == 0)
        #expect(s.sessionCounts == MachineCounts())
        #expect(w.presenter.events.isEmpty)
        #expect(s.sessionAccounts[Self.sid] != nil)
    }

    @Test("取消勾選這台：還掛著的完成標記清掉（勾著時留著）")
    func untickingThisMacClearsFinishes() throws {
        let w = try World { $0.readsRexStatus = false }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        s.seedSyntheticFinish(SessionFinish(sessionId: Self.sid, finishedAt: w.now, ranFor: 60))
        s.refresh()
        #expect(s.finishes[Self.sid] != nil)
        s.setMachine(try choice(s, ""), shown: false)
        #expect(s.finishes.isEmpty)
    }

    @Test("這台勾著：同一個 session 會列、會通知（上一則的正向對照）")
    func thisMacTickedNotifies() throws {
        let w = try World { $0.readsRexStatus = false }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try w.waitingSession()
        s.refresh()
        w.now += 10
        s.refresh()
        #expect(s.sessions.count == 1)
        #expect(s.sessionCounts == MachineCounts(sessions: 1, needsYou: 1))
        #expect(w.presenter.events.count == 1)
    }

    @Test("通知還在合併視窗裡就取消勾選這台：不送出")
    func untickInsideCoalesceWindow() throws {
        let w = try World { $0.readsRexStatus = false }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try w.waitingSession()
        s.refresh()
        #expect(w.presenter.events.isEmpty)
        s.setMachine(try choice(s, ""), shown: false)
        #expect(s.sessions.isEmpty)
        w.now += 10
        s.refresh()
        #expect(w.presenter.events.isEmpty)
    }

    @Test("遠端在等你不跳通知")
    func remoteNeverNotifies() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        s.refresh()
        w.now += 10
        s.refresh()
        #expect(w.presenter.events.isEmpty)
    }

    @Test("遠端在等你要點亮選單列")
    func remoteWaitingLightsMenuBar() async throws {
        let w = try World { $0.setMachine("rex:1", shown: true) }
        defer { w.cleanUp() }
        let s = w.store()
        s.start()
        defer { s.stop() }
        try await waitUntil { s.machineBoard.sessions.count == 1 }
        #expect(s.glyph.blockedSessions == 1)
    }

    @Test("--dump：Rex 偏好關掉時不讀主機清單")
    func dumpHostListRespectsThePreference() {
        var reads = 0
        let read: () -> RexHosts? = { reads += 1; return nil }
        var off = Preferences.empty
        off.readsRexStatus = false
        #expect(Dump.hostList(preferences: off, read: read) == nil)
        #expect(reads == 0)
        _ = Dump.hostList(preferences: .empty, read: read)
        #expect(reads == 1)
    }

    @Test("--dump 的電腦那幾行：有名字、狀態、計數，沒有標題")
    func dumpLines() {
        var p = Preferences.empty
        p.setMachine("rex:1", shown: true, name: "WIN-DESKTOP")
        p.setMachine("rex:9", shown: true, name: "gone-box")
        p.setMachine("herdr:m1", shown: true, name: "LAB-BOX")
        let hosts = RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "1", label: "WIN-DESKTOP", httpsAddress: "https://win.example.invalid"),
            RexHost(id: "2", label: "SSH-BOX", httpsAddress: nil, sshOnly: true)])
        let lines = Dump.machineLines(preferences: p, hosts: hosts,
                                      local: MachineCounts(sessions: 3, needsYou: 1, running: 1, idle: 1))
        #expect(lines == [
            "這台 Mac（MAC-HOME）  顯示 · 3 個：1 等你、1 執行、1 閒置",
            "SSH-BOX  不支援：只能經 ssh 連線，這一版不支援",
            "WIN-DESKTOP  勾了 · 沒有連（--dump 不連任何機器）· 計數 —",
            "gone-box  勾了 · 這次的清單裡沒有",
            "LAB-BOX  勾了 · --dump 不讀 herdr",
        ])
    }
}
