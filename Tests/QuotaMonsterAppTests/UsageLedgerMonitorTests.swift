import Foundation
import Testing
@testable import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 更新函式是替身、時鐘是假的、`home` 是暫存資料夾：不碰使用者的任何檔。
/// 計時器設 600 秒（除了專門測計時器的那一則），拍子由測試自己叫 `poll()`。
@Suite("UsageLedgerMonitor —— 節奏、狀態、取消與接線")
@MainActor
struct UsageLedgerMonitorTests {

    /// 一次更新要回什麼。
    private enum Step: Sendable {
        case ledger(records: Int, projectsMissing: Bool)
        case fail(TokenStoreError)
        /// 有檔案或資料夾讀不到的一輪。
        case partial(files: Int, folders: Int)
        /// 帳本裡有讀不懂的行的一輪。
        case damaged
    }

    /// 更新函式的替身：記下叫了幾次、同時最多幾個、在哪裡跑。`hold` 時卡住直到放行或被取消。
    private final class Fake: Sendable {
        struct Log: Sendable {
            var calls = 0
            var running = 0
            var peak = 0
            var cancelledSeen = 0
            var onMain = false
            var priorities: [TaskPriority] = []
        }
        let log = Locked(Log())
        let held = Locked(false)
        let ignoresCancel = Locked(false)
        let steps = Locked([Step]())

        var calls: Int { log.value.calls }

        func update() -> UsageLedgerMonitor<Int>.Update {
            return { _, _ in
                let main = pthread_main_np() != 0
                let priority = Task.currentPriority
                self.log.mutate {
                    $0.calls += 1
                    $0.running += 1
                    $0.peak = max($0.peak, $0.running)
                    $0.onMain = $0.onMain || main
                    $0.priorities.append(priority)
                }
                defer { self.log.mutate { $0.running -= 1 } }
                let deadline = Date().addingTimeInterval(90)
                var sawCancel = false
                while self.held.value && Date() < deadline {
                    if Task.isCancelled && !sawCancel {
                        sawCancel = true
                        self.log.mutate { $0.cancelledSeen += 1 }
                        if !self.ignoresCancel.value { break }
                    }
                    // 取消之後 `Task.sleep` 立刻丟錯，照樣要等。
                    if Task.isCancelled { usleep(2000) } else { try? await Task.sleep(for: .milliseconds(5)) }
                }
                let step = self.steps.mutate { $0.isEmpty ? nil : $0.removeFirst() }
                    ?? .ledger(records: 1, projectsMissing: false)
                switch step {
                case .fail(let error):
                    throw error
                case .partial(let files, let folders):
                    var stats = TokenUpdateStats()
                    stats.filesUnreadable = files
                    stats.foldersUnreadable = folders
                    return (TokenLedger(), stats)
                case .damaged:
                    var stats = TokenUpdateStats()
                    stats.badLines = 1
                    return (TokenLedger(), stats)
                case .ledger(let count, let missing):
                    var ledger = TokenLedger()
                    for i in 0..<count {
                        ledger.add(TokenRecord(messageID: "msg_\(i)", requestID: "req_\(i)",
                                               timestampMillis: 1_000, cwd: "/tmp/demo/alpha",
                                               model: "claude-demo", isSubagent: false,
                                               counts: TokenCounts(output: 1)))
                    }
                    var stats = TokenUpdateStats()
                    stats.projectsMissing = missing
                    return (ledger, stats)
                }
            }
        }
    }

    private struct Rig {
        let home: URL
        let clock = MonitorClock()
        let fake = Fake()
        let builds = Locked(0)
        let changes: Locked<[UsageLedgerState<Int>]> = Locked([])
        let monitor: UsageLedgerMonitor<Int>

        @MainActor
        init(tick: TimeInterval = 600,
             fingerprint: (@Sendable (URL) -> Int?)? = nil) throws {
            home = try monitorHome()
            let clock = self.clock, builds = self.builds, changes = self.changes
            let build: @Sendable (TokenLedger, ProjectGrouping) -> Int = { ledger, _ in
                builds.mutate { $0 += 1 }
                return ledger.count
            }
            if let fingerprint {
                monitor = UsageLedgerMonitor<Int>(
                    home: home, tick: tick, now: { clock.now }, update: fake.update(),
                    fingerprint: fingerprint, build: build)
            } else {
                monitor = UsageLedgerMonitor<Int>(
                    home: home, tick: tick, now: { clock.now }, update: fake.update(), build: build)
            }
            monitor.onChange = { state in changes.mutate { $0.append(state) } }
        }

