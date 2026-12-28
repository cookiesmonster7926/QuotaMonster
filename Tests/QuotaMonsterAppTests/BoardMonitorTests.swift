import Foundation
import Testing
@testable import QuotaMonsterCore
@testable import QuotaMonsterApp

@Suite("BoardMonitor —— 派工紀錄的背景同步")
@MainActor
struct BoardMonitorTests {

    private nonisolated static let a = "00000000-0000-4000-8000-0000000000a1"
    private nonisolated static let b = "00000000-0000-4000-8000-0000000000b2"
    private nonisolated static let c = "00000000-0000-4000-8000-0000000000c3"

    private nonisolated static func session(_ id: String, at: Double) -> BoardSession {
        BoardSession(sessionId: id, atMs: at, project: "alpha", branch: nil,
                     callLimit: 60, tokenLimit: 200_000, tickets: [])
    }

    private final class Fake: Sendable {
        struct Log: Sendable {
            var calls = 0
            var running = 0
            var peak = 0
            var onMain = false
            var times: [Date] = []
        }
        let log = Locked(Log())
        let gate = DispatchSemaphore(value: 0)
        let held = Locked(false)
        var calls: Int { log.value.calls }

        func read() -> BoardMonitor.Read {
            return { _, now in
                let main = pthread_main_np() != 0
                let n = self.log.mutate { log -> Int in
                    log.calls += 1
                    log.running += 1
                    log.peak = max(log.peak, log.running)
                    log.onMain = log.onMain || main
                    log.times.append(now)
                    return log.calls
                }
                defer { self.log.mutate { $0.running -= 1 } }
                if self.held.value { _ = self.gate.wait(timeout: .now() + 90) }
                return ([BoardMonitorTests.session(BoardMonitorTests.a, at: Double(n))], [])
            }
        }

        func release() {
            held.mutate { $0 = false }
            gate.signal()
        }
    }

    private struct Rig {
        let clock = MonitorClock()
        let fake = Fake()
        let changes: Locked<[BoardSnapshot]> = Locked([])
        let monitor: BoardMonitor

        @MainActor
        init(tick: TimeInterval = 600) {
            let clock = self.clock, changes = self.changes
            monitor = BoardMonitor(home: URL(fileURLWithPath: "/nonexistent/demo"), tick: tick,
                                   now: { clock.now }, read: fake.read())
            monitor.onChange = { snapshot in changes.mutate { $0.append(snapshot) } }
        }

        @MainActor
        func close() {
            monitor.stop()
            fake.release()
        }

        @MainActor
        func tick(after seconds: TimeInterval) async {
            clock.advance(seconds)
            monitor.poll()
            await monitor.waitUntilIdle()
        }
    }

    private func at(_ s: TimeInterval) -> Date { MonitorClock.start.addingTimeInterval(s) }

