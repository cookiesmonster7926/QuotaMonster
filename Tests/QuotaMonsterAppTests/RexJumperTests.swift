import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// ⚠️ **不執行真的 rex、不叫任何 app 到前面。** 外部指令是替身（閉包，或寫在暫存家目錄裡的
/// 假 `rex` 腳本）；`bringForward` 一律是替身。
@Suite("RexJumper —— 按下「跳過去」之後")
@MainActor
struct RexJumperTests {

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    /// 等背景那一邊記下第一筆；最多 5 秒，免得接線壞掉時整套卡住。
    private func firstEntry(_ log: Log) async {
        for _ in 0..<500 where log.all.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!log.all.isEmpty)
    }

    private nonisolated static let exe = URL(fileURLWithPath: "/nonexistent/rex")

    private nonisolated static func session(_ pid: Int32) -> String { "session:\(pid)" }

    private nonisolated static func scanned(_ pids: [Int32]) -> RexScanOutcome {
        .scanned(RexScan(hostId: "h", sessions: pids.count, blocks: pids.map { pid in
            RexBlock(sessionId: session(pid), windowId: "window:\(pid)", blockId: "block:\(pid)",
                     hostId: "h", records: [RexRecord(state: .idle, id: nil, updatedAt: nil,
                                                      ownerPid: pid, app: "claude-code")])
        }, failedCalls: 0, skippedBlocks: 0))
    }

    private nonisolated static let clientsJSON = """
    {"clients":[{"client_id":"client:d1","info":{"kind":"app"},"principal":{"transport":"unix"},
                 "session_ids":["session:41","session:42"]}]}
    """

    private nonisolated static func ok(_ stdout: String = "", exit: Int32 = 0) -> HerdrRun {
        HerdrRun(exitCode: exit, stdout: Data(stdout.utf8), stderr: Data(),
                 timedOut: false, launchFailed: false)
    }

    private func jumper(_ log: Log, enabled: Bool = true, isRex: Bool = true,
                        activated: Bool = true, installed: Bool = true,
                        deadline: TimeInterval = 3600,  // 不測期限的：機器再忙都不可以先到
                        scan: (@Sendable () -> RexScanOutcome)? = nil,
                        run: (@Sendable ([String]) -> HerdrRun)? = nil) -> RexJumper {
        RexJumper(
            enabled: { enabled },
            bringForward: { pid in
                log.add("front \(pid)")
                return RexJumper.Front(activated: activated, isRex: isRex)
            },
            find: { installed ? Self.exe : nil },
            scan: { _, _ in
                log.add("scan")
                return scan?() ?? Self.scanned([41, 42])
            },
            run: { _, args, _ in
                log.add(args.contains("session.select")
                        ? args.suffix(2).joined(separator: " ") : "list")
                return run?(args) ?? Self.ok(args.contains("ls") ? Self.clientsJSON : "")
            },
            deadline: deadline)
    }

    private static let select41 = "session_id=session:41 window_id=window:41"
    private static let select42 = "session_id=session:42 window_id=window:42"

    @Test("先叫到前面（回傳前就做完），再掃、列 client、切那一個分頁")
    func switches() async throws {
        let log = Log()
        let press = jumper(log).press(pid: 41)
        #expect(press.activated)
        #expect(log.all.first == "front 41")
        #expect(await press.followUp?.value == .switched)
        #expect(log.all == ["front 41", "scan", "list", Self.select41])
    }

    // 看在哪個執行緒上跑，不看時間：整套一起跑時主執行緒常常忙好幾秒。
    @Test("掃描與指令不在主執行緒上等")
    func doesNotBlockMain() async {
        let threads = Log()
        let press = jumper(Log(), scan: {
            threads.add(Thread.isMainThread ? "main" : "background")
            return Self.scanned([41])
        }, run: { args in
            threads.add(Thread.isMainThread ? "main" : "background")
            return Self.ok(args.contains("ls") ? Self.clientsJSON : "")
        }).press(pid: 41)
        #expect(await press.followUp?.value == .switched)
        #expect(threads.all == ["background", "background", "background"])
    }

    @Test("偏好關著：照樣叫到前面，一次都不執行 rex")
    func preferenceOff() {
        let log = Log()
        let press = jumper(log, enabled: false).press(pid: 41)
        #expect(press.activated)
        #expect(press.followUp == nil)
        #expect(log.all == ["front 41"])
    }

    @Test("不是 Rex 的 session、沒裝 rex：只叫到前面")
    func notRexOrNotInstalled() {
        for (isRex, installed) in [(false, true), (true, false)] {
            let log = Log()
            let press = jumper(log, isRex: isRex, installed: installed).press(pid: 41)
            #expect(press.followUp == nil)
            #expect(log.all == ["front 41"])
        }
    }

    @Test("叫不到前面照實回報")
    func reportsActivation() {
        let press = jumper(Log(), isRex: false, activated: false).press(pid: 41)
        #expect(!press.activated)
    }

    @Test("掃描失敗、清單指令失敗 → 不切、不重試")
    func failuresStay() async {
        let missed = Log()
        let a = jumper(missed, scan: { .missed(.timedOut) }).press(pid: 41)
        #expect(await a.followUp?.value == .stayed(.noScan))
        #expect(missed.all == ["front 41", "scan"])

        let badList = Log()
        let b = jumper(badList, run: { _ in Self.ok(Self.clientsJSON, exit: 1) }).press(pid: 41)
        #expect(await b.followUp?.value == .stayed(.noClientList))
        #expect(badList.all == ["front 41", "scan", "list"])
    }

    @Test("Rex 拒絕切換（Remote Control 沒開）→ 停在前面，只試一次")
    func refused() async {
        let log = Log()
        let press = jumper(log, run: { args in
            args.contains("ls") ? Self.ok(Self.clientsJSON) : Self.ok(exit: 1)
        }).press(pid: 41)
        #expect(await press.followUp?.value == .refused)
        #expect(log.all == ["front 41", "scan", "list", Self.select41])
    }

    @Test("連按兩個：後按的切，前一個還沒切的作廢")
    func laterPressWins() async {
        let log = Log()
        let gate = DispatchSemaphore(value: 0)
        let scans = Log()
        let j = jumper(log, scan: {
            scans.add("x")
            // 第一次掃描卡住，直到第二次按完、跑完。
            if scans.all.count == 1 { _ = gate.wait(timeout: .now() + 60) }
            return Self.scanned([41, 42])
        })
        let first = j.press(pid: 41)
        await firstEntry(scans)
        let second = j.press(pid: 42)
        #expect(await second.followUp?.value == .switched)
        gate.signal()
        #expect(await first.followUp?.value == .cancelled)
        #expect(log.all.filter { $0.hasPrefix("session_id=") } == [Self.select42])
    }

    @Test("後按的是別種 session（不用切分頁）也一樣作廢前一個")
    func laterNonRexPressCancels() async {
        let log = Log()
        let gate = DispatchSemaphore(value: 0)
        let scans = Log()
        let rex = Log()
        let j = RexJumper(
            enabled: { true },
            bringForward: { pid in
                rex.add("front")
                return RexJumper.Front(activated: true, isRex: pid == 41)
            },
            find: { Self.exe },
            scan: { _, _ in
                scans.add("x")
                _ = gate.wait(timeout: .now() + 60)
                return Self.scanned([41])
            },
            run: { _, args, _ in
                log.add(args.contains("ls") ? "list" : "select")
                return Self.ok(Self.clientsJSON)
            },
            deadline: 60)
        let first = j.press(pid: 41)
        await firstEntry(scans)
        #expect(j.press(pid: 7).followUp == nil)
        gate.signal()
        #expect(await first.followUp?.value == .cancelled)
        #expect(!log.all.contains("select"))
    }

    @Test("拖太久就不切了：使用者早就在做別的事")
    func expires() async {
        let log = Log()
        let press = jumper(log, deadline: 0.05, scan: {
            Thread.sleep(forTimeInterval: 0.2)
            return Self.scanned([41])
        }).press(pid: 41)
        #expect(await press.followUp?.value == .expired)
        #expect(!log.all.contains(Self.select41))
    }

    // ── 接線 ───────────────────────────────────────────────────

    /// 暫存家目錄裡放一支假的 `rex`，放在候選路徑的第一個。
    private func fakeHome() throws -> (home: URL, calls: URL) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-jump-\(UUID().uuidString)")
        let exe = RexCommand.candidatePaths(home: home)[0]
        let dir = exe.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let calls = home.appendingPathComponent("calls")
        let script = """
        #!/bin/sh
        here="$(/usr/bin/dirname "$0")"
        case "$*" in
          *"client ls"*) echo "$*" >> '\(calls.path)'; /bin/cat "$here/clients.json" ;;
          *session.select*) echo "$*" >> '\(calls.path)' ;;
          *) echo scan >> '\(calls.path)'; /bin/cat "$here/scan.json" ;;
        esac
        """
        try Data(script.utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        let scan = """
        {"host_id":"h","sessions":1,"failed":0,"blocks":[{"session_id":"session:a1",
         "window_id":"window:c1","block_id":"block:b1","host_id":"h",
         "records":[{"state":"idle","owner":{"pid":41}}]}]}
        """
        let clients = """
        {"clients":[{"client_id":"client:d1","info":{"kind":"app"},"principal":{"transport":"unix"},
                     "session_ids":["session:a1"]}]}
        """
        try Data(scan.utf8).write(to: dir.appendingPathComponent("scan.json"))
        try Data(clients.utf8).write(to: dir.appendingPathComponent("clients.json"))
        return (home, calls)
    }

    /// ⚠️ `find` 只認暫存家目錄裡那一支：找不到就是沒有，絕不退到這台機器上真的 rex。
    private func system(_ home: URL, _ log: Log) -> RexJumper {
        RexJumper.system(
            home: home,
            find: { home in
                let fake = RexCommand.candidatePaths(home: home)[0]
                return FileManager.default.isExecutableFile(atPath: fake.path) ? fake : nil
            },
            bringForward: { pid in
                log.add("front \(pid)")
                return RexJumper.Front(activated: true, isRex: true)
            },
            // 出貨的 5 秒在高負載下會先到；這裡驗的是接線，不是期限。
            limit: 3600)
    }

    @Test("出貨的組法：真的掃描、真的子行程、真的參數（對著假的 rex）")
    func systemWiring() async throws {
        let (home, calls) = try fakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let press = system(home, Log()).press(pid: 41)
        #expect(await press.followUp?.value == .switched)
        let lines = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines == [
            "scan",
            "--autostart=false --timeout 3s client ls --json",
            "--autostart=false --timeout 3s -C client:d1 do session.select "
                + "session_id=session:a1 window_id=window:c1",
        ])
    }

    @Test("出貨的組法讀偏好檔：關著就一次都不執行；沒有檔＝開")
    func systemReadsPreference() throws {
        let (home, calls) = try fakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(RexJumper.readsRex(home: home))
        var off = Preferences.empty
        off.readsRexStatus = false
        #expect(Preferences.save(off, to: Preferences.defaultURL(home: home)))
        #expect(!RexJumper.readsRex(home: home))
        let log = Log()
        let press = system(home, log).press(pid: 41)
        #expect(press.followUp == nil)
        #expect(log.all == ["front 41"])
        #expect(!FileManager.default.fileExists(atPath: calls.path))
    }

    @Test("SessionActivator.activate（提醒卡呼叫的那一支）走的是 jumper")
    func activateGoesThroughTheJumper() {
        let log = Log()
        let saved = SessionActivator.jumper
        defer { SessionActivator.jumper = saved }
        SessionActivator.jumper = jumper(log, isRex: false)
        // 這個 pid 不存在：就算接線被換掉，也沒有東西會被叫到前面。
        #expect(SessionActivator.activate(pid: Int32.max))
        #expect(log.all == ["front \(Int32.max)"])
    }
}
