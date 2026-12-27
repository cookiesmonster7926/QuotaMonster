import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// `RexMonitor` 的排程與停止。找執行檔與掃描都換成替身 —— **不執行 rex**。
@Suite("RexMonitor —— 輪詢與停止")
@MainActor
struct RexMonitorPollTests {

    /// 掃描在背景執行緒跑，計數要鎖。
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    private final class Box { var outcomes: [RexScanOutcome] = [] }

    /// 只是一個佔位的路徑：替身不會去執行它。
    private nonisolated static let fakeExe = URL(fileURLWithPath: "/nonexistent/rex")

    private func home() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-rexpoll-\(UUID().uuidString)")
    }

    /// 上限只是保險，見 `UsageReportMonitorTests.waitUntil`。
    private func waitUntil(_ limit: TimeInterval = 60,_ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(limit)
        while !done() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func monitor(_ home: URL, scans: Counter) -> RexMonitor {
        RexMonitor(home: home, interval: 0.05, find: { _ in Self.fakeExe }, scan: { _, _, _ in
            scans.bump()
            return .missed(.timedOut)
        })
    }

    @Test("回來之後下一拍會再掃；stop() 之後不再掃")
    func keepsPollingUntilStopped() async throws {
        let h = home()
        defer { try? FileManager.default.removeItem(at: h) }
        let scans = Counter()
        let got = Box()
        let m = monitor(h, scans: scans)
        m.onOutcome = { got.outcomes.append($0) }
        m.start()
        defer { m.stop() }
        try await waitUntil { got.outcomes.count >= 3 }
        #expect(got.outcomes.count >= 3)

        m.stop()
        try await Task.sleep(for: .milliseconds(200))     // 停之前已經派出去的那一次
        let after = scans.value
        try await Task.sleep(for: .milliseconds(500))     // 十拍
        #expect(scans.value == after)
    }

    @Test("stop() 之後才回來的結果不進 onOutcome")
    func lateResultIsDropped() async throws {
        let h = home()
        defer { try? FileManager.default.removeItem(at: h) }
        let release = DispatchSemaphore(value: 0)
        let entered = Counter()
        let returned = Counter()
        let got = Box()
        let m = RexMonitor(home: h, find: { _ in Self.fakeExe }, scan: { _, _, _ in
            entered.bump()
            _ = release.wait(timeout: .now() + 90)
            returned.bump()
            return .missed(.timedOut)
        })
        m.onOutcome = { got.outcomes.append($0) }
        m.start()
        defer { m.stop(); release.signal() }
        try await waitUntil { entered.value == 1 }
        #expect(entered.value == 1)

        m.stop()
        release.signal()
        try await waitUntil { returned.value == 1 }
        #expect(returned.value == 1)
        try await Task.sleep(for: .milliseconds(500))     // 讓回主執行緒的那一步跑完
        #expect(got.outcomes.isEmpty)
    }

    @Test("DataStore.stop() 之後不再掃、不再收結果")
    func storeStopStopsScanning() async throws {
        let h = home()
        defer { try? FileManager.default.removeItem(at: h) }
        // `checksForUpdates` 關掉 —— `start()` 不可以在測試裡連網。
        var p = Preferences.empty
        p.checksForUpdates = false
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: h)))

        let scans = Counter()
        let m = monitor(h, scans: scans)
        let store = DataStore(home: h)
        store.makeRexMonitor = { _ in m }
        store.makeRexHostsMonitor = { RexHostsMonitor(home: $0, find: { _ in nil }) }   // 不執行 rex
        store.makeUsageReportMonitor = { _ in DataStoreAccountsTests.FakeReports() }   // 不執行 claude
        store.start()
        defer { store.stop(); m.stop() }
        try await waitUntil { scans.value >= 2 }
        #expect(scans.value >= 2)

        store.stop()
        #expect(m.onOutcome == nil)
        try await Task.sleep(for: .milliseconds(200))
        let after = scans.value
        try await Task.sleep(for: .milliseconds(500))
        #expect(scans.value == after)
    }
}
