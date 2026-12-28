import Darwin
import Foundation
import Testing
@testable import QuotaMonsterCore

/// app 隨時可能開子行程。子行程不可以帶著帳本的鎖活下去，不然之後每次更新都是 `.busy`。
@Suite("帳本的鎖")
struct TokenLedgerLockTests {

    private func sandbox() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("projects"),
                                                withIntermediateDirectories: true)
        return root
    }

    private func store(_ root: URL) throws -> TokenLedgerStore {
        try TokenLedgerStore(directory: root.appendingPathComponent("store"),
                             projects: root.appendingPathComponent("projects"))
    }

    @Test("鎖著的時候開了子行程，解鎖後別人拿得到")
    func aChildDoesNotKeepTheLock() throws {
        let root = try sandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try store(root)

        // 不用 `Process`：它自己會關掉多餘的描述子，測不到。
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { argv.forEach { free($0) } }
        try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, &argv, environ) == 0)
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }

        first.close()
        try store(root).close()
    }

    @Test("還沒解鎖時第二個拿不到")
    func theSecondOneIsBusy() throws {
        let root = try sandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try store(root)
        #expect(throws: TokenStoreError.busy) { try store(root).close() }
        first.close()
        try store(root).close()
    }
}
