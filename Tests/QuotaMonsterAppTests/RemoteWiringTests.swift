import Foundation
import Testing
@testable import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 暫存資料夾裡的假 `rex`／`herdr`（一支 shell 腳本，兩種指令都認）。**不執行真的那兩支、不連任何機器。**
///
/// 走出貨的 `runBlocking`：要驗的是「子行程真的被收掉／根本沒啟動」。會卡住的那幾種用 `exec sleep`，
/// 腳本的 pid 就是子行程的 pid。
private final class FakeCLI: Sendable {
    let home: URL
    let exe: URL
    private let logURL: URL

    /// - Parameter answersAgents: true ＝ herdr 的 `agent list` 馬上回一個 session；false ＝ 卡住。
    init(answersAgents: Bool = false) throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-fakecli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        logURL = home.appendingPathComponent("log")
        exe = home.appendingPathComponent("fake-cli")
        let agents = answersAgents
            ? #"echo '{"result":{"agents":[{"agent":"claude","agent_status":"idle"}]}}'; exit 0"#
            : "exec /bin/sleep 600"
        let script = """
        #!/bin/sh
        log='\(logURL.path)'
        if [ "$2" = "hosts" ]; then
          echo "list $$" >> "$log"
          if [ -f '\(home.path)/hang-list' ]; then exec /bin/sleep 600; fi
          echo '{"home":{"label":"MAC-HOME"},"hosts":[{"host":{"id":"1","label":"WIN-DESKTOP","endpoints":["https://win.example.invalid"]}}]}'
          exit 0
        fi
        if [ "$4" = "-S" ]; then echo "scan $$" >> "$log"; exec /bin/sleep 600; fi
        if [ "$4" = "do" ]; then echo "local $$" >> "$log"; exec /bin/sleep 600; fi
        if [ "$1" = "machine" ]; then
          echo "machines $$" >> "$log"
          echo '[{"id":"m1","label":"LAB-BOX","enabled":true},{"id":"m2","label":"SPARE-BOX","enabled":true}]'
          exit 0
        fi
        if [ "$1" = "--machine" ]; then echo "agents-$2 $$" >> "$log"; \(agents); fi
        exit 2
        """
        try Data(script.utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
    }

    private var lines: [(kind: String, pid: Int32)] {
        ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .compactMap { line in
                let parts = line.split(separator: " ")
                guard parts.count == 2, let pid = Int32(parts[1]) else { return nil }
                return (String(parts[0]), pid)
            }
    }

    func pids(_ kind: String) -> [Int32] { lines.filter { $0.kind == kind }.map(\.pid) }

    /// 還活著（Foundation 還沒收屍的也算）。
    func alive(_ pid: Int32) -> Bool { !(kill(pid, 0) == -1 && errno == ESRCH) }

    /// 測試紅的時候也不留孤兒：只收自己記下的，而且它得還是 sleep。
    func cleanUp() {
        for line in lines where SessionActivator.executablePath(line.pid) == "/bin/sleep" {
            kill(line.pid, SIGKILL)
        }
        try? FileManager.default.removeItem(at: home)
    }
}

/// 讓替身停在「已經派出、子行程還沒啟動」那一刻。
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = 0
    private var left = 0
    private var started = 0
    private let release = DispatchSemaphore(value: 0)

    var entered: Int { lock.withLock { arrived } }
    var returned: Int { lock.withLock { left } }
    /// 放行之後真的啟動了子行程的次數。假腳本的紀錄看不出「啟動了、馬上被收掉」，要看回報。
    var launched: Int { lock.withLock { started } }

    func enter() {
        lock.withLock { arrived += 1 }
        _ = release.wait(timeout: .now() + 90)
    }
    func leave(_ run: HerdrRun) {
        lock.withLock { left += 1; if !run.launchFailed { started += 1 } }
    }
    func open() { release.signal() }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { time } }
    func advance(_ s: TimeInterval) { lock.withLock { time += s } }
}

/// 上限只是保險：條件成立就馬上往下走（忙碌的機器不假紅）。
@MainActor
private func waitUntil(_ done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(60)
    while !done() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(done())
}

private func tickedWin() -> Preferences {
    var p = Preferences.empty
    p.setMachine("rex:1", shown: true)
    return p
}

/// 子行程只有被「取消」收得掉 —— 時限給到測試等不到，逾時救不了沒接線的版本。
private let never: TimeInterval = 600

@Suite("遠端讀取 —— 取消要收得掉子行程")
@MainActor
struct RemoteCancelTests {

