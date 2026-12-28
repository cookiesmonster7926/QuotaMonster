import Foundation
import Testing
@testable import QuotaMonsterCore

/// 「這一輪有沒有東西沒算進去」的兩個判斷。全部在暫存資料夾裡、資料是編的。
@Suite("TokenUsageUpdater —— 讀不到與讀不懂要數得對")
struct TokenUsageHonestyTests {

    private struct Box {
        let root: URL
        var projects: URL { root.appendingPathComponent("projects") }
        var store: URL { root.appendingPathComponent("store") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-honesty-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("projects/demo"),
                                                    withIntermediateDirectories: true)
        }

        func log(_ name: String, id: String) throws -> URL {
            let url = projects.appendingPathComponent("demo/\(name).jsonl")
            let line = """
            {"type":"assistant","timestamp":"2001-09-09T01:00:00.000Z","cwd":"/tmp/demo/alpha",\
            "requestId":"req_\(id)","message":{"id":"msg_\(id)","model":"claude-sonnet-demo",\
            "usage":{"input_tokens":1,"output_tokens":2}}}

            """
            try Data(line.utf8).write(to: url)
            return url
        }

        func update(isCancelled: @escaping @Sendable () -> Bool = { false }) async throws
            -> TokenUpdateStats {
            try await TokenUsageUpdater.update(projects: projects, store: store,
                                               isCancelled: isCancelled).stats
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("掃到之後才被刪掉的檔不算讀不到")
    func deletedAfterScan() async throws {
        let box = try Box()
        defer { box.remove() }
        _ = try box.log("a", id: "a")
        let second = try box.log("b", id: "b")
        // 每讀一個檔之前都會問一次：第一次問的時候把還沒讀的那個刪掉。
        let stats = try await box.update(isCancelled: {
            try? FileManager.default.removeItem(at: second)
            return false
        })
        #expect(stats.filesFound == 2)
        #expect(stats.filesRead == 1)
        #expect(stats.filesUnreadable == 0)
    }

    @Test("還在、但打不開的檔算讀不到")
    func stillThereButUnreadable() async throws {
        let box = try Box()
        let locked = try box.log("a", id: "a")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
            box.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(try await box.update().filesUnreadable == 1)
    }

    @Test("帳本有壞行、整份看不懂、版本較新：都算讀不懂過")
    func damagedLedger() async throws {
        for content in ["qm-token-ledger\t1\nnot a record\n", "garbage\n", "qm-token-ledger\t9\n"] {
            let box = try Box()
            defer { box.remove() }
            _ = try box.log("a", id: "a")
            _ = try await box.update()
            try Data(content.utf8).write(to: box.store.appendingPathComponent("ledger.tsv"))
            let stats = try await box.update()
            #expect(stats.ledgerDamaged, "\(content)")
            // 另存過之後，下一輪讀到的是好的：旗標是「那一輪」的事，要一直註明是呼叫端的工作。
            #expect(try await box.update().ledgerDamaged == false)
        }
    }

    @Test("好的帳本不算；只有讀取進度壞掉也不算")
    func healthyLedger() async throws {
        let box = try Box()
        defer { box.remove() }
        _ = try box.log("a", id: "a")
        #expect(try await box.update().ledgerDamaged == false)
        try Data("garbage".utf8).write(to: box.store.appendingPathComponent("progress.json"))
        let stats = try await box.update()
        #expect(!stats.setAside.isEmpty)
        #expect(stats.ledgerDamaged == false)
    }
}
