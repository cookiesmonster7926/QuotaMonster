import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 找帳號、找執行檔、問 —— 全部換成替身。子行程那段用系統的 `/bin/sh`，**不執行 claude**。
@Suite("UsageReportMonitor —— 輪詢、停止與子行程")
@MainActor
struct UsageReportMonitorTests {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        private var running = 0
        private var peak = 0
        func enter(_ id: String) { lock.withLock { seen.append(id); running += 1; peak = max(peak, running) } }
        func leave() { lock.withLock { running -= 1 } }
        var ids: [String] { lock.withLock { seen } }
        var mostAtOnce: Int { lock.withLock { peak } }
    }

    private final class Box { var trackers: [UsageReportTracker] = []; var accounts: [ClaudeAccount] = [] }

    private nonisolated static let fakeExe = URL(fileURLWithPath: "/nonexistent/claude")
    private nonisolated static let a = ClaudeAccount(configDir: nil, accountUUID: "acct-a", planName: nil)
    private nonisolated static let b = ClaudeAccount(configDir: URL(fileURLWithPath: "/nonexistent/.claude-acct-b"),
                                                     accountUUID: "acct-b", planName: nil)

    private func home() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qm-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 成立就立刻往下走，上限見 `Patience`。
    private nonisolated func waitUntil(_ limit: TimeInterval = 60,_ done: @MainActor () -> Bool) async throws {
        var patience = Patience(limit)
        while await !done() && patience.left() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("兩個帳號輪流問、同時最多一個、結果帶出去；stop() 之後不再問")
    func pollsBothThenStops() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let c = Counter()
        let got = Box()
        let m = UsageReportMonitor(home: h, tick: 0.02, discover: { _ in [Self.a, Self.b] },
                                   find: { _ in Self.fakeExe }, ask: { _, account, _, _ in
            c.enter(account.id)
            Thread.sleep(forTimeInterval: 0.1)
            c.leave()
            return .success(UsageReport(rows: []))
        })
        m.onChange = { got.accounts = $0; got.trackers.append($1) }
        m.start()
        defer { m.stop() }
        try await waitUntil { got.trackers.last?.state(Self.b.id)?.report != nil }
        #expect(c.ids == [Self.a.id, Self.b.id])
        #expect(c.mostAtOnce == 1)
        #expect(got.accounts == [Self.a, Self.b])
        #expect(got.trackers.last?.state(Self.a.id)?.report == UsageReport(rows: []))
        #expect(got.trackers.last?.state(Self.b.id)?.report == UsageReport(rows: []))
        m.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.ids.count == 2)
    }

    @Test("沒裝 claude：不問，回報 notInstalled")
    func notInstalled() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let c = Counter()
        let got = Box()
        // 時鐘停住：機器忙到這條測試拖過重試間隔時，第二次失敗是對的，但不是這裡要看的。
        let start = Date()
        let m = UsageReportMonitor(home: h, tick: 0.02, now: { start },
                                   discover: { _ in [Self.a] },
                                   find: { _ in nil }, ask: { _, account, _, _ in
            c.enter(account.id)
            return .failure(.timedOut)
        })
        m.onChange = { got.trackers.append($1) }
        m.start()
        defer { m.stop() }
        try await waitUntil { !got.trackers.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.ids.isEmpty)
        #expect(got.trackers.count == 1)
        #expect(got.trackers.first?.state(Self.a.id)?.failure == .notInstalled)
    }

    @Test("stop() 取消在途的那一次；晚回來的結果不進 onChange")
    func stopCancelsAndDropsLateResult() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let c = Counter()
        let got = Box()
        let release = DispatchSemaphore(value: 0)
        let handles = HandleBox()
        let m = UsageReportMonitor(home: h, tick: 0.02, discover: { _ in [Self.a] },
                                   find: { _ in Self.fakeExe }, ask: { _, account, _, handle in
            handles.set(handle)
            c.enter(account.id)
            _ = release.wait(timeout: gateLimit())
            c.leave()
            return .success(UsageReport(rows: []))
        })
        m.onChange = { got.trackers.append($1) }
        m.start()
        defer { m.stop(); release.signal() }
        try await waitUntil { c.ids.count == 1 }
        #expect(handles.value?.isCancelled == false)
        let before = got.trackers.count         // 找到帳號那一次
        #expect(before == 1)
        m.stop()
        #expect(handles.value?.isCancelled == true)
        release.signal()
        try await Task.sleep(for: .milliseconds(300))
        #expect(got.trackers.count == before)
    }

    /// 計時器在 `stop()` 之前已經排進主執行緒的那一拍，停掉之後才輪到它。
    @Test("stop() 之後才輪到的那一拍什麼都不做")
    func pollAfterStopIsIgnored() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let c = Counter()
        let got = Box()
        let m = UsageReportMonitor(home: h, tick: 600, discover: { _ in [Self.a] },
                                   find: { _ in Self.fakeExe }, ask: { _, account, _, _ in
            c.enter(account.id)
            return .success(UsageReport(rows: []))
        })
        m.onChange = { got.trackers.append($1) }
        m.start()
        try await waitUntil { got.trackers.last?.state(Self.a.id)?.report != nil }
        m.stop()
        let changes = got.trackers.count
        m.poll()
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.ids.count == 1)
        #expect(got.trackers.count == changes)
    }

    private final class HandleBox: @unchecked Sendable {
        private let lock = NSLock()
        private var h: ProcessHandle?
        func set(_ x: ProcessHandle) { lock.withLock { h = x } }
        var value: ProcessHandle? { lock.withLock { h } }
    }

    private func pid(in file: URL) -> Int32? {
        (try? String(contentsOf: file, encoding: .utf8))
            .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// 紅的時候也不留孤兒：只收自己記下的那一個，而且它得還是 sleep。
    private func reap(_ file: URL) {
        if let pid = pid(in: file), SessionActivator.executablePath(pid) == "/bin/sleep" { kill(pid, SIGKILL) }
    }

    @Test("超過時限就收掉子行程，暫存資料夾刪掉")
    func timeoutKills() throws {
        let h = try home()
        let pidFile = h.appendingPathComponent("pid")
        defer { reap(pidFile); try? FileManager.default.removeItem(at: h) }
        let run = UsageReportMonitor.runBlocking(URL(fileURLWithPath: "/bin/sh"),
                                                 ["-c", "echo $$ > \"$0\"; exec /bin/sleep 600", pidFile.path],
                                                 home: h, environment: [:], handle: ProcessHandle(), timeout: 2)
        #expect(run.timedOut)
        let child = try #require(pid(in: pidFile))
        #expect(kill(child, 0) == -1 && errno == ESRCH)
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: UsageReportCommand.scratchRoot(home: h).path) == [])
    }

    @Test("cancel() 收掉在跑的子行程；先 cancel 再跑就根本不啟動")
    func cancelKills() async throws {
        let h = try home()
        let pidFile = h.appendingPathComponent("pid")
        defer { reap(pidFile); try? FileManager.default.removeItem(at: h) }
        let script = "echo $$ > \"$0\"; exec /bin/sleep 600"
        let handle = ProcessHandle()
        // 跟出貨的一樣放在自己的執行緒：佔住 Swift 的執行緒池，核心少的機器上別的測試就動不了。
        async let run = withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                done.resume(returning: UsageReportMonitor.runBlocking(
                    URL(fileURLWithPath: "/bin/sh"), ["-c", script, pidFile.path],
                    home: h, environment: [:], handle: handle, timeout: gateSeconds))
            }
        }
        try await waitUntil { (try? String(contentsOf: pidFile, encoding: .utf8))?.hasSuffix("\n") == true }
        handle.cancel()
        let result = await run
        #expect(!result.timedOut)
        #expect(result.exitCode == SIGTERM)     // 是 cancel 收掉的，不是 sleep 自己睡完
        let child = try #require(pid(in: pidFile))
        #expect(kill(child, 0) == -1 && errno == ESRCH)

        let marker = h.appendingPathComponent("ran")
        let late = UsageReportMonitor.runBlocking(URL(fileURLWithPath: "/bin/sh"), ["-c", ": > \"$0\"", marker.path],
                                                  home: h, environment: [:], handle: handle, timeout: 20)
        #expect(late.launchFailed)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("ask 把量過的 argv、清過的環境、固定的工作目錄交給子行程，並解析它印的東西")
    func askWiresEverything() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        // 替身 claude：把收到的 argv／環境／cwd 寫進檔，印一行報表。
        let exe = h.appendingPathComponent("fake-claude")
        try """
        #!/bin/sh
        for a in "$@"; do printf '%s|' "$a"; done > "\(h.path)/argv"
        /usr/bin/env > "\(h.path)/env"
        /bin/pwd -P > "\(h.path)/cwd"
        echo '{"type":"assistant","usage_report":{"rate_limits":{"limits":[]}}}'
        """.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        setenv("CLAUDE_QM_PROBE", "1", 1)
        defer { unsetenv("CLAUDE_QM_PROBE") }

        let got = UsageReportMonitor.ask(exe, account: Self.b, home: h, handle: ProcessHandle())
        #expect(got == .success(UsageReport(rows: [])))
        func read(_ name: String) throws -> String {
            try String(contentsOf: h.appendingPathComponent(name), encoding: .utf8)
        }
        #expect(try read("argv") == UsageReportCommand.arguments.map { $0 + "|" }.joined())
        let env = try read("env").split(separator: "\n").map(String.init)
        #expect(!env.contains { $0.hasPrefix("CLAUDE_QM_PROBE=") })
        #expect(env.contains("CLAUDE_CONFIG_DIR=/nonexistent/.claude-acct-b"))
        #expect(try read("cwd").hasSuffix(
            "/Library/Application Support/QuotaMonster/usage-report-cwd\n"))
    }

    /// npm 裝的那一種：`claude` 是符號連結，指到一支要靠 PATH 找直譯器的腳本。
    @Test("直譯器放在執行檔旁邊（連結那一側或本體那一側）都找得到",
          arguments: ["bin", "lib"])
    func findsTheInterpreterBesideTheExecutable(where side: String) throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let fm = FileManager.default
        for dir in ["bin", "lib"] {
            try fm.createDirectory(at: h.appendingPathComponent(dir),
                                   withIntermediateDirectories: true)
        }
        // 名字是編的：機器上不會有別的同名直譯器。
        let name = "qm-fake-node-\(UUID().uuidString)"
        func script(_ text: String, to url: URL) throws {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        try script("""
        #!/bin/sh
        echo '{"type":"assistant","usage_report":{"rate_limits":{"limits":[]}}}'
        """, to: h.appendingPathComponent(side).appendingPathComponent(name))
        let target = h.appendingPathComponent("lib/cli.js")
        try script("#!/usr/bin/env \(name)\n", to: target)
        let link = h.appendingPathComponent("bin/claude")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(UsageReportMonitor.ask(link, account: Self.a, home: h, handle: ProcessHandle())
                == .success(UsageReport(rows: [])))
    }

    @Test("start() 清掉上一次執行留下的暫存資料夾")
    func startSweepsTheScratch() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let fm = FileManager.default
        let left = UsageReportCommand.scratchRoot(home: h).appendingPathComponent("left-over")
        try fm.createDirectory(at: left, withIntermediateDirectories: true)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)],
                             ofItemAtPath: left.path)
        let m = UsageReportMonitor(home: h, tick: 600, discover: { _ in [] },
                                   find: { _ in nil }, ask: { _, _, _, _ in .failure(.timedOut) })
        m.start()
        defer { m.stop() }
        #expect(!fm.fileExists(atPath: left.path))
    }

    @Test("ask 給子行程的時限是 `UsageReportCommand.timeout`")
    func askUsesTheTimeoutConstant() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        var given: [TimeInterval] = []
        let got = UsageReportMonitor.ask(Self.fakeExe, account: Self.a, home: h,
                                         handle: ProcessHandle()) { _, _, _, _, _, timeout in
            given.append(timeout)
            return HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(),
                            timedOut: true, launchFailed: false)
        }
        #expect(given == [UsageReportCommand.timeout])
        #expect(got == .failure(.timedOut))
    }

    @Test("暫存檔只有自己讀得到：資料夾 0700、檔案 0600")
    func scratchIsPrivate() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let root = UsageReportCommand.scratchRoot(home: h).path
        let run = UsageReportMonitor.runBlocking(
            URL(fileURLWithPath: "/bin/sh"),
            ["-c", "/usr/bin/stat -f %Lp \"$0\"/* \"$0\"/*/out", root],
            home: h, environment: [:], handle: ProcessHandle(), timeout: 20)
        #expect(run.exitCode == 0)
        #expect(String(decoding: run.stdout, as: UTF8.self) == "700\n600\n")
    }

    @Test("accounts 讀真的目錄；executable 只認可執行的檔")
    func discoveryOnDisk() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let fm = FileManager.default
        let dir = h.appendingPathComponent(".claude-acct-b")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"oauthAccount":{"accountUuid":"acct-b"}}"#
            .write(to: dir.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        #expect(UsageReportMonitor.accounts(home: h).map(\.accountUUID) == ["acct-b"])

        let bin = h.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let exe = bin.appendingPathComponent("claude")
        fm.createFile(atPath: exe.path, contents: nil, attributes: [.posixPermissions: 0o700])
        #expect(UsageReportMonitor.executable(home: h)?.path == exe.path)
    }

    @Test("帳號清單每 60 秒重找一次；換了帳號，舊帳號的數字不留")
    func rediscovers() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let accounts = AccountBox([Self.a])
        let clock = Clock()
        let got = Box()
        let m = UsageReportMonitor(home: h, tick: 0.02, now: { clock.now },
                                   discover: { _ in accounts.value }, find: { _ in Self.fakeExe },
                                   ask: { _, _, _, _ in .success(UsageReport(rows: [])) })
        m.onChange = { got.accounts = $0; got.trackers.append($1) }
        m.start()
        defer { m.stop() }
        try await waitUntil { got.trackers.count >= 1 }
        accounts.set([Self.b])
        clock.advance(59)
        try await Task.sleep(for: .milliseconds(100))
        #expect(got.accounts == [Self.a])
        clock.advance(1)
        try await waitUntil { got.accounts == [Self.b] && got.trackers.last?.state(Self.b.id)?.report != nil }
        #expect(got.accounts == [Self.b])
        #expect(got.trackers.last?.state(Self.a.id) == nil)
    }

    private final class AccountBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v: [ClaudeAccount]
        init(_ v: [ClaudeAccount]) { self.v = v }
        func set(_ x: [ClaudeAccount]) { lock.withLock { v = x } }
        var value: [ClaudeAccount] { lock.withLock { v } }
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
        func advance(_ s: TimeInterval) { now = now.addingTimeInterval(s) }
    }
}