    /// `run()` 前那一次檢查之後、登記之前才取消的那個空隙，只能直接對把手驗。
    @Test("把手：取消比子行程登記得早，登記時照樣收掉")
    func cancelBeforeAttach() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["600"]
        try p.run()
        defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        let handle = ProcessHandle()
        handle.cancel()
        handle.attach(p)
        try await waitUntil { !p.isRunning }
    }

    // MARK: - 勾選的 Rex 主機

    private func hostsMonitor(_ cli: FakeCLI, gate: Gate? = nil, gated: String = "-S") -> RexHostsMonitor {
        let exe = cli.exe
        return RexHostsMonitor(
            home: cli.home, tick: 1000,
            find: { _ in exe },
            run: { exe, args, home, running, _ in
                let held = gate != nil && args.contains(gated)
                if held { gate?.enter() }
                let result = RexMonitor.runBlocking(exe, args, home: home, running: running, timeout: never)
                if held { gate?.leave(result) }
                return result
            })
    }

    enum HostsCancel: CaseIterable { case untick, stop, rexOff }

    private func cancel(_ m: RexHostsMonitor, _ how: HostsCancel) {
        switch how {
        case .untick: m.setPreferences(.empty)
        case .stop:   m.stop()
        case .rexOff:
            var p = tickedWin()
            p.readsRexStatus = false
            m.setPreferences(p)
        }
    }

    @Test("在掃的那一台：取消勾選、stop()、關掉 Rex 讀取都收掉子行程", arguments: HostsCancel.allCases)
    func runningScanIsTerminated(how: HostsCancel) async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let m = hostsMonitor(cli)
        m.setPreferences(tickedWin())
        m.start()
        defer { m.stop() }
        try await waitUntil { !cli.pids("scan").isEmpty }
        let pid = try #require(cli.pids("scan").first)
        #expect(cli.alive(pid))

        cancel(m, how)
        try await waitUntil { !cli.alive(pid) }
    }

    @Test("已派出、還沒啟動的那一次掃描：取消之後根本不啟動", arguments: HostsCancel.allCases)
    func dispatchedScanNeverLaunches(how: HostsCancel) async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let gate = Gate()
        let m = hostsMonitor(cli, gate: gate)
        m.setPreferences(tickedWin())
        m.start()
        defer { gate.open(); m.stop() }
        try await waitUntil { gate.entered == 1 }

        cancel(m, how)
        gate.open()
        try await waitUntil { gate.returned == 1 || !cli.pids("scan").isEmpty }
        #expect(cli.pids("scan") == [])
        #expect(gate.launched == 0)
    }

    @Test("清單讀取：stop() 收掉在跑的；已派出、還沒啟動的不啟動")
    func listReadIsCancelled() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        try Data().write(to: cli.home.appendingPathComponent("hang-list"))
        let running = hostsMonitor(cli)
        running.start()
        defer { running.stop() }
        try await waitUntil { !cli.pids("list").isEmpty }
        let pid = try #require(cli.pids("list").first)
        running.stop()
        try await waitUntil { !cli.alive(pid) }

        let gate = Gate()
        let held = hostsMonitor(cli, gate: gate, gated: "hosts")
        held.start()
        defer { gate.open(); held.stop() }
        try await waitUntil { gate.entered == 1 }
        held.stop()
        gate.open()
        try await waitUntil { gate.returned == 1 || cli.pids("list").count > 1 }
        #expect(cli.pids("list") == [pid])
        #expect(gate.launched == 0)
    }

    // MARK: - 本機的 Rex 掃描

    private func localMonitor(_ cli: FakeCLI, gate: Gate? = nil) -> RexMonitor {
        let exe = cli.exe
        return RexMonitor(home: cli.home, interval: 1000, find: { _ in exe }, scan: { exe, home, running in
            gate?.enter()
            let run = RexMonitor.runBlocking(exe, RexCommand.scanArguments, home: home,
                                             running: running, timeout: never)
            gate?.leave(run)
            return RexScanOutcome(run)
        })
    }

    @Test("本機掃描：stop() 收掉在跑的")
    func localScanIsTerminated() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let m = localMonitor(cli)
        m.start()
        defer { m.stop() }
        try await waitUntil { !cli.pids("local").isEmpty }
        let pid = try #require(cli.pids("local").first)
        m.stop()
        try await waitUntil { !cli.alive(pid) }
    }

    @Test("本機掃描：已派出、還沒啟動的，stop() 之後不啟動")
    func dispatchedLocalScanNeverLaunches() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let gate = Gate()
        let m = localMonitor(cli, gate: gate)
        m.start()
        defer { gate.open(); m.stop() }
        try await waitUntil { gate.entered == 1 }
        m.stop()
        gate.open()
        try await waitUntil { gate.returned == 1 || !cli.pids("local").isEmpty }
        #expect(cli.pids("local") == [])
        #expect(gate.launched == 0)
    }

    // MARK: - herdr

    /// 只擋「m1 的 agent list」那一次（`gate` 有給時）。
    private func herdrMonitor(_ cli: FakeCLI, gate: Gate? = nil, gated: String = "m1") -> RemoteMonitor {
        let exe = cli.exe
        let first = Gate.Once()
        return RemoteMonitor(home: cli.home, find: { _ in exe }, run: { exe, args, home, running in
            let held = gate != nil && args.contains(gated) && first.take()
            if held {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async { gate?.enter(); c.resume() }
                }
            }
            let result = await RemoteMonitor.run(exe, args, home: home, running: running, timeout: never)
            if held { gate?.leave(result) }
            return result
        })
    }

    @Test("herdr：取消勾選那一台，收掉它在跑的行程，別台的不動")
    func herdrHideTerminatesOnlyThatMachine() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let m = herdrMonitor(cli)
        m.start()
        defer { m.stop() }
        try await waitUntil { !cli.pids("agents-m1").isEmpty && !cli.pids("agents-m2").isEmpty }
        let one = try #require(cli.pids("agents-m1").first)
        let two = try #require(cli.pids("agents-m2").first)

        m.hide([MachineCatalog.herdrKey("m1")])
        try await waitUntil { !cli.alive(one) }
        #expect(cli.alive(two))

        m.stop()
        try await waitUntil { !cli.alive(two) }
    }

    @Test("herdr：已派出、還沒啟動的，取消勾選或 stop() 之後不啟動", arguments: [false, true])
    func dispatchedHerdrReadNeverLaunches(stop: Bool) async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let gate = Gate()
        let m = herdrMonitor(cli, gate: gate)
        m.start()
        defer { gate.open(); m.stop() }
        try await waitUntil { gate.entered == 1 }

        if stop { m.stop() } else { m.hide([MachineCatalog.herdrKey("m1")]) }
        gate.open()
        try await waitUntil { gate.returned == 1 || !cli.pids("agents-m1").isEmpty }
        #expect(cli.pids("agents-m1") == [])
        #expect(gate.launched == 0)
    }

    @Test("herdr：機器清單那一次，stop() 之後也不啟動")
    func dispatchedHerdrListNeverLaunches() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let gate = Gate()
        let m = herdrMonitor(cli, gate: gate, gated: "list")
        m.start()
        defer { gate.open(); m.stop() }
        try await waitUntil { gate.entered == 1 }
        m.stop()
        gate.open()
        try await waitUntil { gate.returned == 1 || !cli.pids("machines").isEmpty }
        #expect(cli.pids("machines") == [])
        #expect(gate.launched == 0)
    }

    /// 收掉的那一次回來時是「失敗」：那不是機器連不上，不可以記下來；勾回來要馬上能再讀。
    @Test("herdr：收掉的那一次不算失敗，勾回來再讀得到")
    func cancelledReadIsNotAFailure() async throws {
        let cli = try FakeCLI()
        defer { cli.cleanUp() }
        let m = herdrMonitor(cli)
        m.start()
        defer { m.stop() }
        try await waitUntil { !cli.pids("agents-m1").isEmpty }
        let one = try #require(cli.pids("agents-m1").first)

        m.hide([MachineCatalog.herdrKey("m1")])
        m.hide([])                                   // 行程還沒回報就勾回來
        try await waitUntil { !cli.alive(one) }
        try await Task.sleep(for: .milliseconds(300))     // 讓回主執行緒的那一步跑完
        #expect(m.tracker.machines.first { $0.info.id == "m1" }?.failures == 0)
        m.poll()
        try await waitUntil { cli.pids("agents-m1").count == 2 }
    }
}

