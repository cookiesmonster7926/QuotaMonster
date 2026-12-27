import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 偏好開關接到掃描器上的那一段。掃描器一律換成替身 —— **不執行 rex**。
@Suite("DataStore —— Rex 掃描的偏好開關")
@MainActor
struct DataStoreRexTests {

    private final class FakeMonitor: RexPolling {
        var onOutcome: ((RexScanOutcome) -> Void)?
        var started = 0
        var stopped = 0
        func start() { started += 1 }
        func stop() { stopped += 1 }
    }

    private final class Made {
        var monitors: [FakeMonitor] = []
    }

    /// 假家目錄。`checksForUpdates` 一律關 —— `start()` 不可以在測試裡連網。
    private func home(rex: Bool?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-rexstore-\(UUID().uuidString)")
        var p = Preferences.empty
        p.checksForUpdates = false
        p.readsRexStatus = rex
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: root)))
        return root
    }

    private func store(_ home: URL, _ made: Made) -> DataStore {
        let s = DataStore(home: home)
        s.makeUsageReportMonitor = { _ in DataStoreAccountsTests.FakeReports() }   // 不執行 claude
        s.makeRexMonitor = { _ in
            let m = FakeMonitor()
            made.monitors.append(m)
            return m
        }
        s.makeRexHostsMonitor = { RexHostsMonitor(home: $0, find: { _ in nil }) }   // 不執行 rex
        return s
    }

    private func onDisk(_ home: URL) throws -> String {
        try String(contentsOf: Preferences.defaultURL(home: home), encoding: .utf8)
    }

    @Test("偏好關掉：start() 不建掃描器")
    func offMeansNoScan() throws {
        let h = try home(rex: false)
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        let s = store(h, made)
        s.start()
        defer { s.stop() }
        #expect(made.monitors.isEmpty)
    }

    @Test("沒調過：start() 建一個並啟動；偏好檔裡不會因此多出那個 key")
    func onByDefault() throws {
        let h = try home(rex: nil)
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        let s = store(h, made)
        s.start()
        defer { s.stop() }
        #expect(made.monitors.map(\.started) == [1])
        s.setPanelStyle(.simple)
        #expect(!(try onDisk(h)).contains("readsRexStatus"))
    }

    @Test("跑到一半關掉：停掉掃描器、不再收它的結果、pane 狀態拿掉；再打開建新的")
    func toggleWhileRunning() throws {
        let h = try home(rex: nil)
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        let s = store(h, made)
        s.start()
        defer { s.stop() }
        // 合成的 session（pid 不存在）＋合成的掃描結果。
        let live = LiveSession(session: ClaudeSession(
            pid: 90001, sessionId: "s90001", cwd: "/tmp/p",
            startedAt: Date(timeIntervalSince1970: 1_000_000), status: .idle))
        s.seedSyntheticSessions([live], trees: [:])
        let first = try #require(made.monitors.first)
        first.onOutcome?(.scanned(RexScan(hostId: "local", sessions: 1, blocks: [
            RexBlock(sessionId: "session:1", windowId: "window:1", blockId: "block:1", hostId: "local",
                     records: [RexRecord(state: .working, id: nil, updatedAt: nil,
                                         ownerPid: 90001, app: "claude-code")])
        ], failedCalls: 0, skippedBlocks: 0)))
        #expect(s.placements["s90001"]?.rexPane?.blockId == "block:1")

        s.setReadsRexStatus(false)
        #expect(first.stopped == 1)
        #expect(first.onOutcome == nil)
        #expect(s.placements["s90001"]?.rexPane == nil)
        #expect(s.origin(of: "s90001") == .unknown)
        #expect((try onDisk(h)).contains(#""readsRexStatus":false"#))

        s.setReadsRexStatus(true)
        #expect(made.monitors.map(\.started) == [1, 1])
    }

    @Test("沒 start() 的 DataStore（診斷建的那種）把開關打開也不建掃描器")
    func toggleWithoutStartDoesNotScan() throws {
        let h = try home(rex: false)
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        store(h, made).setReadsRexStatus(true)
        #expect(made.monitors.isEmpty)
    }

    @Test("--dump：偏好關掉時不掃（回 nil），沒調過時掃一次")
    func dumpRespectsThePreference() {
        var scans = 0
        let scan: () -> RexScanOutcome = { scans += 1; return .missed(.timedOut) }
        var off = Preferences.empty
        off.readsRexStatus = false
        #expect(Dump.rexOutcome(preferences: off, scan: scan) == nil)
        #expect(scans == 0)
        #expect(Dump.rexOutcome(preferences: .empty, scan: scan) == .missed(.timedOut))
        #expect(scans == 1)
    }
}
