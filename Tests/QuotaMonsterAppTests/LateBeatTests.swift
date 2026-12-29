import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 計時器那一拍已經排進主執行緒，才 `stop()`：輪到它時什麼都不可以做。
/// 主執行緒忙的時候真的會這樣〔實測，GitHub 的機器：停掉之後又讀了一次 herdr〕。
///
/// 每一拍都先同步找執行檔，所以數「找了幾次」就知道有沒有做事。**不執行任何真的指令。**
@Suite("停掉之後才輪到的那一拍")
@MainActor
struct LateBeatTests {
    private nonisolated static let exe = URL(fileURLWithPath: "/nonexistent/cli")
    private nonisolated static let failed = HerdrRun(exitCode: nil, stdout: Data(), stderr: Data(),
                                         timedOut: false, launchFailed: true)

    private func check(_ found: Locked<Int>, start: () -> Void, stop: () -> Void, poll: () -> Void) {
        start()
        let running = found.value
        #expect(running >= 1)       // 對照：開著的時候會找
        stop()
        poll()
        #expect(found.value == running)
        start()                     // 再打開要照常
        #expect(found.value > running)
        stop()
    }

    @Test("herdr 遠端")
    func herdr() throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = Locked(0)
        let m = RemoteMonitor(home: home, find: { _ in found.mutate { $0 += 1 }; return Self.exe },
                              run: { _, _, _, _ in Self.failed })
        check(found, start: m.start, stop: m.stop, poll: m.poll)
    }

    @Test("本機的 Rex")
    func rex() throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = Locked(0)
        let m = RexMonitor(home: home, interval: 600,
                           find: { _ in found.mutate { $0 += 1 }; return Self.exe },
                           scan: { _, _, _ in .missed(.timedOut) })
        check(found, start: m.start, stop: m.stop, poll: m.poll)
    }

    @Test("Rex 主機")
    func rexHosts() throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = Locked(0)
        let m = RexHostsMonitor(home: home, tick: 600,
                                find: { _ in found.mutate { $0 += 1 }; return Self.exe },
                                run: { _, _, _, _, _ in Self.failed })
        check(found, start: m.start, stop: m.stop, poll: m.poll)
    }
}