extension Gate {
    /// 只有第一個拿得到。
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func take() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
    }
}

@Suite("--probe-remote —— 取消勾選的不連")
@MainActor
struct ProbeRemoteTests {

    private func probe(_ cli: FakeCLI, _ edit: (inout Preferences) -> Void) async -> (code: Int32, out: [String]) {
        var p = Preferences.empty
        edit(&p)
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: cli.home)))
        var out: [String] = []
        let code = await ProbeRemote.run(home: cli.home, find: { _ in cli.exe }, emit: { out.append($0) })
        return (code, out)
    }

    @Test("明確取消勾選的那台不連，並印出跳過幾台")
    func skipsUnticked() async throws {
        let cli = try FakeCLI(answersAgents: true)
        defer { cli.cleanUp() }
        let r = await probe(cli) { $0.setMachine("herdr:m2", shown: false) }
        #expect(cli.pids("agents-m1").count == 1)
        #expect(cli.pids("agents-m2") == [])
        #expect(r.out.contains("跳過 1 台取消勾選的機器"))
        #expect(!r.out.contains { $0.hasPrefix("SPARE-BOX") })
        #expect(r.code == 0)
    }

    @Test("沒有取消勾選的：兩台都連，不印跳過那一行")
    func nothingSkipped() async throws {
        let cli = try FakeCLI(answersAgents: true)
        defer { cli.cleanUp() }
        let r = await probe(cli) { $0.setMachine("herdr:m2", shown: true) }
        #expect(cli.pids("agents-m1").count == 1)
        #expect(cli.pids("agents-m2").count == 1)
        #expect(!r.out.contains { $0.hasPrefix("跳過") })
        #expect(r.code == 0)
    }

    @Test("全部取消勾選：一台都不連，不當成沒裝 herdr")
    func allUnticked() async throws {
        let cli = try FakeCLI(answersAgents: true)
        defer { cli.cleanUp() }
        let r = await probe(cli) {
            $0.setMachine("herdr:m1", shown: false)
            $0.setMachine("herdr:m2", shown: false)
        }
        #expect(cli.pids("agents-m1") == [])
        #expect(cli.pids("agents-m2") == [])
        #expect(r.out.contains("跳過 2 台取消勾選的機器"))
        #expect(r.code == 0)
    }
}

