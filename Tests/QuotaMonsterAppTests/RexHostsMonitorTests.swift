import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 找執行檔與執行都換成替身 —— **不執行 rex、不連任何機器**。
@Suite("RexHostsMonitor —— 只連勾選的、各台互不阻塞")
@MainActor
struct RexHostsMonitorTests {

    private static let win = "https://win.example.invalid"
    private static let lab = "https://lab.example.invalid"

    /// 假的 rex：記下每一次的 argv，照 argv 回固定的 JSON。
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [[String]] = []
        /// argv 裡有這個字時卡住，直到測試放行。
        var stuck: String?
        /// 找不找得到 rex。
        var installed = true
        let release = DispatchSemaphore(value: 0)

        var calls: [[String]] { lock.withLock { log } }
        /// 每一次 `-S` 的目標。
        var targets: [String] {
            calls.compactMap { a in a.firstIndex(of: "-S").map { a[$0 + 1] } }
        }
        var listCalls: Int { calls.filter { $0.contains("hosts") }.count }

        func run(_ args: [String]) -> HerdrRun {
            lock.withLock { log.append(args) }
            if let stuck, args.contains(stuck) { _ = release.wait(timeout: .now() + 90) }
            let json: String
            if args.contains("hosts") {
                json = #"{"home":{"label":"MAC-HOME"},"hosts":[{"host":{"id":"1","label":"WIN-DESKTOP","endpoints":["https://win.example.invalid"]}},{"host":{"id":"2","label":"LAB-BOX","endpoints":["ssh://lab","https://lab.example.invalid"]}},{"host":{"id":"3","label":"SSH-BOX","endpoints":["ssh://ssh-box"]}}]}"#
            } else {
                json = #"{"host_id":"h","failed":0,"blocks":[{"session_id":"s","block_id":"b","host_id":"h","records":[{"state":"idle","app":"claude-code"}]}]}"#
            }
            return HerdrRun(exitCode: 0, stdout: Data(json.utf8), stderr: Data(),
                            timedOut: false, launchFailed: false)
        }
    }

    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    private func ticked(_ keys: String...) -> Preferences {
        var p = Preferences.empty
        // 寫主機名，換成假清單裡那台的 key。
        let ids = ["win-desktop": "rex:1", "lab-box": "rex:2", "ssh-box": "rex:3"]
        for k in keys { p.setMachine(ids[k]!, shown: true) }
        return p
    }

    private func make(_ fake: Fake, _ clock: Clock) -> RexHostsMonitor {
        RexHostsMonitor(
            home: FileManager.default.temporaryDirectory.appendingPathComponent("qm-hosts-\(UUID().uuidString)"),
            tick: 1000,
            find: { _ in fake.installed ? URL(fileURLWithPath: "/nonexistent/rex") : nil },
            run: { _, args, _, _, _ in fake.run(args) },
            now: { clock.now })
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)     // 保險，見 `UsageReportMonitorTests.waitUntil`
        while !done() && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    /// 走一拍、讓假時鐘前進，重複 `n` 次。
    private func tick(_ m: RexHostsMonitor, _ clock: Clock, _ n: Int, by step: TimeInterval = 10) async throws {
        for _ in 0..<n {
            clock.now += step
            m.poll()
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @Test("一台都沒勾：清單照讀，-S 一次都沒有")
    func nothingTicked() async throws {
        let fake = Fake(), clock = Clock()
        let m = make(fake, clock)
        m.start()
        defer { m.stop() }
        try await waitUntil { fake.listCalls == 1 }
        try await tick(m, clock, 13)
        #expect(fake.listCalls >= 2)
        #expect(fake.targets == [])
    }

    @Test("沒裝 Rex：說得出來、只通知一次；裝了就接得上")
    func notInstalledIsReported() async throws {
        let fake = Fake(), clock = Clock()
        fake.installed = false
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop"))
        var changes = 0
        m.onChange = { _ in changes += 1 }
        m.start()
        defer { m.stop() }
        #expect(m.tracker.listFailure == .notInstalled)
        m.poll()
        #expect(changes == 1)
        #expect(fake.calls.isEmpty)

        fake.installed = true
        m.poll()
        try await waitUntil { m.tracker.hosts != nil }
        #expect(m.tracker.listFailure == nil)
    }

    @Test("只連勾的那一台，用 https 位址與遠端腳本；取消勾選之後一次都不再連")
    func onlyTickedThenStops() async throws {
        let fake = Fake(), clock = Clock()
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop"))
        m.start()
        defer { m.stop() }
        try await waitUntil { m.tracker.readings.first?.sessions?.count == 1 }
        try await tick(m, clock, 3)
        #expect(fake.targets.count >= 3)
        #expect(Set(fake.targets) == [Self.win])
        #expect(fake.calls.filter { $0.contains("-S") }.allSatisfy { $0.contains(RexCommand.remoteScanScript) })

        m.setPreferences(.empty)
        try await Task.sleep(for: .milliseconds(200))
        let before = fake.targets.count
        try await tick(m, clock, 5)
        #expect(fake.targets.count == before)
        #expect(m.tracker.readings == [])
    }

    @Test("一台卡住，另一台照讀；卡住的那台不重複派")
    func hostsDoNotBlockEachOther() async throws {
        let fake = Fake(), clock = Clock()
        fake.stuck = Self.lab
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop", "lab-box"))
        m.start()
        defer { fake.release.signal(); m.stop() }
        try await waitUntil { fake.targets.contains(Self.lab) && fake.targets.contains(Self.win) }
        try await tick(m, clock, 4)
        #expect(fake.targets.filter { $0 == Self.win }.count >= 4)
        #expect(fake.targets.filter { $0 == Self.lab }.count == 1)
    }

    @Test("只有 ssh 的主機勾了也不連 —— 一次 -S 都沒有")
    func sshOnlyNeverConnected() async throws {
        let fake = Fake(), clock = Clock()
        let m = make(fake, clock)
        m.setPreferences(ticked("ssh-box"))
        m.start()
        defer { m.stop() }
        try await waitUntil { m.tracker.hosts != nil }
        try await tick(m, clock, 5)
        #expect(fake.targets == [])
    }

    @Test("本機 host_id 交進去之後，同一台不算；Rex 讀取關掉再打開也還記得")
    func localHostIdDropsSelf() async throws {
        let fake = Fake(), clock = Clock()
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop"))
        m.start()
        defer { m.stop() }
        try await waitUntil { m.tracker.readings.first?.sessions?.count == 1 }
        m.setLocalHostId("h")                                  // 假 rex 回報的就是 "h"
        #expect(m.tracker.readings == [])

        var off = ticked("win-desktop")
        off.readsRexStatus = false
        m.setPreferences(off)
        m.setPreferences(ticked("win-desktop"))
        #expect(m.tracker.localHostId == "h")
    }

    @Test("偏好關掉讀 Rex：任何 rex 都不執行")
    func rexOffRunsNothing() async throws {
        let fake = Fake(), clock = Clock()
        let m = make(fake, clock)
        var p = ticked("win-desktop")
        p.readsRexStatus = false
        m.setPreferences(p)
        m.start()
        defer { m.stop() }
        try await tick(m, clock, 3, by: 60)
        #expect(fake.calls == [])
    }

    @Test("清單還在讀就 stop()：晚到的清單不收，也不會因此去連任何一台")
    func lateListDoesNotConnect() async throws {
        let fake = Fake(), clock = Clock()
        fake.stuck = "hosts"
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop"))
        m.start()
        try await waitUntil { fake.listCalls == 1 }
        m.stop()
        fake.release.signal()
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.tracker.hosts == nil)
        #expect(fake.targets == [])
    }

    @Test("stop() 之後不再執行、晚到的結果不收")
    func stopDrops() async throws {
        let fake = Fake(), clock = Clock()
        fake.stuck = Self.win
        let m = make(fake, clock)
        m.setPreferences(ticked("win-desktop"))
        m.start()
        try await waitUntil { fake.targets == [Self.win] }
        m.stop()
        fake.release.signal()
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.tracker.readings == [])
        #expect(fake.targets == [Self.win])
    }
}