        @MainActor
        func close() {
            monitor.stop()
            fake.held.mutate { $0 = false }
            try? FileManager.default.removeItem(at: home)
        }

        /// 往前撥、拍一次、等它做完。
        @MainActor
        func tick(after seconds: TimeInterval) async {
            clock.advance(seconds)
            monitor.poll()
            await monitor.waitUntilIdle()
        }
    }

    private typealias State = UsageLedgerState<Int>
    private func at(_ s: TimeInterval) -> Date { MonitorClock.start.addingTimeInterval(s) }

    private func describe(_ state: State) -> String {
        let time = state.updatedAt.map { "\(Int($0.timeIntervalSince(MonitorClock.start)))" } ?? "-"
        switch state {
        case .preparing: return "preparing"
        case .ready(let v, _): return "ready \(v) @\(time)"
        case .stale(let v, _, let why): return "stale \(v) @\(time) \(why)"
        case .unavailable(let why): return "unavailable \(why)"
        }
    }

    // MARK: - 節奏

    @Test("start() 就跑第一輪；做完之前是 preparing，做完帶開始的時刻")
    func firstRound() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        #expect(describe(rig.monitor.state) == "preparing")
        rig.clock.advance(30)           // 掃了 30 秒
        rig.fake.held.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        // 時刻是「開始讀」的那一刻：之後寫進去的紀錄不保證有算到。
        #expect(describe(rig.monitor.state) == "ready 1 @0")
        #expect(rig.changes.value.map(describe) == ["ready 1 @0"])
    }

    @Test("沒 start() 不跑；stop() 之後的拍子與開視窗都不跑")
    func onlyBetweenStartAndStop() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.poll()
        rig.monitor.setWatched(true)
        #expect(!rig.monitor.isRunning)
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 1)
        rig.monitor.stop()
        rig.monitor.setWatched(false)
        rig.clock.advance(10_000)
        rig.monitor.poll()
        rig.monitor.setWatched(true)
        #expect(!rig.monitor.isRunning)
        #expect(rig.fake.calls == 1)
    }

    @Test("沒人看 15 分鐘一輪，有人看 60 秒一輪")
    func cadence() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 899)
        #expect(rig.fake.calls == 1)
        await rig.tick(after: 1)                // 900
        #expect(rig.fake.calls == 2)

        rig.clock.advance(20)
        rig.monitor.setWatched(true)            // 打開：立刻
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 3)
        await rig.tick(after: 59)
        #expect(rig.fake.calls == 3)
        await rig.tick(after: 1)                // 60
        #expect(rig.fake.calls == 4)

        rig.monitor.setWatched(false)
        await rig.tick(after: 60)
        #expect(rig.fake.calls == 4)
    }

    @Test("打開時離上次不到 15 秒不重跑；一直開著再設一次也不重跑")
    func openingGap() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.clock.advance(14)
        rig.monitor.setWatched(true)
        #expect(!rig.monitor.isRunning)
        #expect(rig.fake.calls == 1)
        rig.monitor.setWatched(false)
        rig.clock.advance(1)                    // 15
        rig.monitor.setWatched(true)
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 2)
        rig.clock.advance(30)
        rig.monitor.setWatched(true)            // 本來就開著
        #expect(!rig.monitor.isRunning)
        #expect(rig.fake.calls == 2)
    }

    @Test("同時只有一輪：進行中的拍子不排隊，進行中打開視窗完了補跑一次")
    func oneAtATime() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        for _ in 0..<3 {
            rig.clock.advance(1_000)
            rig.monitor.poll()
        }
        rig.monitor.setWatched(true)
        rig.monitor.setWatched(false)
        rig.monitor.setWatched(true)            // 要兩次也只補一次
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.fake.calls == 1)
        rig.fake.held.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 2)
        #expect(rig.fake.log.value.peak == 1)
        #expect(rig.changes.value.count == 2)
    }

    @Test("睡很久醒來只跑一輪；時鐘往回撥不會就此停擺")
    func wakingDoesNotBurst() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.clock.advance(8 * 3_600)
        for _ in 0..<5 {
            rig.monitor.poll()
            await rig.monitor.waitUntilIdle()
        }
        #expect(rig.fake.calls == 2)
        await rig.tick(after: -3_600)
        #expect(rig.fake.calls == 3)
    }

    @Test("計時器真的會拍")
    func timerTicks() async throws {
        let rig = try Rig(tick: 0.02)
        defer { rig.close() }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 && !rig.monitor.isRunning }
        rig.clock.advance(900)
        try await monitorWait(20) { rig.fake.calls == 2 }
        #expect(rig.fake.calls == 2)
    }

    // MARK: - 狀態

    @Test("忙碌不算失敗：第一次仍是 preparing、有結果的保持原樣，下一輪再試")
    func busyIsNotAFailure() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.fail(.busy), .ledger(records: 2, projectsMissing: false), .fail(.busy)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "preparing")
        #expect(rig.changes.value.isEmpty)
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "ready 2 @900")
        await rig.tick(after: 900)
        #expect(rig.fake.calls == 3)
        #expect(describe(rig.monitor.state) == "ready 2 @900")
        #expect(rig.changes.value.count == 1)
    }

    @Test("失敗時留著舊結果與它的時刻；之後成功就回到 ready")
    func failureKeepsTheOldResult() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.ledger(records: 2, projectsMissing: false), .fail(.io("x")),
                                      .fail(.forbiddenLocation)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "stale 2 @0 io")
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "stale 2 @0 forbiddenLocation")
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "ready 1 @2700")
        #expect(rig.changes.value.count == 4)
    }

    @Test("從沒成功過：帶原因的分類，不給數字")
    func neverSucceeded() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.fail(.forbiddenLocation), .fail(.io("x"))] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "unavailable forbiddenLocation")
        #expect(rig.monitor.state.value == nil)
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "unavailable io")
    }

    @Test("紀錄資料夾不在、帳本也是空的：不是用了 0")
    func projectsMissingWithoutHistory() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.ledger(records: 0, projectsMissing: true)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "unavailable projectsMissing")
        #expect(rig.builds.value == 0)
    }

    @Test("紀錄資料夾不在、帳本還有歷史：給歷史，但標明沒更新到")
    func projectsMissingWithHistory() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.ledger(records: 3, projectsMissing: true),
                                      .ledger(records: 2, projectsMissing: false),
                                      .ledger(records: 4, projectsMissing: true),
                                      .ledger(records: 0, projectsMissing: true)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "stale 3 @- projectsMissing")
        await rig.tick(after: 900)
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "stale 4 @900 projectsMissing")
        // 連帳本都空了（被刪）：留著手上那一份。
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "stale 4 @900 projectsMissing")
    }

    // MARK: - 取消

    @Test("stop() 取消在途的那一輪；不組結果、不通知、回到 preparing")
    func stopCancels() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.fake.held.mutate { $0 = true }
        rig.clock.advance(900)
        rig.monitor.poll()
        try await monitorWait { rig.fake.calls == 2 }
        rig.monitor.stop()
        #expect(describe(rig.monitor.state) == "preparing")
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.log.value.cancelledSeen == 1)
        #expect(rig.builds.value == 1)
        #expect(rig.changes.value.count == 1)
        #expect(describe(rig.monitor.state) == "preparing")
    }

    /// 取消擋得掉的是還沒組好的結果；丟錯的那條路只靠「這是舊的那一輪」擋。
    @Test("stop() 之後才回來的失敗不收")
    func lateFailureIsDropped() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.fake.ignoresCancel.mutate { $0 = true }
        rig.fake.steps.mutate { $0 = [.fail(.io("x"))] }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.monitor.stop()
        rig.fake.held.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "preparing")
        #expect(rig.changes.value.isEmpty)
    }

    @Test("停掉馬上再開：舊的那輪沒收完不開第二輪，它的結果不收")
    func restartWaitsForTheOldRound() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.held.mutate { $0 = true }
        rig.fake.ignoresCancel.mutate { $0 = true }
        rig.fake.steps.mutate { $0 = [.ledger(records: 7, projectsMissing: false),
                                      .ledger(records: 2, projectsMissing: false)] }
        rig.monitor.start()
        try await monitorWait { rig.fake.calls == 1 }
        rig.monitor.stop()
        rig.monitor.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.fake.calls == 1)
        rig.fake.held.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(rig.changes.value.isEmpty)
        rig.monitor.poll()                      // 下一拍，不必等 15 分鐘
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "ready 2 @0")
        #expect(rig.fake.log.value.peak == 1)
    }

    // MARK: - 在哪裡跑

    @Test("整輪不在主執行緒，優先權 utility 或更低")
    func runsInTheBackground() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = Fake()
        let onMain = Locked<[String: Bool]>([:])
        let touched: @Sendable (String) -> Void = { step in
            let main = pthread_main_np() != 0
            onMain.mutate { $0[step] = main }
        }
        let monitor = UsageLedgerMonitor<Int>(
            home: home, tick: 600, update: fake.update(),
            fileSystem: ProjectFileSystem(entry: { _ in touched("grouping"); return nil },
                                          text: { _ in nil }),
            build: { _, _ in touched("build"); return 0 })
        defer { monitor.stop() }
        monitor.start()
        // 這一則不用 `waitUntilIdle`：主執行緒等它會把它的優先權提上來。
        try await monitorWait { monitor.state.value != nil }
        #expect(fake.log.value.onMain == false)
        #expect(onMain.value == ["grouping": false, "build": false])
        #expect(fake.log.value.priorities.allSatisfy { $0 <= .utility })
    }

    // MARK: - 不完整與太舊

    @Test("有讀不到的東西：數字照給、時刻是這一輪的，標明少了幾個；下一輪讀齊就回到 ready")
    func partialRoundIsMarked() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.partial(files: 2, folders: 1)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.state.value == 0)
        #expect(rig.monitor.state.updatedAt == at(0))
        #expect(rig.monitor.state.failure == .incomplete(files: 2, folders: 1, ledgerSetAside: false))
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "ready 1 @900")
    }

    @Test("帳本另存過：之後的每一輪（含沒變、失敗、停掉再開）都還註明")
    func setAsideSticks() async throws {
        let mark = Locked(1)
        let rig = try Rig(fingerprint: { _ in mark.value })
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.damaged, .ledger(records: 2, projectsMissing: false),
                                      .fail(.io("x")), .ledger(records: 2, projectsMissing: true)] }
        let noted = UsageLedgerFailure.incomplete(files: 0, folders: 0, ledgerSetAside: true)
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.state.failure == noted)
        mark.mutate { $0 = 2 }
        await rig.tick(after: 900)          // 完整的一輪
        #expect(rig.monitor.state.failure == noted)
        #expect(rig.monitor.state.value == 2)
        await rig.tick(after: 900)          // 指紋沒變
        #expect(rig.fake.calls == 2)
        #expect(rig.monitor.state.failure == noted)
        #expect(rig.monitor.state.updatedAt == at(1_800))
        mark.mutate { $0 = 3 }
        await rig.tick(after: 900)
        #expect(rig.monitor.state.failure == .afterSetAside(.io))
        mark.mutate { $0 = 4 }
        await rig.tick(after: 900)
        #expect(rig.monitor.state.failure == .afterSetAside(.projectsMissing))
        rig.monitor.stop()
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.monitor.state.failure == noted)
    }

    @Test("ready 超過 30 分鐘沒更新（那一輪卡住）就改成舊的；剛好 30 分鐘還不算；收完就恢復")
    func stuckRoundGoesStale() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.fake.held.mutate { $0 = true }
        rig.clock.advance(1_800)
        rig.monitor.poll()                   // 開一輪，卡住
        try await monitorWait { rig.fake.calls == 2 }
        #expect(describe(rig.monitor.state) == "ready 1 @0")
        rig.clock.advance(1)
        rig.monitor.poll()
        #expect(describe(rig.monitor.state) == "stale 1 @0 overdue")
        #expect(rig.changes.value.map(describe) == ["ready 1 @0", "stale 1 @0 overdue"])
        rig.monitor.poll()                   // 不重複通知
        #expect(rig.changes.value.count == 2)
        rig.fake.held.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "ready 1 @1800")
    }

    @Test("鎖一直被別人拿著也一樣：超過 30 分鐘就改成舊的")
    func busyForTooLong() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.ledger(records: 1, projectsMissing: false),
                                      .fail(.busy), .fail(.busy)] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "ready 1 @0")
        await rig.tick(after: 901)
        #expect(describe(rig.monitor.state) == "stale 1 @0 overdue")
    }

    @Test("打開視窗的那一刻就判斷新舊，不等下一拍")
    func openingChecksAge() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.fake.held.mutate { $0 = true }
        rig.clock.advance(1_801)
        rig.monitor.setWatched(true)
        #expect(describe(rig.monitor.state) == "stale 1 @0 overdue")
    }

    @Test("沒算全的結果放太久也算舊；帳本另存過的註記還在")
    func incompleteAlsoAges() async throws {
        for (step, expected) in [(Step.partial(files: 1, folders: 0), UsageLedgerFailure.overdue),
                                 (Step.damaged, .afterSetAside(.overdue))] {
            let rig = try Rig()
            defer { rig.close() }
            rig.fake.steps.mutate { $0 = [step, .fail(.busy)] }
            rig.monitor.start()
            await rig.monitor.waitUntilIdle()
            await rig.tick(after: 1_801)
            #expect(rig.monitor.state.failure == expected)
            #expect(rig.monitor.state.updatedAt == at(0))
        }
    }

    // MARK: - 接線

    @Test("計時器掛在 common 模式：選單追蹤時也要走")
    func timerRunsInCommonModes() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.monitor.start()
        let timer = try #require(rig.monitor.timer)
        #expect(CFRunLoopContainsTimer(CFRunLoopGetMain(), timer as CFRunLoopTimer, .commonModes))
    }

    @Test("只用帳本重做的那一輪也在背景優先權")
    func rebuildRunsInTheBackground() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = Fake()
        let priorities = Locked([TaskPriority]())
        let monitor = UsageLedgerMonitor<Int>(
            home: home, tick: 600, update: fake.update(),
            load: { _, _ in
                priorities.mutate { $0.append(Task.currentPriority) }
                return TokenLedger()
            },
            build: { _, _ in 0 })
        defer { monitor.stop() }
        monitor.start()
        try await monitorWait { monitor.state.value != nil && !monitor.isRunning }
        monitor.rebuild()
        try await monitorWait { priorities.value.count == 1 && !monitor.isRunning }
        #expect(priorities.value.count == 1)
        #expect(priorities.value.allSatisfy { $0 <= .utility })
    }

    // MARK: - 紀錄檔沒變就不載帳本

    private nonisolated static func line(_ n: Int) -> String {
        #"{"type":"assistant","timestamp":"2020-01-02T03:04:05Z","requestId":"req_\#(n)","#
            + #""cwd":"/tmp/demo/alpha","message":{"id":"msg_\#(n)","model":"claude-demo","#
            + #""usage":{"output_tokens":5}}}"# + "\n"
    }

    private nonisolated static func append(_ text: String, to url: URL) {
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    /// 真的更新函式外面包一層計數；`during` 在讀完之後、回傳之前做事。
    private func counting(_ calls: Locked<Int>, during: @escaping @Sendable () -> Void = {})
        -> UsageLedgerMonitor<Int>.Update {
        { projects, store in
            let done = try await TokenUsageUpdater.update(projects: projects, store: store)
            calls.mutate { $0 += 1 }
            during()
            return (done.ledger, done.stats)
        }
    }

    private func logs(in home: URL) throws -> URL {
        let logs = home.appendingPathComponent(".claude/projects/demo")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs
    }

    @Test("紀錄檔沒變：不叫更新、不重組，時刻照樣往前；長大、多一個、少一個都重跑")
    func skipsWhenNothingChanged() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = try logs(in: home)
        let a = logs.appendingPathComponent("a.jsonl")
        let b = logs.appendingPathComponent("b.jsonl")
        Self.append(Self.line(1), to: a)
        let calls = Locked(0), builds = Locked(0), changes = Locked(0)
        let clock = MonitorClock()
        let monitor = UsageLedgerMonitor<Int>(
            home: home, tick: 600, now: { clock.now }, update: counting(calls),
            build: { ledger, _ in
                builds.mutate { $0 += 1 }
                return ledger.count
            })
        monitor.onChange = { _ in changes.mutate { $0 += 1 } }
        defer { monitor.stop() }
        func round() async {
            clock.advance(900)
            monitor.poll()
            await monitor.waitUntilIdle()
        }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(describe(monitor.state) == "ready 1 @0")

        await round()
        #expect(calls.value == 1)
        #expect(builds.value == 1)
        #expect(changes.value == 2)
        #expect(describe(monitor.state) == "ready 1 @900")

        Self.append(Self.line(2), to: a)
        await round()
        #expect(describe(monitor.state) == "ready 2 @1800")
        Self.append(Self.line(3), to: b)
        await round()
        #expect(describe(monitor.state) == "ready 3 @2700")
        try FileManager.default.removeItem(at: b)
        await round()
        #expect(calls.value == 4)
        await round()
        #expect(calls.value == 4)
    }

    @Test("讀的途中又寫進去的，下一輪讀得到")
    func writesDuringARoundAreNotLost() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let a = try logs(in: home).appendingPathComponent("a.jsonl")
        Self.append(Self.line(1), to: a)
        let calls = Locked(0)
        let clock = MonitorClock()
        let monitor = UsageLedgerMonitor<Int>(
            home: home, tick: 600, now: { clock.now },
            update: counting(calls, during: { if calls.value == 1 { Self.append(Self.line(2), to: a) } }),
            build: { ledger, _ in ledger.count })
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.state.value == 1)
        clock.advance(900)
        monitor.poll()
        await monitor.waitUntilIdle()
        #expect(monitor.state.value == 2)
    }

    @Test("沒讀完整、掃不到、失敗的那一輪不算數：指紋一樣也要再跑",
          arguments: [0, 1, 2, 3, 4])
    func incompleteRoundsAreNotSettled(kind: Int) async throws {
        let steps: [Step] = [.partial(files: 1, folders: 0), .partial(files: 0, folders: 1),
                             .ledger(records: 2, projectsMissing: true),
                             .fail(.io("x")), .fail(.busy)]
        let rig = try Rig(fingerprint: { _ in 7 })
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [steps[kind]] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        await rig.tick(after: 900)
        #expect(rig.fake.calls == 2)
        await rig.tick(after: 900)
        #expect(rig.fake.calls == 2)        // 第二輪是完整的，之後才可以省
    }

    @Test("失敗之後，就算指紋回到上次成功的樣子也要再跑")
    func failureForgetsTheMark() async throws {
        let mark = Locked(1)
        let rig = try Rig(fingerprint: { _ in mark.value })
        defer { rig.close() }
        rig.fake.steps.mutate { $0 = [.ledger(records: 2, projectsMissing: false), .fail(.io("x"))] }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        mark.mutate { $0 = 2 }
        await rig.tick(after: 900)
        mark.mutate { $0 = 1 }
        await rig.tick(after: 900)
        #expect(rig.fake.calls == 3)
        #expect(rig.monitor.state.failure == nil)
    }

    @Test("stop() 之後手上沒有結果了，再開一定重跑")
    func stopForgetsTheMark() async throws {
        let rig = try Rig(fingerprint: { _ in 7 })
        defer { rig.close() }
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        rig.monitor.stop()
        rig.monitor.start()
        await rig.monitor.waitUntilIdle()
        #expect(rig.fake.calls == 2)
        #expect(rig.monitor.state.value == 1)
    }

    @Test("指紋：時區算在內；紀錄資料夾不在或有列不出的資料夾就不下結論")
    func fingerprint() throws {
        let home = try monitorHome()
        let logs = try logs(in: home)
        let fm = FileManager.default
        let root = home.appendingPathComponent(".claude/projects")
        let locked = logs.appendingPathComponent("locked")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? fm.removeItem(at: home)
        }
        #expect(LogFingerprint.of(home.appendingPathComponent("nope"), zone: "A") == nil)
        Self.append(Self.line(1), to: logs.appendingPathComponent("a.jsonl"))
        let mark = try #require(LogFingerprint.of(root, zone: "A"))
        #expect(LogFingerprint.of(root, zone: "A") == mark)
        #expect(LogFingerprint.of(root, zone: "B") != mark)
        // 不是紀錄檔的不算。
        Self.append("x", to: logs.appendingPathComponent("note.txt"))
        #expect(LogFingerprint.of(root, zone: "A") == mark)
        // 一樣大、但換了一個檔。
        let a = logs.appendingPathComponent("a.jsonl")
        try Data(contentsOf: a).write(to: a, options: .atomic)
        #expect(LogFingerprint.of(root, zone: "A") != mark)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(LogFingerprint.of(root, zone: "A") == nil)
    }

    // MARK: - 真的接線

    /// 用預設的更新函式（真的 `TokenUsageUpdater`）與真的 `ProjectMemory`。
    @Test("歸類走 ProjectMemory：repo 刪掉之後還認得；更新函式讀的是 home 底下的紀錄")
    func remembersProjects() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let repo = home.appendingPathComponent("demo/alpha")
        let cwd = repo.appendingPathComponent("sub").path
        try fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        let logs = home.appendingPathComponent(".claude/projects/demo")
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        let line = #"{"type":"assistant","timestamp":"2020-01-02T03:04:05Z","requestId":"req_a","#
            + #""cwd":"\#(cwd)","message":{"id":"msg_a","model":"claude-demo","usage":{"output_tokens":5}}}"#
        try (line + "\n").write(to: logs.appendingPathComponent("a.jsonl"),
                                atomically: true, encoding: .utf8)

        let clock = MonitorClock()
        let monitor = UsageLedgerMonitor<[String]>(
            home: home, tick: 600, now: { clock.now },
            build: { ledger, grouping in
                ledger.records().map { "\($0.counts.output) \(grouping.id(of: $0.cwd ?? ""))" }
            })
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.state.value == ["5 \(repo.path)"])
        #expect(fm.fileExists(atPath: TokenUsageUpdater.defaultStore(home: home)
            .appendingPathComponent("ledger.tsv").path))

        try fm.removeItem(at: repo)
        // 紀錄檔要有變化，下一輪才會真的重新歸類。
        Self.append(line.replacingOccurrences(of: "_a\"", with: "_b\"") + "\n",
                    to: logs.appendingPathComponent("a.jsonl"))
        clock.advance(900)
        monitor.poll()
        await monitor.waitUntilIdle()
        #expect(monitor.state.value == ["5 \(repo.path)", "5 \(repo.path)"])
    }

    // MARK: - 設定換了：只用存好的帳本重做

    /// `offset` 是「外面的設定」：build 的結果跟著它走。`scans` 是掃紀錄檔的次數，`loads` 是只讀帳本的次數。
    private final class Rebuild {
        let home: URL
        let clock = MonitorClock()
        let offset = Locked(0)
        let scans = Locked(0)
        let loads = Locked(0)
        let scanHeld = Locked(false)
        let loadHeld = Locked(false)
        let scanFails = Locked(false)
        let loadFails = Locked(false)
        let changes: Locked<[UsageLedgerState<Int>]> = Locked([])
        /// 最近一次 build 在不在主執行緒。
        let builtOnMain = Locked(false)
        let monitor: UsageLedgerMonitor<Int>

        @MainActor
        init(fingerprint: Int? = nil) throws {
            home = try monitorHome()
            let clock = clock, offset = offset, scans = scans, loads = loads
            let scanHeld = scanHeld, loadHeld = loadHeld, scanFails = scanFails, loadFails = loadFails
            let builtOnMain = builtOnMain, changes = changes
            @Sendable func wait(_ held: Locked<Bool>) {
                let began = Date()
                // 機器忙時主執行緒會被別的測試佔住快一分鐘：太早自己放手，順序就反了。`close()` 會放開。
                while held.value, Date().timeIntervalSince(began) < 300 { usleep(2_000) }
            }
            @Sendable func ledger(_ records: Int) -> TokenLedger {
                var ledger = TokenLedger()
                for i in 0..<records {
                    ledger.add(TokenRecord(messageID: "msg_\(i)", requestID: "req_\(i)",
                                           timestampMillis: 1_000, cwd: "/tmp/demo/alpha",
                                           model: "claude-demo", isSubagent: false,
                                           counts: TokenCounts(output: 1)))
                }
                return ledger
            }
            monitor = UsageLedgerMonitor<Int>(
                home: home, tick: 600, now: { clock.now },
                update: { _, _ in
                    scans.mutate { $0 += 1 }
                    wait(scanHeld)
                    if scanFails.value { throw TokenStoreError.io("demo") }
                    return (ledger(1), TokenUpdateStats())
                },
                fingerprint: { _ in fingerprint },
                load: { _, _ in
                    loads.mutate { $0 += 1 }
                    wait(loadHeld)
                    if loadFails.value { throw TokenStoreError.busy }
                    return ledger(2)
                },
                build: { ledger, _ in
                    builtOnMain.mutate { $0 = pthread_main_np() != 0 }
                    return ledger.count + offset.value
                })
            monitor.onChange = { state in changes.mutate { $0.append(state) } }
        }

        @MainActor
        func close() {
            scanHeld.mutate { $0 = false }
            loadHeld.mutate { $0 = false }
            monitor.stop()
            try? FileManager.default.removeItem(at: home)
        }

        @MainActor
        func start() async {
            monitor.start()
            await monitor.waitUntilIdle()
        }

        @MainActor
        func tick(after seconds: TimeInterval) async {
            clock.advance(seconds)
            monitor.poll()
            await monitor.waitUntilIdle()
        }
    }

    @Test("rebuild：只讀帳本、不掃紀錄檔，資料的時刻不變，下一次掃描也不往後延")
    func rebuildOnlyLoads() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        await rig.start()
        #expect(describe(rig.monitor.state) == "ready 1 @0")
        rig.clock.advance(500)
        rig.offset.mutate { $0 = 100 }
        rig.monitor.rebuild()
        #expect(rig.monitor.isRunning)
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "ready 102 @0")
        #expect(rig.scans.value == 1 && rig.loads.value == 1)
        #expect(rig.changes.value.map(describe) == ["ready 1 @0", "ready 102 @0"])
        #expect(!rig.builtOnMain.value)
        // 上一次掃描是 900 秒前：照原本的時間到期。
        await rig.tick(after: 400)
        #expect(rig.scans.value == 2)
    }

    @Test("rebuild：舊結果（stale）重做之後還是 stale")
    func rebuildKeepsStale() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        await rig.start()
        rig.scanFails.mutate { $0 = true }
        await rig.tick(after: 900)
        #expect(describe(rig.monitor.state) == "stale 1 @0 io")
        rig.offset.mutate { $0 = 100 }
        rig.monitor.rebuild()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "stale 102 @0 io")
    }

    @Test("rebuild：沒有結果、也沒有輪次在跑時什麼都不做；沒 start 也不做")
    func rebuildWithoutAResult() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        rig.monitor.rebuild()
        #expect(!rig.monitor.isRunning)
        rig.scanFails.mutate { $0 = true }
        await rig.start()
        rig.monitor.rebuild()
        #expect(!rig.monitor.isRunning)
        #expect(rig.loads.value == 0)
    }

    @Test("rebuild：那一輪還在跑，等它收完再重做；途中有人要新的也照樣補掃")
    func rebuildWaitsForTheRound() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        rig.scanHeld.mutate { $0 = true }
        rig.monitor.start()
        try await monitorWait { rig.scans.value == 1 }
        rig.offset.mutate { $0 = 100 }
        rig.monitor.rebuild()
        rig.clock.advance(20)
        rig.monitor.setWatched(true)
        #expect(rig.loads.value == 0, "同時只有一輪")
        rig.scanHeld.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(rig.loads.value == 1 && rig.scans.value == 2)
        #expect(rig.changes.value.map(describe).prefix(2) == ["ready 101 @0", "ready 102 @0"])
        // 補掃的那一輪排在重做之後。
        #expect(describe(rig.monitor.state) == "ready 101 @20")
    }

    @Test("rebuild：重做途中又換一次，再做一次；拍子與開視窗不會插進來")
    func rebuildAgainWhileRebuilding() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        await rig.start()
        rig.loadHeld.mutate { $0 = true }
        rig.monitor.rebuild()
        try await monitorWait { rig.loads.value == 1 }
        rig.monitor.rebuild()
        rig.clock.advance(10_000)
        rig.monitor.poll()
        #expect(rig.scans.value == 1 && rig.loads.value == 1)
        rig.loadHeld.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(rig.loads.value == 2 && rig.scans.value == 1)
    }

    @Test("rebuild 讀不到帳本：手上的結果不動；下一輪整輪重跑，指紋沒變也不省")
    func failedRebuildForcesAScan() async throws {
        let rig = try Rebuild(fingerprint: 7)
        defer { rig.close() }
        await rig.start()
        // 對照：指紋沒變時那一輪不掃。
        await rig.tick(after: 900)
        #expect(rig.scans.value == 1)
        rig.offset.mutate { $0 = 100 }
        rig.loadFails.mutate { $0 = true }
        let before = rig.changes.value.count
        rig.monitor.rebuild()
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "ready 1 @900")
        #expect(rig.changes.value.count == before)
        await rig.tick(after: 900)
        #expect(rig.scans.value == 2)
        #expect(describe(rig.monitor.state) == "ready 101 @1800")
    }

    @Test("rebuild 途中 stop：結果不收，之後也不再做")
    func stopDropsTheRebuild() async throws {
        let rig = try Rebuild()
        defer { rig.close() }
        await rig.start()
        rig.loadHeld.mutate { $0 = true }
        rig.monitor.rebuild()
        try await monitorWait { rig.loads.value == 1 }
        rig.monitor.rebuild()
        rig.monitor.stop()
        rig.loadHeld.mutate { $0 = false }
        await rig.monitor.waitUntilIdle()
        #expect(describe(rig.monitor.state) == "preparing")
        #expect(rig.loads.value == 1)
        // 停掉之前排的重做，不可以留到下一次開始。
        await rig.start()
        #expect(rig.monitor.state.value != nil)
        #expect(rig.loads.value == 1)
    }

    @Test("指定的存檔位置被拒絕時分得出來")
    func forbiddenStore() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let monitor = UsageLedgerMonitor<Int>(
            home: home, store: home.appendingPathComponent(".claude/ledger"), tick: 600,
            build: { ledger, _ in ledger.count })
        defer { monitor.stop() }
        monitor.start()
        await monitor.waitUntilIdle()
        #expect(monitor.state.failure == .forbiddenLocation)
    }
}