@Suite("RexHostsMonitor —— 接線")
@MainActor
struct RexHostsWiringTests {

    /// 記下每一次的 argv 與給它的時限；回固定的 JSON。
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [(args: [String], timeout: TimeInterval)] = []
        var calls: [(args: [String], timeout: TimeInterval)] { lock.withLock { log } }
        var scans: [TimeInterval] { calls.filter { $0.args.contains("-S") }.map(\.timeout) }
        var lists: [TimeInterval] { calls.filter { $0.args.contains("hosts") }.map(\.timeout) }

        func run(_ args: [String], _ timeout: TimeInterval) -> HerdrRun {
            lock.withLock { log.append((args, timeout)) }
            let json = args.contains("hosts")
                ? #"{"home":{"label":"MAC-HOME"},"hosts":[{"host":{"id":"1","label":"WIN-DESKTOP","endpoints":["https://win.example.invalid"]}}]}"#
                : #"{"host_id":"h","failed":0,"blocks":[]}"#
            return HerdrRun(exitCode: 0, stdout: Data(json.utf8), stderr: Data(),
                            timedOut: false, launchFailed: false)
        }
    }

    private func monitor(_ fake: Fake, _ clock: TestClock, tick: TimeInterval) -> RexHostsMonitor {
        RexHostsMonitor(
            home: FileManager.default.temporaryDirectory.appendingPathComponent("qm-wire-\(UUID().uuidString)"),
            tick: tick,
            find: { _ in URL(fileURLWithPath: "/nonexistent/rex") },
            run: { _, args, _, _, timeout in fake.run(args, timeout) },
            now: { clock.now })
    }

    @Test("計時器掛上 run loop：不手動 poll()，到期了自己再讀第二次")
    func theTimerPolls() async throws {
        let fake = Fake(), clock = TestClock()
        let m = monitor(fake, clock, tick: 0.05)
        m.setPreferences(tickedWin())
        m.start()
        defer { m.stop() }
        try await waitUntil { fake.scans.count == 1 }
        clock.advance(120)
        try await waitUntil { fake.scans.count == 2 }
    }

    @Test("遠端掃描的時限是 RexCommand.remoteTimeout；清單是本機的那一個")
    func remoteScansGetTheRemoteTimeout() async throws {
        let fake = Fake(), clock = TestClock()
        let m = monitor(fake, clock, tick: 1000)
        m.setPreferences(tickedWin())
        m.start()
        defer { m.stop() }
        try await waitUntil { fake.scans.count == 1 }
        #expect(fake.scans == [RexCommand.remoteTimeout])
        #expect(fake.lists == [RexCommand.timeout])
    }
}