    @Test("第一次讀到之前沒有快照；讀到後帶開始的時刻，時刻也交給讀取函式")
    func firstSnapshot() async throws {
        let rig = Rig()
        defer { rig.close() }
        #expect(rig.monitor.snapshot == nil)
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.snapshot?.updatedAt == at(0))
        #expect(rig.monitor.snapshot?.live == [Self.session(Self.a, at: 1)])
        #expect(rig.changes.value.count == 1)
        #expect(rig.fake.log.value.times == [at(0)])
    }

    @Test("沒人看 60 秒一次，有人看 5 秒一次；打開就要一次")
    func cadence() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 59)
        #expect(rig.fake.calls == 1)
        await rig.tick(after: 1)
        #expect(rig.fake.calls == 2)
        rig.clock.advance(2)
        rig.monitor.setWatched(true)
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 3)
        await rig.tick(after: 4)
        #expect(rig.fake.calls == 3)
        await rig.tick(after: 1)
        #expect(rig.fake.calls == 4)
        rig.monitor.setWatched(false)
        await rig.tick(after: 5)
        #expect(rig.fake.calls == 4)
    }

    @Test("拍子早了零點幾秒也算到期，早一秒不算")
    func toleratesTimerJitter() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.setWatched(true)
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 4)
        #expect(rig.fake.calls == 1)
        await rig.tick(after: 0.6)          // 4.6
        #expect(rig.fake.calls == 2)
    }

    @Test("不在主執行緒；同時只有一輪，進行中打開完了補跑一次")
    func oneAtATimeOffMain() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.clock.advance(1_000)
        rig.monitor.poll()
        rig.monitor.setWatched(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.fake.calls == 1)
        rig.fake.release()
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 2)
        #expect(rig.fake.log.value.peak == 1)
        #expect(rig.fake.log.value.onMain == false)
    }

    @Test("stop() 之後晚回來的結果不收，也不再跑")
    func stopDropsLateResult() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.monitor.setWatched(true)
        rig.monitor.stop()
        rig.fake.release()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.snapshot == nil)
        #expect(rig.changes.value.isEmpty)
        await rig.tick(after: 1_000)
        #expect(rig.fake.calls == 1)
    }

    @Test("stop() 清掉手上的快照")
    func stopForgets() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.monitor.stop()
        #expect(rig.monitor.snapshot == nil)
    }

    @Test("計時器真的會拍")
    func timerTicks() async throws {
        let rig = Rig(tick: 0.02)
        defer { rig.close() }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 && !rig.monitor.isRunning }
        rig.clock.advance(60)
        try await monitorWait(20) { rig.fake.calls == 2 }
        #expect(rig.fake.calls == 2)
    }

    @Test("sessions：現況蓋掉同一個 session 的歷史，只在一邊的都留著，新的在前")
    func merged() {
        let snapshot = BoardSnapshot(
            live: [Self.session(Self.a, at: 30), Self.session(Self.c, at: 5)],
            history: [Self.session(Self.b, at: 20), Self.session(Self.a, at: 10)],
            updatedAt: at(0))
        #expect(snapshot.sessions == [Self.session(Self.a, at: 30), Self.session(Self.b, at: 20),
                                      Self.session(Self.c, at: 5)])
        let gone = BoardSnapshot(live: nil, history: [Self.session(Self.b, at: 20)], updatedAt: at(0))
        #expect(gone.sessions == [Self.session(Self.b, at: 20)])
    }

    /// 預設的讀取函式（真的 `BoardHistory.sync`），`home` 是暫存資料夾。
    /// 預設的讀取函式：快取跟著監看器活，`stop()` 丟掉。
    @Test("沒變的紀錄檔不重讀、清理一天一次；stop() 之後從頭讀、重新清理")
    func keepsACacheUntilStopped() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let history = BoardHistory(home: home).directory
        try fm.createDirectory(at: history, withIntermediateDirectories: true)
        func write(_ id: String, at atMs: Int) throws -> URL {
            let url = history.appendingPathComponent("\(id).json")
            try #"{"v":1,"sessionId":"\#(id)","at":\#(atMs),"tickets":[]}"#
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let clock = MonitorClock()
        // 假時鐘起點離 epoch 不到 180 天，往後推才有「過期」可言。
        clock.advance(400 * 86_400)
        let nowMs = Int(clock.now.timeIntervalSince1970 * 1000)
        let kept = try write(Self.a, at: nowMs)
        let monitor = BoardMonitor(home: home, tick: 600, now: { clock.now })
        defer { monitor.stop() }
        monitor.setWatched(true, history: true)
        func round() async {
            clock.advance(60)
            monitor.poll()
            await monitor.waitUntilIdle()
        }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.history?.map(\.sessionId) == [Self.a])

        // 打不開但 stat 沒變：有快取就照舊看得到。
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: kept.path)
        let ancient = try write(Self.b, at: 1)
        await round()
        #expect(monitor.snapshot?.history?.map(\.sessionId) == [Self.a, Self.b])
        #expect(fm.fileExists(atPath: ancient.path))

        // 清理要有一份讀得到的新紀錄才動手。
        _ = try write(Self.c, at: nowMs)
        monitor.stop()
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.history?.map(\.sessionId) == [Self.c])
        #expect(!fm.fileExists(atPath: ancient.path))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
    }

    /// 暫存家目錄裡的一份紀錄與一份看板檔。
    private struct Disk {
        let home: URL
        let history: URL
        let clock = MonitorClock()

        init() throws {
            home = try monitorHome()
            history = BoardHistory(home: home).directory
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            // 假時鐘起點離 epoch 不到 180 天，往後推才有「過期」可言。
            clock.advance(400 * 86_400)
        }

        var nowMs: Int { Int(clock.now.timeIntervalSince1970 * 1000) }

        @discardableResult
        func record(_ id: String, at atMs: Int? = nil) throws -> URL {
            let url = history.appendingPathComponent("\(id).json")
            try #"{"v":1,"sessionId":"\#(id)","at":\#(atMs ?? nowMs),"tickets":[]}"#
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        /// 看板上一張做完的工單。
        func board(_ id: String) throws {
            let dir = home.appendingPathComponent(BoardShareReader.relativeDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try #"""
            {"v":1,"sessionId":"\#(id)","at":\#(nowMs),"tickets":[{"id":"t","description":"範例工單",
            "type":"general-purpose","status":"completed","wroteFiles":false,"startTime":1}]}
            """#.write(to: dir.appendingPathComponent("\(id).json"), atomically: true,
                      encoding: .utf8)
        }

        @MainActor
        func monitor() -> BoardMonitor {
            let clock = clock
            return BoardMonitor(home: home, tick: 600, now: { clock.now })
        }

        @MainActor
        func round(_ monitor: BoardMonitor) async {
            clock.advance(60)
            monitor.poll()
            await monitor.waitUntilIdle()
        }

        func remove() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: history.path)
            try? FileManager.default.removeItem(at: home)
        }
    }

    @Test("沒人看工單頁：看板照讀、照存，整份紀錄不載入")
    func unwatchedKeepsNoHistory() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        try disk.record(Self.a)
        try disk.board(Self.b)
        let monitor = disk.monitor()
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        // 面板在看也一樣。
        monitor.setWatched(true)
        await monitor.waitUntilIdle()
        await disk.round(monitor)
        #expect(monitor.snapshot != nil)
        #expect(monitor.snapshot?.history == nil)
        #expect(monitor.snapshot?.live?.map(\.sessionId) == [Self.b])
        #expect(monitor.historyLoads == 0)
        #expect(monitor.cachedFileCount == 0)
        #expect(FileManager.default.fileExists(
            atPath: disk.history.appendingPathComponent("\(Self.b).json").path), "保存照做")
    }

    @Test("打開工單頁立刻載入（面板已經在看也是）；關掉當下丟掉快照與快取")
    func historyFollowsThePage() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let kept = try disk.record(Self.a)
        let monitor = disk.monitor()
        defer { monitor.stop() }
        monitor.setWatched(true)
        monitor.start()
        await monitor.waitUntilIdle()

        monitor.setWatched(true, history: true)
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.history?.map(\.sessionId) == [Self.a])
        #expect(monitor.cachedFileCount == 1)

        monitor.setWatched(true, history: false)
        #expect(monitor.snapshot != nil)
        #expect(monitor.snapshot?.history == nil)
        #expect(monitor.cachedFileCount == 0)

        // 快取真的丟了：打不開的檔不會從記憶體裡冒出來。
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: kept.path)
        monitor.setWatched(true, history: true)
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.history == [])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
    }

    @Test("丟掉紀錄不忘記清理過：一天內不再整份讀")
    func droppingKeepsThePruneTime() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        try disk.record(Self.a)
        let monitor = disk.monitor()
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        monitor.setWatched(true, history: true)
        await monitor.waitUntilIdle()
        monitor.setWatched(false)
        let ancient = try disk.record(Self.b, at: 1)
        await disk.round(monitor)
        #expect(FileManager.default.fileExists(atPath: ancient.path))
    }

    @Test("讀到一半才要紀錄：收完再跑一次帶紀錄的")
    func askedForHistoryMidRound() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.setWatched(true)
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.monitor.setWatched(true, history: true)
        rig.fake.release()
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 2)
        #expect(rig.changes.value.map { $0.history != nil } == [false, true])
    }

    @Test("讀到一半就不看了：晚回來的那一份不帶紀錄、快取也丟掉")
    func stoppedWantingHistoryMidRound() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.setWatched(true, history: true)
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.monitor.setWatched(false)
        rig.fake.release()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.snapshot != nil)
        #expect(rig.monitor.snapshot?.history == nil)
    }

    @Test("紀錄存不進去：快照帶著是哪幾個")
    func failedSavesReachTheSnapshot() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        try disk.board(Self.a)
        try FileManager.default.setAttributes([.posixPermissions: 0o500],
                                              ofItemAtPath: disk.history.path)
        let monitor = disk.monitor()
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.failedIds == [Self.a])
        try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                              ofItemAtPath: disk.history.path)
        await disk.round(monitor)
        #expect(monitor.snapshot?.failedIds == [])
    }

    @Test("看板沒裝跟沒有工單分得開；看板清掉的檔，歷史還在")
    func realSync() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let clock = MonitorClock()
        let monitor = BoardMonitor(home: home, tick: 600, now: { clock.now })
        defer { monitor.stop() }
        monitor.setWatched(true, history: true)
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot != nil)
        #expect(monitor.snapshot?.live == nil)
        #expect(monitor.snapshot?.history == [])

        let board = home.appendingPathComponent(BoardShareReader.relativeDirectory)
        try fm.createDirectory(at: board, withIntermediateDirectories: true)
        clock.advance(60)
        monitor.poll()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.live == [])

        let file = board.appendingPathComponent("\(Self.a).json")
        let atMs = Int(clock.now.timeIntervalSince1970 * 1000)
        try #"{"v":1,"sessionId":"\#(Self.a)","at":\#(atMs),"tickets":[]}"#
            .write(to: file, atomically: true, encoding: .utf8)
        clock.advance(60)
        monitor.poll()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.live?.map(\.sessionId) == [Self.a])
        #expect(monitor.snapshot?.history?.map(\.sessionId) == [Self.a])

        try fm.removeItem(at: file)
        clock.advance(60)
        monitor.poll()
        await monitor.waitUntilIdle()
        #expect(monitor.snapshot?.live == [])
        #expect(monitor.snapshot?.sessions.map(\.sessionId) == [Self.a])
    }
}
