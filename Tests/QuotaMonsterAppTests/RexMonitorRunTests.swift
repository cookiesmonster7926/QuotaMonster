import Foundation
import Testing
import QuotaMonsterCore
@testable import QuotaMonsterApp

/// 執行子行程那一段。用系統的 `/bin/sleep`、`/usr/bin/env` 當替身，**不執行 rex**。
@Suite("RexMonitor —— 子行程的收掉、暫存檔與環境")
struct RexMonitorRunTests {

    private func home() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-rex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("超過時限就收掉，暫存資料夾刪掉；放在 rex/ 不放 herdr/")
    func timeoutKills() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let started = Date()
        let run = RexMonitor.runBlocking(URL(fileURLWithPath: "/bin/sleep"), ["600"], home: home,
                                         timeout: 0.5)
        #expect(run.timedOut)
        #expect(Date().timeIntervalSince(started) < 300)
        let root = RexMonitor.scratchRoot(home: home)
        #expect(root.lastPathComponent == "rex")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [])
    }

    @Test("stderr 預設丟掉；keepStderr 才收得到，暫存資料夾一樣刪掉")
    func stderrOnlyWhenAsked() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        for keep in [false, true] {
            let run = RexMonitor.runBlocking(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo oops >&2"],
                                             home: home, keepStderr: keep, timeout: 60)
            #expect(run.exitCode == 0)
            #expect(run.stderr.count == (keep ? 5 : 0))
        }
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: RexMonitor.scratchRoot(home: home).path) == [])
    }

    @Test("子行程拿不到任何 REX_*")
    func stripsRexEnvironment() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let run = RexMonitor.runBlocking(URL(fileURLWithPath: "/usr/bin/env"), [], home: home,
                                         environment: ["REX_SERVER": "x", "KEEP": "1"], timeout: 60)
        #expect(run.exitCode == 0)
        #expect(String(decoding: run.stdout, as: UTF8.self) == "KEEP=1\n")
    }
}
